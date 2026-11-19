import Foundation
let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
typealias MainConn = @convention(c) () -> Int32
typealias Active = @convention(c) (Int32) -> UInt64
let c = unsafeBitCast(dlsym(sky, "SLSMainConnectionID")!, to: MainConn.self)()
print(unsafeBitCast(dlsym(sky, "SLSGetActiveSpace")!, to: Active.self)(c))
