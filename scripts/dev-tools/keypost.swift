// Posts synthetic key/mouse events for testing. Steps: opt+ opt- cmd+ cmd- shift+ shift- tab grave esc q h w ret left right
// sleep:MS  shot:PATH  move:X,Y  click:X,Y
import CoreGraphics
import Foundation
let src = CGEventSource(stateID: .hidSystemState)
var flags: CGEventFlags = []
func post(_ code: CGKeyCode, _ down: Bool, type: CGEventType? = nil) {
    let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)!
    if let type { e.type = type }
    e.flags = flags
    e.post(tap: .cghidEventTap)
    usleep(8000)
}
func tapKey(_ code: CGKeyCode) { post(code, true); post(code, false) }
func mouse(_ type: CGEventType, _ p: CGPoint) {
    CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap)
    usleep(8000)
}
let keys: [String: CGKeyCode] = ["tab": 48, "grave": 50, "esc": 53, "q": 12, "h": 4, "w": 13, "ret": 36, "left": 123, "right": 124, "down": 125, "up": 126]
for step in CommandLine.arguments.dropFirst() {
    switch step {
    case "opt+": flags.insert(.maskAlternate); post(58, true, type: .flagsChanged)
    case "opt-": flags.remove(.maskAlternate); post(58, false, type: .flagsChanged)
    case "cmd+": flags.insert(.maskCommand); post(55, true, type: .flagsChanged)
    case "cmd-": flags.remove(.maskCommand); post(55, false, type: .flagsChanged)
    case "shift+": flags.insert(.maskShift); post(56, true, type: .flagsChanged)
    case "shift-": flags.remove(.maskShift); post(56, false, type: .flagsChanged)
    default:
        if let code = keys[step] { tapKey(code); continue }
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { print("bad step \(step)"); continue }
        switch parts[0] {
        case "sleep": usleep(UInt32(parts[1])! * 1000)
        case "shot":
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", parts[1]]
            try! p.run(); p.waitUntilExit()
        case "move", "click":
            let xy = parts[1].split(separator: ",").map { Double($0)! }
            let pt = CGPoint(x: xy[0], y: xy[1])
            mouse(.mouseMoved, pt)
            if parts[0] == "click" { mouse(.leftMouseDown, pt); mouse(.leftMouseUp, pt) }
        default: print("bad step \(step)")
        }
    }
}
