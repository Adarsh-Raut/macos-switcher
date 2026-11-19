import AppKit
let app = AXUIElementCreateApplication(NSWorkspace.shared.frontmostApplication!.processIdentifier)
var w: CFTypeRef?; AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w)
var t: CFTypeRef?; if let w { AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &t) }
print("\(NSWorkspace.shared.frontmostApplication!.localizedName!): \((t as? String) ?? "-")")
