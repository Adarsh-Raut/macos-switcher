import Foundation
let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
typealias MainConn = @convention(c) () -> Int32
typealias IsOrderedIn = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Bool>) -> Int32
let c = unsafeBitCast(dlsym(sky, "SLSMainConnectionID")!, to: MainConn.self)()
guard let sym = dlsym(sky, "SLSWindowIsOrderedIn") else { print("missing"); exit(1) }
let f = unsafeBitCast(sym, to: IsOrderedIn.self)
for a in CommandLine.arguments.dropFirst() { var v = false; let e = f(c, UInt32(a)!, &v); print(a, "err=\(e) orderedIn=\(v)") }
