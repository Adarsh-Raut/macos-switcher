import AppKit
import QuartzCore
import ApplicationServices

/// Ties everything together: tracks running apps, turns hotkey events into a
/// switcher session, builds the window list, and focuses the choice.
final class SwitchController {
    /// Delay before the panel appears. A quick Option-Tab tap-and-release switches
    /// without the panel flashing on screen; holding Option shows it after this.
    static let showDelay: TimeInterval = 0.05
    /// Test-only app allowlist (`SWITCHER_TEST_APPS=TextEdit,Xcode`): Switcher ignores every other
    /// app, so automated UI tests can never list, focus, hide, quit or close the user's real apps.
    static let testApps: Set<String>? = {
        let names = (ProcessInfo.processInfo.environment["SWITCHER_TEST_APPS"] ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return names.isEmpty ? nil : Set(names)
    }()
    static let debugTiming = ProcessInfo.processInfo.environment["SWITCHER_DEBUG"] != nil

    private struct AppInfo {
        let name: String
        let icon: NSImage
        let element: AXUIElement   // the app itself, for app-only items
        let launchOrder: Int
        let bundlePath: String?    // matches the app to its Dock item (for badges)
    }

    private let store = WindowStore.shared
    private let dockBadges = DockBadges()
    private let view = SwitcherView()
    private lazy var tap = HotkeyTap { [weak self] event in self?.handle(event) }
    private let focusQueue = DispatchQueue(label: "switcher.focus", qos: .userInteractive)

    private var apps: [pid_t: AppInfo] = [:]
    private var items: [SwitchItem] = []
    private var selection = 0
    private var sessionActive = false
    private var mode: SwitchMode = .apps
    private var pendingShow: DispatchWorkItem?
    /// While ↓ shows one app's windows: the app row and its selection, restored by ↑.
    private var drilledFrom: (items: [SwitchItem], selection: Int)?
    /// When each window was last focused — the most-recently-used order across Spaces.
    private var lastFocused: [CGWindowID: CFTimeInterval] = [:]
    /// When each app was last activated — orders the apps with no open windows.
    private var lastActivated: [pid_t: CFTimeInterval] = [:]
    private var launchCounter = 0
    /// "Desktop N" names by Space ID. Rebuilt when Spaces change, not on every ⌘Tab.
    private var spaceNamesCache: [UInt64: String]?

    private static let allSpacesKey = "ShowAllSpaces"
    private static let modifierKey = "SwitchModifier"
    private static let windowlessKey = "ShowWindowlessApps"
    private static let nativeAppsKey = "UseNativeAppSwitcher"
    private static let menuBarIconKey = "ShowMenuBarIcon"

    /// ⌥ Tab or ⌘ Tab. Persisted; Option by default. (`--command` / `--option` override it for testing.)
    var switchModifier: SwitchModifier {
        get {
            if CommandLine.arguments.contains("--command") { return .command }
            if CommandLine.arguments.contains("--option") { return .option }
            return SwitchModifier(rawValue: UserDefaults.standard.string(forKey: Self.modifierKey) ?? "") ?? .option
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.modifierKey)
            tap.setModifier(switchModifier)
            NotificationCenter.default.post(name: Self.settingsChanged, object: nil)
        }
    }

    static let settingsChanged = Notification.Name("SwitcherSettingsChanged")

