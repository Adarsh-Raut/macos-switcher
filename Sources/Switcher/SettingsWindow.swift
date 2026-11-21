import AppKit
import ServiceManagement

/// The Settings window. Opens from the menu bar ("Settings…") or by launching Switcher
/// again from Spotlight / Applications — important on notched MacBooks, where a crowded
/// menu bar can hide the status icon behind the notch.
final class SettingsWindow: NSWindow {
    private let controller: SwitchController
    private let optionKey = NSButton(radioButtonWithTitle: "Option   ⌥ Tab", target: nil, action: nil)
    private let commandKey = NSButton(radioButtonWithTitle: "Command   ⌘ Tab", target: nil, action: nil)
    private let currentSpace = NSButton(radioButtonWithTitle: "Current Space", target: nil, action: nil)
    private let allSpaces = NSButton(radioButtonWithTitle: "All Spaces", target: nil, action: nil)
    private let windowlessApps = NSButton(checkboxWithTitle: "Also show apps with no open windows", target: nil, action: nil)
    private let nativeApps = NSButton(checkboxWithTitle: "Use the built-in macOS switcher for ⌘ Tab", target: nil, action: nil)
    private let launchAtLogin = NSButton(checkboxWithTitle: "Launch Switcher at login", target: nil, action: nil)
    private let menuBarIcon = NSButton(checkboxWithTitle: "Show Switcher in the menu bar", target: nil, action: nil)
    private let shortcutList = NSStackView()
    private let stack = NSStackView()

