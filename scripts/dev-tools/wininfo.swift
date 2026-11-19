import AppKit
let names = Set(CommandLine.arguments.dropFirst())
for w in (CGWindowListCopyWindowInfo([.optionAll], 0) as? [[String: Any]]) ?? [] {
    guard let owner = w[kCGWindowOwnerName as String] as? String, names.contains(owner), (w[kCGWindowLayer as String] as? Int) == 0 else { continue }
    print(owner, w[kCGWindowNumber as String]!, "alpha:", w[kCGWindowAlpha as String]!, "bounds:", w[kCGWindowBounds as String]!, "onscreen:", w[kCGWindowIsOnscreen as String] ?? "nil", "sharing:", w[kCGWindowSharingState as String]!, "store:", w[kCGWindowStoreType as String]!)
}
