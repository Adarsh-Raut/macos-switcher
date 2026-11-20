import AppKit

enum SwitchMode { case apps, windows }

/// Which modifier drives the switcher: ⌥ Tab / ⌥ ` or ⌘ Tab / ⌘ `.
enum SwitchModifier: String {
    case option, command

    var flag: CGEventFlags { self == .option ? .maskAlternate : .maskCommand }
    /// Holding any of these too means it's some other shortcut, not ours.
    var conflicting: CGEventFlags { self == .option ? [.maskCommand, .maskControl] : [.maskAlternate, .maskControl] }
    var symbol: String { self == .option ? "⌥" : "⌘" }
    var eventModifier: NSEvent.ModifierFlags { self == .option ? .option : .command }
    var name: String { self == .option ? "Option" : "Command" }
}

enum TapEvent {
    case start(SwitchMode, backward: Bool)
    case step(backward: Bool)
    /// ↓ / ↑: open the selected app's windows / go back to the apps (in ⌘` they just move).
    case drillDown, drillUp
    case commit
    case cancel
    case quitApp, hideApp, closeWindow
}

/// Catches ⌥/⌘ Tab and ⌥/⌘ ` with a CGEventTap on its own thread.
/// (RegisterEventHotKey can't be used: Sequoia rejects Option-only hotkeys.)
///
/// Command mode needs no private "disable Cmd-Tab" call: the tap sits at the HID level,
/// ahead of the system's own shortcut handling, so swallowing ⌘Tab / ⌘` here means macOS
/// never sees them. If Switcher quits or crashes, the native switcher simply works again.
///
/// The callback only inspects key codes and flags — it never waits on anything —
/// and forwards decisions to the main thread.
final class HotkeyTap {
    private enum Key {
        static let tab: Int64 = 48
        static let grave: Int64 = 50          // ` on ANSI keyboards
        static let isoSection: Int64 = 10     // key above Tab on ISO keyboards
        static let escape: Int64 = 53
        static let returnKey: Int64 = 36
        static let left: Int64 = 123, right: Int64 = 124, down: Int64 = 125, up: Int64 = 126
        static let q: Int64 = 12, h: Int64 = 4, w: Int64 = 13
    }

    private let thread = RunLoopThread(name: "switcher.tap", qos: .userInteractive)
    private let handler: (TapEvent) -> Void

    // Tap-thread state only.
    private var tap: CFMachPort?
    private var active = false
    private var swallowedKeyUps = Set<Int64>()
    private var modifier: SwitchModifier = .option
    /// "Use the built-in switcher for ⌘ Tab": in Command mode ⌘Tab passes through to macOS.
    private var nativeApps = false
    /// True from a passed-through ⌘Tab until ⌘ is released, i.e. while the native panel is
    /// up. In it ` moves the selection backwards, so our ⌘` must not open on top of it.
    private var nativeSessionActive = false

    private(set) var isRunning = false   // main-thread view

    init(handler: @escaping (TapEvent) -> Void) {
        self.handler = handler
        thread.start()
    }

    @discardableResult
    func start() -> Bool {
        var ok = false
        thread.sync { [self] in
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                ok = true
                return
            }
            let mask = (1 << CGEventType.keyDown.rawValue)
                | (1 << CGEventType.keyUp.rawValue)
                | (1 << CGEventType.flagsChanged.rawValue)
            guard let newTap = CGEvent.tapCreate(
                tap: .cghidEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: CGEventMask(mask),
                callback: tapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ) else { return }
            let source = CFMachPortCreateRunLoopSource(nil, newTap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: newTap, enable: true)
            tap = newTap
            ok = true
        }
        isRunning = ok
        return ok
    }

    /// Disables the tap (used when Accessibility permission is revoked, to avoid input freezes).
    func stop() {
        thread.sync { [self] in
            if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            if active { active = false; emit(.cancel) }
            nativeSessionActive = false
            swallowedKeyUps.removeAll()
        }
        isRunning = false
    }

    func setModifier(_ newValue: SwitchModifier) {
        thread.async { [self] in
            guard modifier != newValue else { return }
            if active { active = false; emit(.cancel) }
            modifier = newValue
            nativeSessionActive = false
        }
    }

    func setNativeAppSwitcher(_ on: Bool) {
        thread.async { [self] in
            guard nativeApps != on else { return }
            if active { active = false; emit(.cancel) }
            nativeApps = on
            nativeSessionActive = false
        }
    }

    /// Ends the current session without a commit (e.g. after a mouse click, or when
    /// there was nothing to show), so the next Option-Tab starts fresh.
    func endSession() {
        thread.async { [self] in active = false }
    }

    private func emit(_ event: TapEvent) {
        DispatchQueue.main.async { [handler] in handler(event) }
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            if active { active = false; emit(.cancel) }
            nativeSessionActive = false
            return pass

        case .keyDown:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            let shift = flags.contains(.maskShift)

            if active {
                swallowedKeyUps.insert(code)
                switch code {
                case Key.tab, Key.grave, Key.isoSection:
                    emit(.step(backward: shift))
                case Key.right:
                    emit(.step(backward: false))
                case Key.left:
                    emit(.step(backward: true))
                case Key.down:
                    emit(.drillDown)
                case Key.up:
                    emit(.drillUp)
                case Key.escape:
                    active = false
                    emit(.cancel)
                case Key.returnKey:
                    active = false
                    emit(.commit)
                // Like native Cmd-Tab: ⌘Q / ⌘H act on the selection (Command mode only).
                case Key.q where modifier == .command: emit(.quitApp)
                case Key.h where modifier == .command: emit(.hideApp)
                case Key.w where modifier == .command: emit(.closeWindow)
                default:
                    break   // swallow other keys while the switcher is open
                }
                return nil
            }

            guard flags.contains(modifier.flag), flags.intersection(modifier.conflicting).isEmpty else { return pass }

            let passAppKey = nativeApps && modifier == .command
            switch code {
            case Key.tab where passAppKey:
                nativeSessionActive = true
                return pass
            case Key.tab:
                active = true
                swallowedKeyUps.insert(code)
                emit(.start(.apps, backward: shift))
                return nil
            case _ where nativeSessionActive && (code == Key.grave || code == Key.isoSection):
                return pass
            case Key.grave, Key.isoSection:
                active = true
                swallowedKeyUps.insert(code)
                emit(.start(.windows, backward: shift))
                return nil
            default:
                return pass
            }

        case .keyUp:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if swallowedKeyUps.remove(code) != nil || active { return nil }
            return pass

        case .flagsChanged:
            if nativeSessionActive && !event.flags.contains(modifier.flag) { nativeSessionActive = false }
            if active && !event.flags.contains(modifier.flag) {
                active = false
                emit(.commit)
            }
            return pass

        default:
            return pass
        }
    }
}

private func tapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<HotkeyTap>.fromOpaque(refcon).takeUnretainedValue()
    return tap.handle(type: type, event: event)
}
