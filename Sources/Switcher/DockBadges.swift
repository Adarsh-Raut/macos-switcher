import AppKit
import ApplicationServices

/// Reads app badges ("1" on System Settings, unread counts on Mail…) from the Dock's
/// accessibility tree: each Dock item exposes its badge text as `AXStatusLabel`.
///
/// The read happens on a background queue — at launch and whenever a switcher session
/// starts — and never in the hotkey path. A warm read of the whole Dock takes ~1 ms,
/// so a fresh result is normally in before the panel appears (50 ms later).
final class DockBadges {
    private let queue = DispatchQueue(label: "switcher.dock-badges", qos: .userInitiated)
    private let lock = NSLock()
    private var badges: [String: String] = [:]   // app bundle path -> badge text
    private var dock: AXUIElement?
    private var dockPID: pid_t = 0

    /// Cached badge for an app bundle path (main thread or any thread).
    func badge(forBundlePath path: String?) -> String? {
        guard let path else { return nil }
        lock.lock(); defer { lock.unlock() }
        return badges[path]
    }

    /// Re-reads the Dock in the background. `changed` runs on the main thread, only if
    /// any badge differs from the cached ones.
    func refresh(changed: (() -> Void)? = nil) {
        queue.async { [self] in
            let fresh = read()
            lock.lock()
            let didChange = fresh != badges
            if let fresh, didChange { badges = fresh }
            lock.unlock()
            if didChange, fresh != nil, let changed { DispatchQueue.main.async(execute: changed) }
        }
    }

    /// Blocks until queued reads finish (`--list` only).
    func waitUntilIdle() { queue.sync {} }

    // MARK: Background

    private func read() -> [String: String]? {
        guard let dock = dockElement() else { return nil }
        var result: [String: String] = [:]
        for list in children(of: dock) {
            for item in children(of: list) {
                var values: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(
                        item, ["AXStatusLabel", kAXURLAttribute] as CFArray, [], &values) == .success,
                      let pair = values as? [Any], pair.count == 2,
                      let label = pair[0] as? String, !label.isEmpty,
                      let url = pair[1] as? URL
                else { continue }
                result[url.standardizedFileURL.path] = label
            }
        }
        return result
    }

    private func dockElement() -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return nil }
        if dock == nil || dockPID != app.processIdentifier {   // the Dock restarts sometimes
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.25)
            dock = element
            dockPID = app.processIdentifier
        }
        return dock
    }

    private func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success
        else { return [] }
        return value as? [AXUIElement] ?? []
    }
}
