import AppKit
import ApplicationServices
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller = SwitchController()
    private var statusItem: NSStatusItem!
    /// Watches `statusItem.isVisible` so ⌘-dragging the icon off the menu bar updates the setting.
    private var visibilityObservation: NSKeyValueObservation?
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let permissionItem = NSMenuItem(title: "Grant Accessibility Access…", action: #selector(requestAccess), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
    private var welcome: WelcomeWindow?
    private lazy var settings = SettingsWindow(controller: controller)
    private var watchdog: Timer?
    private var wasTrusted = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSLog("Switcher starting. %@", PrivateAPI.summary)
        setUpStatusItem()
        controller.startTracking()
        NotificationCenter.default.addObserver(forName: SwitchController.settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.updateMenuItems()
        }

        wasTrusted = AXIsProcessTrusted()
        if !wasTrusted || ProcessInfo.processInfo.environment["SWITCHER_SHOW_WELCOME"] != nil { showWelcome() }
        if ProcessInfo.processInfo.environment["SWITCHER_SHOW_SETTINGS"] != nil { openSettings() }
        checkPermission()

        // Watchdog: if Accessibility is revoked while the event tap is live, macOS input
        // can freeze — so disable the tap immediately, and re-enable once granted again.
        watchdog = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.checkPermission()
        }
    }

    /// Launching Switcher again (Spotlight, Finder, Dock) opens Settings — the way back in
    /// when the menu bar icon is hidden, whether behind the notch or by the user's choice.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if controller.tapRunning { openSettings() } else { showWelcome() }
        return false
    }

    @objc private func openSettings() {
        settings.present()
    }

    private func checkPermission() {
        let trusted = AXIsProcessTrusted()
        if trusted && !controller.tapRunning {
            if controller.startTap() && !wasTrusted {
                controller.retrackAll()
                welcome?.showReady()
            }
        } else if !trusted && controller.tapRunning {
            controller.stopTap()
        }
        wasTrusted = trusted
        statusLine.title = controller.tapRunning ? "Switcher is running" : "Switcher needs Accessibility access"
        permissionItem.isHidden = controller.tapRunning
    }

    // MARK: Welcome

    private func showWelcome() {
        if let welcome {
            NSApp.activate(ignoringOtherApps: true)
            welcome.makeKeyAndOrderFront(nil)
            return
        }
        let window = WelcomeWindow(symbol: controller.switchModifier.symbol, onGrant: { [weak self] in self?.requestAccess() },
                                   onClose: { [weak self] in self?.welcome = nil })
        welcome = window
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func requestAccess() {
        // Adds Switcher to the Accessibility list and shows the system prompt.
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(prompt),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "Switcher")

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false   // so isEnabled set in updateMenuItems takes effect
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        permissionItem.target = self
        menu.addItem(permissionItem)

        menu.addItem(.separator())
        menu.addItem(Self.header("Shortcut Key"))
        optionKeyItem.target = self
        commandKeyItem.target = self
        menu.addItem(optionKeyItem)
        menu.addItem(commandKeyItem)
        nativeAppsItem.target = self
        menu.addItem(nativeAppsItem)

        menu.addItem(.separator())
        menu.addItem(Self.header("Show Windows From"))
        currentSpaceItem.target = self
        allSpacesItem.target = self
        menu.addItem(currentSpaceItem)
        menu.addItem(allSpacesItem)
        windowlessItem.target = self
        menu.addItem(windowlessItem)

        menu.addItem(.separator())
        menu.addItem(Self.header("Shortcuts"))
        for item in switchShortcutItems { menu.addItem(item) }
        menu.addItem(drillShortcutItem)
        for item in selectionShortcutItems { menu.addItem(item) }

        menu.addItem(.separator())
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "About Switcher", action: #selector(showAbout), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Switcher", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        // .removalAllowed lets the user ⌘-drag the icon off the menu bar; the observer below
        // mirrors that into the setting. Equal values are no-ops, so there's no feedback loop.
        statusItem.behavior = .removalAllowed
        statusItem.isVisible = controller.showMenuBarIcon
        visibilityObservation = statusItem.observe(\.isVisible, options: [.new]) { [weak self] _, change in
            guard let visible = change.newValue else { return }
            DispatchQueue.main.async {
                guard let self, visible != self.controller.showMenuBarIcon else { return }
                self.controller.showMenuBarIcon = visible
            }
        }
        updateMenuItems()
    }

    private let optionKeyItem = NSMenuItem(title: "Option  (⌥ Tab)", action: #selector(chooseOption), keyEquivalent: "")
    private let commandKeyItem = NSMenuItem(title: "Command  (⌘ Tab)", action: #selector(chooseCommand), keyEquivalent: "")
    private let nativeAppsItem = NSMenuItem(title: "Use Built-in ⌘Tab for Apps", action: #selector(toggleNativeApps), keyEquivalent: "")
    private lazy var switchShortcutItems = [
        Self.shortcut("Switch Apps", key: "\t"),
        Self.shortcut("Switch Windows of Current App", key: "`"),
    ]
    /// ↓ in the app switcher opens the selected app's windows (no modifier: it's pressed inside the panel).
    private lazy var drillShortcutItem: NSMenuItem = {
        let item = Self.shortcut("Show Selected App's Windows", key: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)))
        item.keyEquivalentModifierMask = []
        return item
    }()
    /// ⌘Q / ⌘H / ⌘W while the panel is open — Command mode only, like native Cmd-Tab.
    private lazy var selectionShortcutItems = [
        Self.header("While the Switcher Is Open"),
        Self.shortcut("Quit App", key: "q"),
        Self.shortcut("Hide App", key: "h"),
        Self.shortcut("Close Window", key: "w"),
    ]
    private let currentSpaceItem = NSMenuItem(title: "Current Space", action: #selector(chooseCurrentSpace), keyEquivalent: "")
    private let allSpacesItem = NSMenuItem(title: "All Spaces", action: #selector(chooseAllSpaces), keyEquivalent: "")
    private let windowlessItem = NSMenuItem(title: "Include Apps with No Windows", action: #selector(toggleWindowless), keyEquivalent: "")

    private static func header(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return .sectionHeader(title: title) }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// A reference row showing a shortcut, right-aligned the native way. Not clickable.
    private static func shortcut(_ title: String, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: key)
        item.isEnabled = false
        return item
    }

    private func updateMenuItems() {
        let modifier = controller.switchModifier
        optionKeyItem.state = modifier == .option ? .on : .off
        commandKeyItem.state = modifier == .command ? .on : .off
        for item in switchShortcutItems + selectionShortcutItems where item.keyEquivalent != "" {
            item.keyEquivalentModifierMask = modifier.eventModifier
        }
        for item in selectionShortcutItems { item.isHidden = modifier != .command }

        nativeAppsItem.state = controller.useNativeAppSwitcher ? .on : .off
        nativeAppsItem.isEnabled = modifier == .command
        let native = modifier == .command && controller.useNativeAppSwitcher
        drillShortcutItem.isHidden = native
        switchShortcutItems[0].title = native ? "Switch Apps (Built-in)" : "Switch Apps"

        let all = controller.showAllSpaces
        currentSpaceItem.state = all ? .off : .on
        allSpacesItem.state = all ? .on : .off
        allSpacesItem.isEnabled = PrivateAPI.supportsAllSpaces
        if !PrivateAPI.supportsAllSpaces { allSpacesItem.toolTip = "Not supported on this version of macOS" }
        windowlessItem.state = controller.showWindowlessApps ? .on : .off
        if statusItem.isVisible != controller.showMenuBarIcon { statusItem.isVisible = controller.showMenuBarIcon }
    }

    @objc private func chooseCurrentSpace() { controller.showAllSpaces = false }
    @objc private func chooseAllSpaces() { controller.showAllSpaces = true }
    @objc private func toggleWindowless() { controller.showWindowlessApps.toggle() }
    @objc private func toggleNativeApps() { controller.useNativeAppSwitcher.toggle() }
    @objc private func chooseOption() { controller.switchModifier = .option }
    @objc private func chooseCommand() { controller.switchModifier = .command }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(
                string: "\(controller.switchModifier.symbol) Tab switches apps · \(controller.switchModifier.symbol) ` switches windows",
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]),
        ])
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        checkPermission()
        updateMenuItems()
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("Launch at login failed: %@", error.localizedDescription)
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}