    init(controller: SwitchController) {
        self.controller = controller
        super.init(contentRect: NSRect(x: 0, y: 0, width: 500, height: 520),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "Switcher Settings"
        isReleasedWhenClosed = false

        for button in [optionKey, commandKey] {
            button.target = self
            button.action = #selector(modifierChanged)
        }
        for button in [currentSpace, allSpaces] {
            button.target = self
            button.action = #selector(spaceChanged)
        }
        allSpaces.isEnabled = PrivateAPI.supportsAllSpaces
        windowlessApps.target = self
        windowlessApps.action = #selector(windowlessChanged)
        nativeApps.target = self
        nativeApps.action = #selector(nativeAppsChanged)
        launchAtLogin.target = self
        launchAtLogin.action = #selector(toggleLogin)
        menuBarIcon.target = self
        menuBarIcon.action = #selector(menuBarIconChanged)

        let keyHint = Self.caption("Command takes over ⌘ Tab and ⌘ ` from the built-in switcher while Switcher is running. If you quit Switcher, the built-in one works again right away.")
        let nativeHint = Self.caption("⌘ Tab then shows the standard macOS app switcher, and Switcher handles only ⌘ ` for windows. Only applies when the shortcut key is Command.")
        let spaceHint = Self.caption("All Spaces also lists windows on your other Desktops, tagged with the Desktop they're on. Choosing one moves you to that Desktop.")
        let windowlessHint = Self.caption("Like the built-in switcher, which lists Finder even when it has no window open. They appear after your other apps in the app switcher.")
        let iconHint = Self.caption("When hidden, open Switcher again from Spotlight or the Applications folder to show this window.")
        for hint in [keyHint, nativeHint, spaceHint, windowlessHint, iconHint] { hint.preferredMaxLayoutWidth = 300 }

        let form = NSGridView(views: [
            [Self.label("Shortcut key:"), optionKey],
            [NSGridCell.emptyContentView, commandKey],
            [NSGridCell.emptyContentView, keyHint],
            [NSGridCell.emptyContentView, nativeApps],
            [NSGridCell.emptyContentView, nativeHint],
            [Self.label("Show windows from:"), currentSpace],
            [NSGridCell.emptyContentView, allSpaces],
            [NSGridCell.emptyContentView, spaceHint],
            [NSGridCell.emptyContentView, windowlessApps],
            [NSGridCell.emptyContentView, windowlessHint],
            [Self.label("Menu bar & startup:"), launchAtLogin],
            [NSGridCell.emptyContentView, menuBarIcon],
            [NSGridCell.emptyContentView, iconHint],
        ])
        form.rowSpacing = 8
        form.columnSpacing = 10
        form.column(at: 0).xPlacement = .trailing
        form.rowAlignment = .firstBaseline
        form.row(at: 5).topPadding = 14   // Show windows from:
        form.row(at: 8).topPadding = 10   // windowless checkbox
        form.row(at: 10).topPadding = 14  // Menu bar & startup: (the rows after it need no extra padding)

        shortcutList.orientation = .vertical
        shortcutList.alignment = .leading
        shortcutList.spacing = 6

        let quit = NSButton(title: "Quit Switcher", target: NSApp, action: #selector(NSApplication.terminate(_:)))
        quit.bezelStyle = .rounded
        let footer = NSStackView(views: [Self.caption("Open Switcher again from Spotlight to show this window."), quit])
        footer.spacing = 12

        let separators = [Self.separator(), Self.separator()]
        for view in [form, separators[0], Self.sectionTitle("Shortcuts"), shortcutList, separators[1], footer] {
            stack.addArrangedSubview(view)
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 28, bottom: 20, right: 28)
        for view in separators + [footer, shortcutList] as [NSView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -56).isActive = true
        }
        contentView = stack

        NotificationCenter.default.addObserver(forName: SwitchController.settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    func present() {
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        if !isVisible { center() }
        makeKeyAndOrderFront(nil)
    }

    func refresh() {
        let modifier = controller.switchModifier
        optionKey.state = modifier == .option ? .on : .off
        commandKey.state = modifier == .command ? .on : .off
        currentSpace.state = controller.showAllSpaces ? .off : .on
        allSpaces.state = controller.showAllSpaces ? .on : .off
        nativeApps.state = controller.useNativeAppSwitcher ? .on : .off
        nativeApps.isEnabled = modifier == .command
        windowlessApps.state = controller.showWindowlessApps ? .on : .off
        menuBarIcon.state = controller.showMenuBarIcon ? .on : .off
        launchAtLogin.state = SMAppService.mainApp.status == .enabled ? .on : .off
        rebuildShortcuts(for: modifier)
        // Resize to fit (the shortcut list changes length with the modifier).
        stack.layoutSubtreeIfNeeded()
        let top = frame.maxY
        setContentSize(NSSize(width: 500, height: stack.fittingSize.height))
        if isVisible { setFrameTopLeftPoint(NSPoint(x: frame.minX, y: top)) }
    }

    private func rebuildShortcuts(for modifier: SwitchModifier) {
        let m = modifier.symbol
        let native = modifier == .command && controller.useNativeAppSwitcher
        var rows: [(String, String)] = [
            (native ? "Switch apps (built-in macOS switcher)" : "Switch apps", "\(m) Tab"),
            ("Switch windows of the current app", "\(m) `"),
            ("Move the selection", "Tab   ⇧ Tab   ← →"),
            ("Switch to the selection", "Release \(m), or click"),
            ("Cancel", "Esc"),
        ]
        if !native { rows.insert(("Show the selected app's windows", "↓   (↑ to go back)"), at: 3) }
        if modifier == .command {
            rows += [("Quit / hide the selected app", "⌘ Q   ⌘ H"), ("Close the selected window", "⌘ W")]
        }
        shortcutList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let grid = NSGridView(views: rows.map { Self.shortcutRow($0.0, $0.1) })
        grid.rowSpacing = 6
        grid.columnSpacing = 24
        grid.column(at: 1).xPlacement = .trailing
        shortcutList.addArrangedSubview(grid)
        grid.widthAnchor.constraint(equalTo: shortcutList.widthAnchor).isActive = true
    }

    @objc private func modifierChanged(_ sender: NSButton) {
        controller.switchModifier = sender === commandKey ? .command : .option
    }

    @objc private func spaceChanged(_ sender: NSButton) {
        controller.showAllSpaces = sender === allSpaces
    }

    @objc private func nativeAppsChanged() {
        controller.useNativeAppSwitcher = nativeApps.state == .on
    }

    @objc private func windowlessChanged() {
        controller.showWindowlessApps = windowlessApps.state == .on
    }

    @objc private func menuBarIconChanged() {
        controller.showMenuBarIcon = menuBarIcon.state == .on
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("Launch at login failed: %@", error.localizedDescription)
        }
        refresh()
    }

    // MARK: Building blocks

    private static func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    private static func caption(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = .secondaryLabelColor
        return field
    }

    private static func sectionTitle(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        return field
    }

    private static func shortcutRow(_ action: String, _ keys: String) -> [NSView] {
        let keysField = NSTextField(labelWithString: keys)
        keysField.textColor = .secondaryLabelColor
        keysField.font = .systemFont(ofSize: 12)
        return [NSTextField(labelWithString: action), keysField]
    }

    private static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }
}
