import AppKit
typealias GetWin = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
let getWin = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")!, to: GetWin.self)
typealias CopySpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
typealias MainConn = @convention(c) () -> Int32
let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
let conn = unsafeBitCast(dlsym(sky, "SLSMainConnectionID")!, to: MainConn.self)()
let copySpaces = unsafeBitCast(dlsym(sky, "SLSCopySpacesForWindows")!, to: CopySpaces.self)
let onScreen = Set(((CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]]) ?? []).compactMap { $0[kCGWindowNumber as String] as? UInt32 })
let all = ((CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], 0) as? [[String: Any]]) ?? [])
let regular = Dictionary(uniqueKeysWithValues: NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map { ($0.processIdentifier, $0.localizedName ?? "?") })
for app in regular.sorted(by: { $0.value < $1.value }) {
    let el = AXUIElementCreateApplication(app.key)
    var v: CFTypeRef?; AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &v)
    var axIDs = Set<UInt32>()
    for w in (v as? [AXUIElement]) ?? [] { var id: CGWindowID = 0; if getWin(w, &id) == .success { axIDs.insert(id) } }
    // CG candidates: layer 0, reasonable size, belongs to app
    let cg = all.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == app.key && ($0[kCGWindowLayer as String] as? Int) == 0 }
        .filter { let b = $0[kCGWindowBounds as String] as? [String: Double] ?? [:]; return (b["Width"] ?? 0) > 100 && (b["Height"] ?? 0) > 100 }
        .compactMap { $0[kCGWindowNumber as String] as? UInt32 }
    let offscreen = cg.filter { !onScreen.contains($0) }
    var spaceInfo: [String] = []
    for id in offscreen {
        let sp = copySpaces(conn, 0x7, [id] as CFArray)?.takeRetainedValue() as? [Int] ?? []
        spaceInfo.append("\(id)@\(sp)\(axIDs.contains(id) ? "+AX" : "")")
    }
    print("\(app.value): AX=\(axIDs.count) CG(onscreen)=\(cg.count - offscreen.count) CG(offscreen)=\(offscreen.count) \(spaceInfo.joined(separator: " "))")
}
print("titles readable from CG:", all.contains { ($0[kCGWindowName as String] as? String)?.isEmpty == false })
