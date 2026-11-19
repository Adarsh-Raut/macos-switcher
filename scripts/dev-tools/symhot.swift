import Foundation
let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
for n in ["CGSGetSymbolicHotKeyValue","SLSGetSymbolicHotKeyValue","CGSSetSymbolicHotKeyEnabled","SLSSetSymbolicHotKeyEnabled","CGSIsSymbolicHotKeyEnabled","SLSIsSymbolicHotKeyEnabled"] {
    print(n, dlsym(sky, n) != nil)
}
typealias GetVal = @convention(c) (Int32, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt32>) -> Int32
typealias IsEnabled = @convention(c) (Int32) -> Bool
let get = unsafeBitCast(dlsym(sky, "SLSGetSymbolicHotKeyValue")!, to: GetVal.self)
let isOn = unsafeBitCast(dlsym(sky, "SLSIsSymbolicHotKeyEnabled")!, to: IsEnabled.self)
for id in Int32(0)...Int32(40) {
    var ch: UInt16 = 0, key: UInt16 = 0; var mods: UInt32 = 0
    if get(id, &ch, &key, &mods) == 0 && key != 0xFFFF {
        var m: [String] = []
        if mods & 0x100000 != 0 { m.append("cmd") }; if mods & 0x80000 != 0 { m.append("opt") }
        if mods & 0x40000 != 0 { m.append("ctrl") }; if mods & 0x20000 != 0 { m.append("shift") }
        print("id \(id): keycode \(key) mods \(m.joined(separator: "+")) enabled=\(isOn(id))")
    }
}
