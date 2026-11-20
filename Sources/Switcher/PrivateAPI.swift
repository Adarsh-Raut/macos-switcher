import AppKit
import ApplicationServices

/// Undocumented macOS functions. Nothing needs to be "allowed" for these — they are
/// looked up at runtime, and if a future macOS removes one, we fall back gracefully.
enum PrivateAPI {
    private static let appServices = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static func load<T>(_ name: String, _ handle: UnsafeMutableRawPointer?) -> T? {
        guard let handle, let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }

    // MARK: Accessibility

    private typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias AXCreateRemoteFn = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private static let axGetWindow: AXGetWindowFn? = load("_AXUIElementGetWindow", appServices)
    private static let axCreateRemote: AXCreateRemoteFn? = load("_AXUIElementCreateWithRemoteToken", appServices)

    // MARK: Focus

    private typealias GetPSNFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFrontFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> Int32
    private typealias PostEventFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> Int32
    private static let getPSN: GetPSNFn? = load("GetProcessForPID", appServices)
    private static let setFront: SetFrontFn? = load("_SLPSSetFrontProcessWithOptions", skyLight)
    private static let postEvent: PostEventFn? = load("SLPSPostEventRecordTo", skyLight)

    // MARK: Spaces

    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias CopyDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private static let mainConnection: MainConnectionFn? = load("SLSMainConnectionID", skyLight)
    private static let copySpacesForWindows: CopySpacesForWindowsFn? = load("SLSCopySpacesForWindows", skyLight)
    private static let copyDisplaySpaces: CopyDisplaySpacesFn? = load("SLSCopyManagedDisplaySpaces", skyLight)
    private static let connection: Int32 = mainConnection?() ?? 0

    static var summary: String {
        let names: [(String, Bool)] = [
            ("AXGetWindow", axGetWindow != nil), ("AXRemoteToken", axCreateRemote != nil),
            ("GetPSN", getPSN != nil), ("SLPSSetFront", setFront != nil), ("SLPSPostEvent", postEvent != nil),
            ("SpacesForWindows", copySpacesForWindows != nil), ("DisplaySpaces", copyDisplaySpaces != nil),
        ]
        return names.map { "\($0.0)=\($0.1)" }.joined(separator: " ")
    }

    /// Whether the "All Spaces" option can work on this macOS.
    static var supportsAllSpaces: Bool {
        axCreateRemote != nil && copySpacesForWindows != nil && copyDisplaySpaces != nil && connection != 0
    }

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let fn = axGetWindow else { return nil }
        var id: CGWindowID = 0
        return fn(element, &id) == .success && id != 0 ? id : nil
    }

    /// Finds AX elements for windows the normal AX API won't return (those on other Spaces)
    /// by trying the app's internal element IDs — the technique AltTab uses.
    /// Stops early once all `wanted` windows are found, after `budget` seconds, or if the app is unresponsive.
    static func findWindowElements(pid: pid_t, wanted: Set<CGWindowID>, budget: TimeInterval = 0.25) -> [CGWindowID: AXUIElement] {
        guard let create = axCreateRemote, !wanted.isEmpty else { return [:] }
        var found: [CGWindowID: AXUIElement] = [:]
        let deadline = CFAbsoluteTimeGetCurrent() + budget
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
        token.replaceSubrange(4..<8, with: withUnsafeBytes(of: Int32(0)) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f636f)) { Data($0) })   // "coco"

        for elementID in UInt64(0)..<UInt64(2000) {
            token.replaceSubrange(12..<20, with: withUnsafeBytes(of: elementID) { Data($0) })
            guard let element = create(token as CFData)?.takeRetainedValue() else { continue }
            var subrole: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
            if err == .cannotComplete { break }   // app not responding: give up rather than stall
            // Same window kinds WindowStore accepts (it applies the title/size rule for AXUnknown).
            // Parts of a window (toolbars…) report its window ID too, and many have subrole
            // AXUnknown — so for anything but a standard window, also require role AXWindow.
            guard err == .success,
                  let kind = subrole as? String,
                  [kAXStandardWindowSubrole, kAXDialogSubrole, kAXUnknownSubrole].contains(kind),
                  kind == kAXStandardWindowSubrole || isWindowRole(element),
                  let wid = windowID(of: element), wanted.contains(wid) else {
                if CFAbsoluteTimeGetCurrent() > deadline { break }
                continue
            }
            found[wid] = element
            if found.count == wanted.count || CFAbsoluteTimeGetCurrent() > deadline { break }
        }
        return found
    }

    private static func isWindowRole(_ element: AXUIElement) -> Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success
            && (role as? String) == kAXWindowRole
    }

    /// Space ID of each window (windows that belong to no Space are invisible helpers and are omitted).
    static func spaces(for windowIDs: [CGWindowID]) -> [CGWindowID: UInt64] {
        guard let copy = copySpacesForWindows, connection != 0, !windowIDs.isEmpty else { return [:] }
        var result: [CGWindowID: UInt64] = [:]
        for wid in windowIDs {
            let spaces = copy(connection, 0x7, [wid] as CFArray)?.takeRetainedValue() as? [NSNumber] ?? []
            if let first = spaces.first { result[wid] = first.uint64Value }
        }
        return result
    }

    /// Mission Control names for every Space: "Desktop 1", "Desktop 2"…, or "Full Screen".
    static func spaceNames() -> [UInt64: String] {
        guard let copy = copyDisplaySpaces, connection != 0,
              let displays = copy(connection)?.takeRetainedValue() as? [[String: Any]] else { return [:] }
        var names: [UInt64: String] = [:]
        for display in displays {
            var desktop = 0
            for space in display["Spaces"] as? [[String: Any]] ?? [] {
                guard let id = (space["ManagedSpaceID"] as? NSNumber)?.uint64Value else { continue }
                if (space["type"] as? NSNumber)?.intValue == 4 {
                    names[id] = "Full Screen"
                } else {
                    desktop += 1
                    names[id] = "Desktop \(desktop)"
                }
            }
        }
        return names
    }

    /// Brings `windowID` of process `pid` to the front and makes it the key window.
    /// Returns false if the private functions are unavailable or fail.
    static func bringToFront(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard let getPSN, let setFront, let postEvent else { return false }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return false }
        let userGenerated: UInt32 = 0x200
        guard setFront(&psn, windowID, userGenerated) == 0 else { return false }

        // "Make key window" event record (same technique as yabai / AltTab).
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        withUnsafeBytes(of: windowID.littleEndian) { wid in
            for i in 0..<4 { bytes[0x3c + i] = wid[i] }
        }
        for i in 0x20..<0x30 { bytes[i] = 0xff }
        bytes[0x08] = 0x01
        _ = bytes.withUnsafeMutableBufferPointer { postEvent(&psn, $0.baseAddress!) }
        bytes[0x08] = 0x02
        _ = bytes.withUnsafeMutableBufferPointer { postEvent(&psn, $0.baseAddress!) }
        return true
    }
}
