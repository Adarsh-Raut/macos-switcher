// bench <discover|panel|tap> <cmd|opt> [owner] [runs]
// panel: press mod+Tab and hold; time until a window owned by <owner> appears (layer > 0). Then Esc.
// tap:   press and release mod+Tab instantly; time until the focused app changes. Then switch back.
import AppKit
let args = CommandLine.arguments
let mode = args[1], useCmd = args[2] == "cmd", owner = args.count > 3 ? args[3] : "", runs = args.count > 4 ? Int(args[4])! : 5
let src = CGEventSource(stateID: .hidSystemState)
let modFlag: CGEventFlags = useCmd ? .maskCommand : .maskAlternate
let modKey: CGKeyCode = useCmd ? 55 : 58
func key(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags, _ type: CGEventType? = nil) {
    let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)!
    if let type { e.type = type }
    e.flags = flags; e.post(tap: .cghidEventTap)
}
func now() -> Double { CFAbsoluteTimeGetCurrent() * 1000 }
func overlayWindows() -> [String] {
    ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? []).compactMap {
        guard let l = $0[kCGWindowLayer as String] as? Int, l > 0, let o = $0[kCGWindowOwnerName as String] as? String,
              (($0[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01 else { return nil }
        let b = $0[kCGWindowBounds as String] as? [String: Double] ?? [:]
        return "\(o)|L\(l)|\(Int(b["Width"] ?? 0))x\(Int(b["Height"] ?? 0))"
    }
}
func focusedPID() -> pid_t {
    var v: CFTypeRef?
    AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &v)
    var pid: pid_t = 0; if let v { AXUIElementGetPid(v as! AXUIElement, &pid) }; return pid
}
func press() { key(modKey, true, modFlag, .flagsChanged); key(48, true, modFlag); key(48, false, modFlag) }
func release() { key(modKey, false, [], .flagsChanged) }
func median(_ a: [Double]) -> Double { let s = a.sorted(); return s[s.count / 2] }

switch mode {
case "discover":
    let before = Set(overlayWindows()); press(); usleep(500_000)
    print(Set(overlayWindows()).subtracting(before)); key(53, true, modFlag); key(53, false, modFlag); release()
case "idlepanel":
    // Warm the benchmark itself, then sit idle, then time one press.
    for _ in 0..<20 { _ = overlayWindows(); _ = focusedPID() }
    press(); usleep(300_000); key(53, true, modFlag); key(53, false, modFlag); release()
    usleep(UInt32(runs) * 1_000_000)
    let t0 = now(); press(); var t: Double = -1
    while now() - t0 < 1000 {
        if overlayWindows().contains(where: { w in
            guard w.hasPrefix(owner + "|"), let size = w.split(separator: "|").last else { return false }
            let d = size.split(separator: "x").compactMap { Int($0) }
            return d.count == 2 && d[0] >= 300 && d[1] >= 100 }) { t = now() - t0; break }
        usleep(1000)
    }
    key(53, true, modFlag); key(53, false, modFlag); release()
    print(String(format: "%.0f", t))
case "panel":
    for _ in 0..<20 { _ = overlayWindows(); _ = focusedPID() }
    var times: [Double] = []
    for _ in 0..<runs {
        usleep(400_000)
        let t0 = now(); press(); var t: Double = -1
        while now() - t0 < 1000 {
            if overlayWindows().contains(where: { w in
                guard w.hasPrefix(owner + "|"), let size = w.split(separator: "|").last else { return false }
                let d = size.split(separator: "x").compactMap { Int($0) }
                return d.count == 2 && d[0] >= 300 && d[1] >= 100 }) { t = now() - t0; break }
            usleep(1000)
        }
        key(53, true, modFlag); key(53, false, modFlag); release()
        times.append(t)
    }
    print("panel appears (ms):", times.map { String(format: "%.0f", $0) }.joined(separator: " "), " median", String(format: "%.0f", median(times)))
case "tap":
    var times: [Double] = []
    for _ in 0..<runs {
        usleep(500_000)
        let start = focusedPID(); let t0 = now(); press(); release(); var t: Double = -1
        while now() - t0 < 1500 { if focusedPID() != start { t = now() - t0; break }; usleep(1000) }
        times.append(t)
    }
    print("app switched (ms):", times.map { String(format: "%.0f", $0) }.joined(separator: " "), " median", String(format: "%.0f", median(times)))
case "tapwin":
    // Quick tap; time until the topmost normal window on screen belongs to a different app (what you see change).
    func topPID() -> pid_t {
        for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]]) ?? [] {
            if (w[kCGWindowLayer as String] as? Int) == 0, let p = w[kCGWindowOwnerPID as String] as? Int32 { return p }
        }
        return 0
    }
    for _ in 0..<20 { _ = topPID(); _ = focusedPID() }
    var focus: [Double] = [], visible: [Double] = []
    for _ in 0..<runs {
        usleep(600_000)
        let startTop = topPID(), startFocus = focusedPID()
        let t0 = now(); press(); release()
        var tf: Double = -1, tv: Double = -1
        while now() - t0 < 1500 && (tf < 0 || tv < 0) {
            if tf < 0 && focusedPID() != startFocus { tf = now() - t0 }
            if tv < 0 && topPID() != startTop { tv = now() - t0 }
            usleep(500)
        }
        focus.append(tf); visible.append(tv)
    }
    print("focus changed (ms):", focus.map { String(format: "%.0f", $0) }.joined(separator: " "), " median", String(format: "%.0f", median(focus)))
    print("window on top (ms):", visible.map { String(format: "%.0f", $0) }.joined(separator: " "), " median", String(format: "%.0f", median(visible)))
default: break
}
