// keylat <n> <gapMs>: posts n harmless F19 key presses at the HID level and measures how long each takes to
// reach a listen-only tap at the end of the session pipeline (i.e. after every other tap, including Switcher's).
import AppKit
let n = Int(CommandLine.arguments[1])!, gap = UInt32(CommandLine.arguments[2])!
var sent: [Int64: Double] = [:], lat: [Double] = []
func now() -> Double { CFAbsoluteTimeGetCurrent() * 1000 }
let cb: CGEventTapCallBack = { _, type, e, _ in
    if type == .keyDown, e.getIntegerValueField(.keyboardEventKeycode) == 80 {
        let id = e.getIntegerValueField(.eventSourceUserData)
        if let t = sent[id] { lat.append(now() - t) }
    }
    return Unmanaged.passUnretained(e)
}
let tap = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                            eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue), callback: cb, userInfo: nil)!
CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
CGEvent.tapEnable(tap: tap, enable: true)
let src = CGEventSource(stateID: .privateState)
for i in 0..<n {
    CFRunLoopRunInMode(.defaultMode, Double(gap) / 1000, false)
    src?.userData = Int64(i)
    let d = CGEvent(keyboardEventSource: src, virtualKey: 80, keyDown: true)!   // F19: no app uses it
    sent[Int64(i)] = now(); d.post(tap: .cghidEventTap)
    CGEvent(keyboardEventSource: src, virtualKey: 80, keyDown: false)!.post(tap: .cghidEventTap)
}
CFRunLoopRunInMode(.defaultMode, 0.3, false)
let s = lat.sorted()
func p(_ q: Double) -> String { s.isEmpty ? "-" : String(format: "%.2f", s[min(s.count - 1, Int(Double(s.count) * q))]) }
print("received \(s.count)/\(n)  median \(p(0.5)) ms  p95 \(p(0.95)) ms  max \(p(1.0)) ms")
