// axwins <AppName>: every AX window of the app (role, subrole, title, window ID, modal)
// next to every window-server window it owns (layer, on-screen). Used to see why a
// window is or isn't listed by Switcher.
import AppKit
let name = CommandLine.arguments.dropFirst().first ?? ""
guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) else { print("not running"); exit(1) }
typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
let getWindow = unsafeBitCast(dlsym(dlopen(nil, RTLD_NOW), "_AXUIElementGetWindow"), to: GetWindow.self)
func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, a as CFString, &v); return v }
let ax = AXUIElementCreateApplication(app.processIdentifier)
print("AX windows:")
for w in (attr(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
    var id: CGWindowID = 0; _ = getWindow(w, &id)
    let sheets = ((attr(w, kAXChildrenAttribute) as? [AXUIElement]) ?? []).filter { (attr($0, kAXRoleAttribute) as? String) == "AXSheet" }.count
    print("  id=\(id) role=\(attr(w, kAXRoleAttribute) as? String ?? "?") subrole=\(attr(w, kAXSubroleAttribute) as? String ?? "?") modal=\(attr(w, kAXModalAttribute) as? Bool ?? false) sheets=\(sheets) title=\"\(attr(w, kAXTitleAttribute) as? String ?? "")\"")
}
print("Window server:")
for w in (CGWindowListCopyWindowInfo([.optionAll], 0) as? [[String: Any]]) ?? [] where (w[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier {
    print("  id=\(w[kCGWindowNumber as String]!) layer=\(w[kCGWindowLayer as String]!) onscreen=\(w[kCGWindowIsOnscreen as String] ?? false) alpha=\(w[kCGWindowAlpha as String]!) name=\"\(w[kCGWindowName as String] ?? "")\" bounds=\(w[kCGWindowBounds as String]!)")
}
