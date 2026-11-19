import CoreGraphics; import Foundation
let code: CGKeyCode = CommandLine.arguments[1] == "right" ? 124 : 123
let src = CGEventSource(stateID: .hidSystemState)
for down in [true, false] { let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)!; e.flags = [.maskControl, .maskSecondaryFn, .maskNumericPad]; e.post(tap: .cghidEventTap); usleep(20000) }
