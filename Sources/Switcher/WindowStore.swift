import AppKit
import ApplicationServices

struct WindowEntry {
    let windowID: CGWindowID
    let pid: pid_t
    let element: AXUIElement
    var title: String
    var isMinimized: Bool
    /// Set for windows found on another Space (only when "All Spaces" is on).
    var spaceID: UInt64?
}

/// Keeps an always-fresh, in-memory list of every app's windows, updated by
/// Accessibility notifications. All AX calls happen on a dedicated thread, so the
/// hotkey path only ever reads memory — that's what makes the switcher instant.
final class WindowStore {
    static let shared = WindowStore()

    /// Called on the main thread when an app's focused window changes.
    var onFocusChange: ((pid_t, CGWindowID) -> Void)?

    private let thread = RunLoopThread(name: "switcher.ax", qos: .userInitiated)
    private let lock = NSLock()
    private var published: [pid_t: [WindowEntry]] = [:]

    // AX-thread state only.
    private var tracked = Set<pid_t>()
    private var appElements: [pid_t: AXUIElement] = [:]
    private var observers: [pid_t: AXObserver] = [:]
    private var observedWindows: [pid_t: Set<CGWindowID>] = [:]
    private var pendingRefresh = Set<pid_t>()
    private var allSpaces = false
    /// AX elements we already hold, so other-Space windows are looked up only once.
    private var knownElements: [pid_t: [CGWindowID: AXUIElement]] = [:]
    /// Other-Space windows that aren't real (non-standard) windows: don't search for them again.
    private var unresolvable: [pid_t: Set<CGWindowID>] = [:]

    /// A hung app must never stall us for the default ~6 seconds.
    private static let axTimeout: Float = 0.25

