import AppKit
for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? [] where (w[kCGWindowOwnerName as String] as? String) == "Switcher" && (w[kCGWindowLayer as String] as? Int) == 0 {
    let b = w[kCGWindowBounds as String] as! [String: Double]; print(Int(b["X"]!), Int(b["Y"]!), Int(b["Width"]!), Int(b["Height"]!))
}