/// First-run window: explains the one permission, then confirms when it's granted.
private final class WelcomeWindow: NSWindow, NSWindowDelegate {
    private let titleLabel = NSTextField(labelWithString: "Welcome to Switcher")
    private let body = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton(title: "Grant Accessibility Access", target: nil, action: nil)
    private let onGrant: () -> Void
    private let onClose: () -> Void
    private var ready = false

    private let symbol: String

    init(symbol: String, onGrant: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.symbol = symbol
        self.onGrant = onGrant
        self.onClose = onClose
        super.init(contentRect: NSRect(x: 0, y: 0, width: 440, height: 300),
                   styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        delegate = self

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 72).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 72).isActive = true

        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.alignment = .center
        body.alignment = .center
        body.textColor = .secondaryLabelColor
        body.preferredMaxLayoutWidth = 360
        body.stringValue = "Switcher needs Accessibility access to see your open windows and to respond to \(symbol) Tab.\n\nClick the button, then turn on Switcher in System Settings. This window updates by itself."

        button.bezelStyle = .rounded
        button.keyEquivalent = "\r"
        button.controlSize = .large
        button.target = self
        button.action = #selector(buttonPressed)

        let stack = NSStackView(views: [icon, titleLabel, body, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.setCustomSpacing(20, after: body)
        stack.edgeInsets = NSEdgeInsets(top: 36, left: 40, bottom: 28, right: 40)
        contentView = stack
    }

    func showReady() {
        ready = true
        titleLabel.stringValue = "You're all set"
        body.stringValue = "Press \(symbol) Tab to switch between apps, and \(symbol) ` to switch between the current app's windows.\n\nTo change settings, use the menu bar icon or open Switcher again from Spotlight."
        button.title = "Done"
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    @objc private func buttonPressed() {
        if ready { close() } else { onGrant() }
    }

    func windowWillClose(_ notification: Notification) { onClose() }
}