    private init() {
        thread.start()
        thread.async {
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.axTimeout)
        }
    }

    // MARK: Public (any thread)

    func snapshot() -> [pid_t: [WindowEntry]] {
        lock.lock(); defer { lock.unlock() }
        return published
    }

    func track(_ pid: pid_t) { thread.async { self.setUp(pid, attempt: 0) } }

    func untrack(_ pid: pid_t) {
        thread.async {
            self.tracked.remove(pid)
            if let obs = self.observers.removeValue(forKey: pid) {
                CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(obs), .defaultMode)
            }
            self.appElements.removeValue(forKey: pid)
            self.observedWindows.removeValue(forKey: pid)
            self.knownElements.removeValue(forKey: pid)
            self.unresolvable.removeValue(forKey: pid)
            self.publish(pid, nil)
        }
    }

    func refresh(_ pid: pid_t) { thread.async { self.scheduleRefresh(pid) } }

    func refreshAll() {
        thread.async {
            let windows = Self.allWindowsByPID()
            for pid in self.tracked { self.refreshNow(pid, cgWindows: windows[pid] ?? []) }
        }
    }

    func setAllSpaces(_ enabled: Bool) {
        thread.async {
            self.allSpaces = enabled
            self.unresolvable.removeAll()
        }
        refreshAll()
    }

    /// Blocks until all queued AX work has finished (used by the --list debug mode).
    func waitUntilIdle() { thread.sync {} }

    // MARK: AX thread

    private func setUp(_ pid: pid_t, attempt: Int) {
        tracked.insert(pid)
        if appElements[pid] == nil {
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, Self.axTimeout)
            appElements[pid] = element
        }
        if observers[pid] == nil, let app = appElements[pid] {
            var created: AXObserver?
            if AXObserverCreate(pid, axCallback, &created) == .success, let obs = created {
                let refcon = UnsafeMutableRawPointer(bitPattern: Int(pid))
                var ok = true
                for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification] {
                    let r = AXObserverAddNotification(obs, app, name as CFString, refcon)
                    if r != .success && r != .notificationAlreadyRegistered { ok = false }
                }
                if ok {
                    CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(obs), .defaultMode)
                    observers[pid] = obs
                }
            }
            // Freshly launched apps often aren't AX-ready yet; retry a few times.
            if observers[pid] == nil && attempt < 8 {
                Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
                    guard let self, self.tracked.contains(pid) else { return }
                    self.setUp(pid, attempt: attempt + 1)
                }
            }
        }
        refreshNow(pid, cgWindows: nil)
    }

    fileprivate func scheduleRefresh(_ pid: pid_t) {
        guard tracked.contains(pid), pendingRefresh.insert(pid).inserted else { return }
        // Coalesce bursts (e.g. a terminal updating its title rapidly).
        Timer.scheduledTimer(withTimeInterval: 0.03, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.pendingRefresh.remove(pid)
            self.refreshNow(pid, cgWindows: nil)
        }
    }

    /// `cgWindows`: this app's normal-layer window IDs from the window server (all Spaces).
    private func refreshNow(_ pid: pid_t, cgWindows: [CGWindowID]?) {
        guard tracked.contains(pid), let app = appElements[pid] else { return }

        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        if err == .cannotComplete { return }   // timed out (busy app): keep the last known list
        var candidates: [(AXUIElement, UInt64?)] =
            ((err == .success ? value as? [AXUIElement] : nil) ?? []).map { ($0, nil) }

        // Windows on other Spaces are invisible to the AX window list; find them separately.
        if allSpaces {
            candidates += otherSpaceWindows(pid: pid, visible: candidates.map(\.0),
                                            cgWindows: cgWindows ?? Self.allWindowsByPID()[pid] ?? [])
        }

        let attributes = [kAXSubroleAttribute, kAXTitleAttribute, kAXMinimizedAttribute, kAXSizeAttribute] as CFArray
        let refcon = UnsafeMutableRawPointer(bitPattern: Int(pid))
        var seen = observedWindows[pid] ?? []
        var result: [WindowEntry] = []
        var elements: [CGWindowID: AXUIElement] = [:]

        for (window, spaceID) in candidates {
            guard let wid = PrivateAPI.windowID(of: window), elements[wid] == nil else { continue }
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(window, attributes, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
                  let array = values as? [Any], array.count == 4
            else { continue }
            var size = CGSize.zero
            if let value = array[3] as CFTypeRef?, CFGetTypeID(value) == AXValueGetTypeID() {
                AXValueGetValue(value as! AXValue, .cgSize, &size)
            }
            guard Self.isSwitchable(subrole: array[0] as? String, title: array[1] as? String ?? "", size: size)
            else { continue }

            elements[wid] = window
            result.append(WindowEntry(
                windowID: wid,
                pid: pid,
                element: window,
                title: array[1] as? String ?? "",
                isMinimized: array[2] as? Bool ?? false,
                spaceID: spaceID
            ))

            if !seen.contains(wid), let obs = observers[pid] {
                for name in [kAXTitleChangedNotification, kAXUIElementDestroyedNotification,
                             kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
                    AXObserverAddNotification(obs, window, name as CFString, refcon)
                }
                seen.insert(wid)
            }
        }

        observedWindows[pid] = seen.intersection(elements.keys)
        knownElements[pid] = elements
        publish(pid, result)
        reportFocus(pid: pid, app: app)
    }

    /// Which windows belong in the switcher. Standard windows, plus dialog-type ones: Xcode's
    /// Settings window is an `AXDialog` and its Welcome window is `AXUnknown`, so a standard-only
    /// filter made Xcode vanish when that was its only window. `AXUnknown` also covers invisible
    /// helper windows, so require a title and a real size. Floating/system windows stay out.
    private static func isSwitchable(subrole: String?, title: String, size: CGSize) -> Bool {
        switch subrole {
        case kAXStandardWindowSubrole, kAXDialogSubrole: return true
        case kAXUnknownSubrole: return !title.isEmpty && size.width >= 100 && size.height >= 100
        default: return false
        }
    }

    /// Other-Space windows of `pid`: reuses elements we already hold (e.g. from when that
    /// Space was visible) and searches only for windows we've never seen.
    private func otherSpaceWindows(pid: pid_t, visible: [AXUIElement], cgWindows: [CGWindowID]) -> [(AXUIElement, UInt64?)] {
        let visibleIDs = Set(visible.compactMap(PrivateAPI.windowID(of:)))
        let offList = cgWindows.filter { !visibleIDs.contains($0) }
        guard !offList.isEmpty else { return [] }

        // Windows that belong to no Space are invisible helper windows — skip them.
        let spaces = PrivateAPI.spaces(for: offList)
        let known = knownElements[pid] ?? [:]
        let skip = unresolvable[pid] ?? []
        let missing = Set(spaces.keys).subtracting(known.keys).subtracting(skip)
        let found = PrivateAPI.findWindowElements(pid: pid, wanted: missing)
        unresolvable[pid, default: []].formUnion(missing.subtracting(found.keys))

        return spaces.compactMap { wid, space in
            guard let element = known[wid] ?? found[wid] else { return nil }
            return (element, space)
        }
    }

    private func reportFocus(pid: pid_t, app: AXUIElement) {
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID(),
              let wid = PrivateAPI.windowID(of: focused as! AXUIElement) else { return }
        DispatchQueue.main.async { [weak self] in self?.onFocusChange?(pid, wid) }
    }

    /// Normal-layer windows of every app, across all Spaces, from the window server.
    private static func allWindowsByPID() -> [pid_t: [CGWindowID]] {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var result: [pid_t: [CGWindowID]] = [:]
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
            else { continue }
            result[pid, default: []].append(number)
        }
        return result
    }

    private func publish(_ pid: pid_t, _ windows: [WindowEntry]?) {
        lock.lock(); defer { lock.unlock() }
        published[pid] = windows
    }
}

/// AX notification callback. The refcon carries the pid, so it works even for
/// destroyed elements whose pid can no longer be queried.
private let axCallback: AXObserverCallback = { _, _, _, refcon in
    guard let refcon else { return }
    WindowStore.shared.scheduleRefresh(pid_t(Int(bitPattern: refcon)))
}