    /// "Show windows from: All Spaces". Persisted; off by default.
    var showAllSpaces: Bool {
        get {
            PrivateAPI.supportsAllSpaces
                && (UserDefaults.standard.bool(forKey: Self.allSpacesKey) || CommandLine.arguments.contains("--all-spaces"))
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.allSpacesKey)
            store.setAllSpaces(showAllSpaces)
            refreshSpaceNames()
            NotificationCenter.default.post(name: Self.settingsChanged, object: nil)
        }
    }

    /// "Also show apps with no open windows" (⌘/⌥ Tab only). Persisted; off by default.
    var showWindowlessApps: Bool {
        get { UserDefaults.standard.bool(forKey: Self.windowlessKey) || CommandLine.arguments.contains("--windowless") }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.windowlessKey)
            NotificationCenter.default.post(name: Self.settingsChanged, object: nil)
        }
    }

    /// "Use the built-in macOS switcher for ⌘ Tab" (Command mode only; Switcher keeps ⌘ `).
    /// Persisted; off by default.
    var useNativeAppSwitcher: Bool {
        get { UserDefaults.standard.bool(forKey: Self.nativeAppsKey) || CommandLine.arguments.contains("--native-apps") }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.nativeAppsKey)
            tap.setNativeAppSwitcher(useNativeAppSwitcher)
            NotificationCenter.default.post(name: Self.settingsChanged, object: nil)
        }
    }

    /// "Show Switcher in the menu bar". Persisted; on by default, so the key is absent until the
    /// user hides the icon. (`--hide-icon` forces it off for testing.)
    var showMenuBarIcon: Bool {
        get {
            if CommandLine.arguments.contains("--hide-icon") { return false }
            return UserDefaults.standard.object(forKey: Self.menuBarIconKey) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.menuBarIconKey)
            NotificationCenter.default.post(name: Self.settingsChanged, object: nil)
        }
    }

    var tapRunning: Bool { tap.isRunning }
    @discardableResult func startTap() -> Bool { tap.start() }
    func stopTap() { tap.stop() }

    // MARK: App tracking

    func startTracking() {
        let workspace = NSWorkspace.shared
        let center = workspace.notificationCenter
        store.onFocusChange = { [weak self] pid, wid in
            guard pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
            self?.lastFocused[wid] = CACurrentMediaTime()
        }
        if showAllSpaces { store.setAllSpaces(true) }
        tap.setModifier(switchModifier)
        tap.setNativeAppSwitcher(useNativeAppSwitcher)
        if let names = Self.testApps { NSLog("TEST MODE: only listing %@", names.sorted().joined(separator: ", ")) }
        workspace.runningApplications.forEach(add)
        seedActivationOrder()
        dockBadges.refresh()
        refreshSpaceNames()

        func app(_ note: Notification) -> NSRunningApplication? {
            note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        }
        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let a = app(n) { self?.add(a) }
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let a = app(n) { self?.remove(a.processIdentifier) }
        }
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let a = app(n) else { return }
            if self.apps[a.processIdentifier] == nil { self.add(a) }   // apps can become "regular" after launch
            self.lastActivated[a.processIdentifier] = CACurrentMediaTime()
            self.store.refresh(a.processIdentifier)
        }
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                if let a = app(n) { self?.store.refresh(a.processIdentifier) }
            }
        }
        center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.store.refreshAll()
            self?.refreshSpaceNames()
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshSpaceNames()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshSpaceNames()
        }

        // Warm up the window-list path once so the very first Option-Tab is as fast as the rest.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            _ = self?.buildItems(mode: .apps)
        }

        view.onClick = { [weak self] index in
            self?.tap.endSession()
            self?.commit(at: index)
        }
        view.onHover = { [weak self] index in
            guard let self, self.sessionActive else { return }
            self.selection = index
            self.view.select(index)
        }
    }

    /// Before any app has been activated while Switcher runs, approximate "most recently
    /// used" from the window server's front-to-back stacking (all Spaces). Runs once at launch.
    private func seedActivationOrder() {
        let now = CACurrentMediaTime()
        var rank = 0.0
        let stack = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in stack where (info[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  lastActivated[pid] == nil else { continue }
            rank += 1
            lastActivated[pid] = now - 1000 - rank   // older than anything activated from now on
        }
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier { lastActivated[front] = now }
    }

    /// Desktop numbers follow Mission Control's order, which macOS may rearrange right after
    /// a Space switch — so rebuild now and once more a moment later.
    private func refreshSpaceNames() {
        guard showAllSpaces else { spaceNamesCache = nil; return }
        spaceNamesCache = PrivateAPI.spaceNames()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.showAllSpaces else { return }
            self.spaceNamesCache = PrivateAPI.spaceNames()
        }
    }

    /// Re-attach AX observers, e.g. right after Accessibility permission is granted.
    func retrackAll() {
        apps.keys.forEach(store.track)
    }

    private func isAllowedInTests(_ name: String) -> Bool {
        Self.testApps.map { $0.contains(name) } ?? true
    }

    private func add(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != getpid(), apps[pid] == nil else { return }
        guard isAllowedInTests(app.localizedName ?? "App") else { return }
        let base = app.icon ?? NSWorkspace.shared.icon(for: .application)
        let icon = (base.copy() as? NSImage) ?? base
        icon.size = NSSize(width: 128, height: 128)
        launchCounter += 1
        apps[pid] = AppInfo(name: app.localizedName ?? "App", icon: icon,
                            element: AXUIElementCreateApplication(pid), launchOrder: launchCounter,
                            bundlePath: app.bundleURL?.standardizedFileURL.path)
        store.track(pid)
    }

    private func remove(_ pid: pid_t) {
        guard apps.removeValue(forKey: pid) != nil else { return }
        lastActivated[pid] = nil
        store.untrack(pid)
    }

    // MARK: Session

    private func handle(_ event: TapEvent) {
        switch event {
        case let .start(mode, backward):
            begin(mode: mode, backward: backward)
        case let .step(backward):
            guard sessionActive, !items.isEmpty else { return }
            selection = (selection + (backward ? -1 : 1) + items.count) % items.count
            view.select(selection)
        case .drillDown:
            guard sessionActive else { return }
            if drilledFrom != nil { return }
            if mode == .apps { drillDown() } else { handle(.step(backward: false)) }
        case .drillUp:
            guard sessionActive else { return }
            if drilledFrom != nil { drillUp() } else if mode == .windows { handle(.step(backward: true)) }
        case .commit:
            guard sessionActive else { return }
            commit(at: selection)
        case .cancel:
            end()
        case .quitApp:
            guard sessionActive, items.indices.contains(selection) else { return }
            guard isAllowedInTests(items[selection].appName) else { return }
            let pid = items[selection].pid
            NSRunningApplication(processIdentifier: pid)?.terminate()
            drilledFrom?.items.removeAll { $0.pid == pid }
            removeItems { $0.pid == pid }
        case .hideApp:
            guard sessionActive, items.indices.contains(selection) else { return }
            guard isAllowedInTests(items[selection].appName) else { return }
            let pid = items[selection].pid
            NSRunningApplication(processIdentifier: pid)?.hide()
            for i in items.indices where items[i].pid == pid && items[i].state == .normal {
                items[i].state = .hidden
            }
            view.update(items: items, selection: selection)
        case .closeWindow:
            guard sessionActive, mode == .windows, items.indices.contains(selection), !items[selection].isAppOnly else { return }
            let item = items[selection]
            guard isAllowedInTests(item.appName) else { return }
            focusQueue.async {
                var button: CFTypeRef?
                if AXUIElementCopyAttributeValue(item.element, kAXCloseButtonAttribute as CFString, &button) == .success,
                   let button, CFGetTypeID(button) == AXUIElementGetTypeID() {
                    AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
                }
            }
            removeItems { $0.windowID == item.windowID }
        }
    }

    /// Drops items (after quitting an app / closing a window) and keeps the session going.
    private func removeItems(where shouldRemove: (SwitchItem) -> Bool) {
        let selectedKey = items.indices.contains(selection) ? items[selection].key : nil
        let removedBefore = items[..<min(selection, items.count)].filter(shouldRemove).count
        items.removeAll(where: shouldRemove)
        if items.isEmpty, drilledFrom != nil {
            // Closed the app's last window (or quit it) while viewing its windows: back to the apps.
            drilledFrom?.items.removeAll(where: shouldRemove)
            if drilledFrom?.items.isEmpty == false { return drillUp() }
        }
        guard !items.isEmpty else {
            tap.endSession()
            return end()
        }
        if let selectedKey, let still = items.firstIndex(where: { $0.key == selectedKey }) {
            selection = still
        } else {
            selection = min(max(0, selection - removedBefore), items.count - 1)
        }
        view.update(items: items, selection: selection)
    }

    /// ↓ in the app row: show the selected app's windows in place, like ⌘` for that app.
    private func drillDown() {
        guard items.indices.contains(selection) else { return }
        let pid = items[selection].pid
        let windows = windowList().filter { $0.pid == pid }
        guard !windows.isEmpty else { return }   // an app with no windows: nothing to open
        drilledFrom = (items, selection)
        mode = .windows
        items = windows
        // As with ⌘`: if this is the app you're in, start on its next window.
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let firstIsCurrent = pid == front && windows[0].state == .normal && windows[0].spaceLabel == nil
        selection = firstIsCurrent && windows.count > 1 ? 1 : 0
        view.restyle(items: items, selection: selection, style: .windows)
    }

    /// ↑ while showing an app's windows: back to the app row, same app selected.
    private func drillUp() {
        guard let saved = drilledFrom else { return }
        drilledFrom = nil
        mode = .apps
        items = saved.items
        selection = min(saved.selection, items.count - 1)
        view.restyle(items: items, selection: selection, style: .apps)
    }

    private func begin(mode: SwitchMode, backward: Bool) {
        self.mode = mode
        drilledFrom = nil
        let started = CACurrentMediaTime()
        items = buildItems(mode: mode)
        if Self.debugTiming {
            NSLog("[timing] built %d items in %.2f ms", items.count, (CACurrentMediaTime() - started) * 1000)
        }
        guard !items.isEmpty else {
            sessionActive = false
            tap.endSession()   // nothing to show: don't keep swallowing keys while Option is held
            return
        }
        sessionActive = true
        if mode == .apps {
            // Badges come from the cache; re-read the Dock now (~1 ms, background) and
            // update the panel if anything changed — usually before it's even on screen.
            dockBadges.refresh { [weak self] in self?.reapplyBadges() }
        }

        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let firstIsCurrent = items[0].pid == front && items[0].state == .normal && items[0].spaceLabel == nil
        if backward {
            selection = items.count - 1
        } else {
            selection = firstIsCurrent && items.count > 1 ? 1 : 0
        }

        view.prepare(items: items, selection: selection, style: mode == .apps ? .apps : .windows)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.sessionActive else { return }
            let started = CACurrentMediaTime()
            self.view.show()
            if Self.debugTiming {
                NSLog("[timing] panel shown in %.2f ms", (CACurrentMediaTime() - started) * 1000)
            }
        }
        pendingShow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.showDelay, execute: work)
    }

    private func reapplyBadges() {
        guard sessionActive, mode == .apps, drilledFrom == nil else { return }
        for i in items.indices { items[i].badge = badge(for: items[i].pid) }
        view.update(items: items, selection: selection)
    }

    private func badge(for pid: pid_t) -> String? {
        dockBadges.badge(forBundlePath: apps[pid]?.bundlePath)
    }

    private func commit(at index: Int) {
        guard sessionActive, items.indices.contains(index) else { return end() }
        let item = items[index]
        end()
        if !item.isAppOnly { lastFocused[item.windowID] = CACurrentMediaTime() }
        focus(item)
    }

    private func end() {
        pendingShow?.cancel()
        pendingShow = nil
        view.hide()
        sessionActive = false
        items = []
        drilledFrom = nil
    }

    // MARK: Window list

    /// Option-Tab: one item per app, represented by its most recently used window
    /// (that's the window that comes forward — Pop!_OS behaviour).
    /// Option-`: every window of the frontmost app.
    private func buildItems(mode: SwitchMode) -> [SwitchItem] {
        let windows = windowList()
        switch mode {
        case .apps:
            var seen = Set<pid_t>()
            let withWindows = windows.filter { seen.insert($0.pid).inserted }
            guard showWindowlessApps else { return withWindows }
            // Order: apps with windows, then apps without, then the faded (minimized / hidden) ones.
            let extra = windowlessApps(excluding: seen)
            return withWindows.filter { $0.state == .normal } + extra.filter { $0.state == .normal }
                + withWindows.filter { $0.state != .normal } + extra.filter { $0.state != .normal }
        case .windows:
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            return windows.filter { $0.pid == front }
        }
    }

    /// Apps with no window in the list (Finder with its windows closed; in Current Space
    /// mode, also apps whose windows are all on other Desktops), most recently activated first.
    private func windowlessApps(excluding listed: Set<pid_t>) -> [SwitchItem] {
        apps.filter { !listed.contains($0.key) }
            .sorted { a, b in
                switch (lastActivated[a.key], lastActivated[b.key]) {
                case let (x?, y?): return x > y
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return a.value.launchOrder < b.value.launchOrder
                }
            }
            .map { pid, app in
                let hidden = NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
                return SwitchItem(windowID: kCGNullWindowID, pid: pid, element: app.element, title: "",
                                  appName: app.name, icon: app.icon, state: hidden ? .hidden : .normal,
                                  badge: badge(for: pid))
            }
    }

    /// Current Space: windows on screen, front-to-back (z-order ≈ most recently used).
    /// All Spaces: those plus windows on other Spaces, ordered by when each was last focused.
    /// Either way, minimized windows and windows of hidden apps follow at the end.
    private func windowList() -> [SwitchItem] {
        let snapshot = store.snapshot()
        let allSpaces = showAllSpaces
        var byID: [CGWindowID: WindowEntry] = [:]
        for list in snapshot.values { for entry in list { byID[entry.windowID] = entry } }

        var active: [SwitchItem] = []
        var dimmed: [SwitchItem] = []
        var used = Set<CGWindowID>()

        // Public API: windows currently on screen = windows on this Space, in stacking order.
        let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for info in onScreen {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? NSNumber,
                  let entry = byID[CGWindowID(number.uint32Value)],
                  let app = apps[entry.pid],
                  used.insert(entry.windowID).inserted
            else { continue }
            active.append(item(entry, app, .normal))
        }

        var spaceNames: [UInt64: String] = [:]
        if allSpaces {
            spaceNames = spaceNamesCache ?? PrivateAPI.spaceNames()
            // A Desktop we haven't seen (e.g. just added in Mission Control): rebuild the names.
            if snapshot.values.contains(where: { $0.contains { $0.spaceID.map { spaceNames[$0] == nil } ?? false } }) {
                spaceNames = PrivateAPI.spaceNames()
            }
            spaceNamesCache = spaceNames
        }
        let pids = snapshot.keys.sorted { (apps[$0]?.name ?? "") < (apps[$1]?.name ?? "") }
        for pid in pids {
            guard let app = apps[pid], let list = snapshot[pid] else { continue }
            let hidden = NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
            for entry in list where !used.contains(entry.windowID) {
                if entry.isMinimized {
                    dimmed.append(item(entry, app, .minimized))
                } else if hidden {
                    dimmed.append(item(entry, app, .hidden))
                } else if allSpaces, let space = entry.spaceID {
                    active.append(item(entry, app, .normal, spaceLabel: spaceNames[space] ?? "Other Desktop"))
                }
            }
        }

        if allSpaces {
            // Most recently focused first; windows not focused since launch keep their base order.
            active = active.enumerated().sorted { a, b in
                switch (lastFocused[a.element.windowID], lastFocused[b.element.windowID]) {
                case let (x?, y?): return x > y
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return a.offset < b.offset
                }
            }.map(\.element)
        }
        return active + dimmed
    }

    private func item(_ e: WindowEntry, _ app: AppInfo, _ state: SwitchItem.State, spaceLabel: String? = nil) -> SwitchItem {
        SwitchItem(windowID: e.windowID, pid: e.pid, element: e.element,
                   title: Self.cleanTitle(e.title, appName: app.name),
                   appName: app.name, icon: app.icon, state: state, spaceLabel: spaceLabel,
                   badge: dockBadges.badge(forBundlePath: app.bundlePath))
    }

    /// "Daily Standup - Google Docs - Google Chrome – Profile" -> "Daily Standup - Google Docs"
    static func cleanTitle(_ title: String, appName: String) -> String {
        var cut = title.endIndex
        for separator in [" - ", " — ", " – "] {
            if let range = title.range(of: separator + appName, options: [.caseInsensitive, .backwards]),
               range.lowerBound > title.startIndex, range.lowerBound < cut {
                cut = range.lowerBound
            }
        }
        let cleaned = title[..<cut].trimmingCharacters(in: .whitespaces)
        return cleaned.caseInsensitiveCompare(appName) == .orderedSame ? "" : cleaned
    }

    // MARK: Focus

    private func focus(_ item: SwitchItem) {
        guard isAllowedInTests(item.appName) else { return }
        let app = NSRunningApplication(processIdentifier: item.pid)
        if item.state == .hidden { app?.unhide() }
        if item.isAppOnly {
            // No window to raise: activate the app like the built-in switcher does (Finder
            // shows its menu bar; an app whose windows are on another Desktop moves you there).
            app?.activate(options: [])
            return
        }
        focusQueue.async {
            if item.state == .minimized {
                AXUIElementSetAttributeValue(item.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            let ok = PrivateAPI.bringToFront(pid: item.pid, windowID: item.windowID)
            AXUIElementPerformAction(item.element, kAXRaiseAction as CFString)
            // A window on another Space needs the app activated too, so macOS moves to that Space.
            if !ok || item.spaceLabel != nil {
                DispatchQueue.main.async { app?.activate(options: []) }
            }
        }
    }

    // MARK: Debug

    /// `Switcher --list`: print what Option-Tab would show right now.
    func debugPrint() {
        store.waitUntilIdle()
        dockBadges.refresh()
        dockBadges.waitUntilIdle()
        print("Private APIs: \(PrivateAPI.summary)")
        print("Accessibility trusted: \(AXIsProcessTrusted())")
        let apps = buildItems(mode: .apps)
        print("Option-Tab (\(apps.count) apps): " + apps.map { $0.appName + ($0.isAppOnly ? " (no windows)" : "") + ($0.badge.map { " (badge \($0))" } ?? "") + ($0.state == .normal ? "" : " [\($0.state)]") }
            .joined(separator: " | "))
        let windows = windowList()
        print("Windows (\(showAllSpaces ? "all Spaces" : "current Space"), \(windows.count)):")
        for item in windows {
            let state = item.state == .normal ? "" : " [\(item.state)]"
            let space = item.spaceLabel.map { " {\($0)}" } ?? ""
            print("  \(item.appName): \(item.title.isEmpty ? "(untitled)" : item.title)\(state)\(space)")
        }
    }
}
