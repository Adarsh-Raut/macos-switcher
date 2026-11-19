import Foundation
let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
typealias MainConn = @convention(c) () -> Int32
typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
let c = unsafeBitCast(dlsym(sky, "SLSMainConnectionID")!, to: MainConn.self)()
let displays = unsafeBitCast(dlsym(sky, "SLSCopyManagedDisplaySpaces")!, to: CopyDisplaySpaces.self)(c)!.takeRetainedValue() as! [[String: Any]]
for d in displays {
    let current = (d["Current Space"] as? [String: Any])?["ManagedSpaceID"] ?? "?"
    print("display \(d["Display Identifier"] ?? "?") current=\(current)")
    for s in d["Spaces"] as? [[String: Any]] ?? [] {
        print("   id=\(s["ManagedSpaceID"] ?? "?") type=\(s["type"] ?? "?") uuid=\(String(describing: s["uuid"] ?? "").prefix(8))")
    }
}
