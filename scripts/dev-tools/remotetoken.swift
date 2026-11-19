import AppKit
let pid = pid_t(CommandLine.arguments[1])!, target = CGWindowID(CommandLine.arguments[2])!
let doFocus = CommandLine.arguments.count > 3
let appServices = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
typealias CreateRemote = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
typealias GetWin = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
guard let sym = dlsym(appServices, "_AXUIElementCreateWithRemoteToken") else { print("symbol missing"); exit(1) }
let create = unsafeBitCast(sym, to: CreateRemote.self)
let getWin = unsafeBitCast(dlsym(appServices, "_AXUIElementGetWindow")!, to: GetWin.self)
let t0 = CFAbsoluteTimeGetCurrent()
var found: AXUIElement?
var tried = 0
for elementID in UInt64(0)..<UInt64(1000) {
    var token = Data(count: 20)
    token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
    token.replaceSubrange(4..<8, with: withUnsafeBytes(of: Int32(0)) { Data($0) })
    token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f636f)) { Data($0) })
    token.replaceSubrange(12..<20, with: withUnsafeBytes(of: elementID) { Data($0) })
    tried += 1
    guard let el = create(token as CFData)?.takeRetainedValue() else { continue }
    var role: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &role) == .success else { continue }
    var wid: CGWindowID = 0
    if getWin(el, &wid) == .success, wid == target { found = el; break }
}
let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
var title: CFTypeRef?
if let found { AXUIElementCopyAttributeValue(found, kAXTitleAttribute as CFString, &title) }
print(String(format: "found=%@ after %d ids in %.1f ms title=%@", found != nil ? "yes" : "no", tried, ms, (title as? String) ?? "-"))
if doFocus, let found {
    NSRunningApplication(processIdentifier: pid)?.activate(options: [])
    print("raise:", AXUIElementPerformAction(found, kAXRaiseAction as CFString).rawValue)
}
