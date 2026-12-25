import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

/// The ONLY file that touches private symbols.
///
/// Every symbol is resolved lazily and is optional. All are read-only except two: the Dock's
/// window drag (`DockWindowCarrier`) and the Space reorder (`SkyLightDesktopReorderer`).
/// Both work with System Integrity Protection on; callers check the result of each.
public enum PrivateAPI {
    public typealias ConnectionID = Int32

    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias MainConnectionFn = @convention(c) () -> ConnectionID
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (ConnectionID) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsFn = @convention(c) (ConnectionID, Int32, CFArray) -> Unmanaged<CFArray>?
    fileprivate typealias DockDragFn = @convention(c) (Int32, UInt32) -> Void
    private typealias AllocFn = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
    private typealias ReorderInitFn = @convention(c) (UnsafeMutableRawPointer, Selector, UInt64, CFString, UInt32)
        -> UnsafeMutableRawPointer?
    private typealias InvokeFn = @convention(c) (UnsafeMutableRawPointer, Selector) -> Void

    private static let skyLight: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static func symbol(_ names: String...) -> UnsafeMutableRawPointer? {
        for name in names {
            if let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) { return p } // RTLD_DEFAULT
            if let h = skyLight, let p = dlsym(h, name) { return p }
        }
        return nil
    }

    private static let getWindow: GetWindowFn? =
        symbol("_AXUIElementGetWindow").map { unsafeBitCast($0, to: GetWindowFn.self) }
    private static let mainConnection: MainConnectionFn? =
        symbol("CGSMainConnectionID", "SLSMainConnectionID").map { unsafeBitCast($0, to: MainConnectionFn.self) }
    private static let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn? =
        symbol("CGSCopyManagedDisplaySpaces", "SLSCopyManagedDisplaySpaces")
            .map { unsafeBitCast($0, to: CopyManagedDisplaySpacesFn.self) }
    private static let copySpacesForWindows: CopySpacesForWindowsFn? =
        symbol("CGSCopySpacesForWindows", "SLSCopySpacesForWindows")
            .map { unsafeBitCast($0, to: CopySpacesForWindowsFn.self) }
    fileprivate static let dockDrag: DockDragFn? =
        symbol("CoreDockSendDragWindowMessage").map { unsafeBitCast($0, to: DockDragFn.self) }

    private static let connection: ConnectionID? = mainConnection?()

    // MARK: availability

    /// All SkyLight read-only symbols needed for native Spaces resolved.
    public static var isSpacesAvailable: Bool {
        connection != nil && copyManagedDisplaySpaces != nil && copySpacesForWindows != nil
    }

    // MARK: calls (read-only)

    /// `_AXUIElementGetWindow`.
    public static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let fn = getWindow else { return nil }
        var wid: CGWindowID = 0
        guard fn(element, &wid) == .success, wid != 0 else { return nil }
        return wid
    }

    /// `CGSCopyManagedDisplaySpaces`, bridged to Foundation.
    public static func managedDisplaySpaces() -> [[String: Any]]? {
        guard let cid = connection, let fn = copyManagedDisplaySpaces,
              let arr = fn(cid)?.takeRetainedValue() else { return nil }
        return arr as? [[String: Any]]
    }

    /// `CGSCopySpacesForWindows` with mask 0x7 (all Spaces).
    public static func spaces(forWindow id: CGWindowID) -> [SpaceID]? {
        guard let cid = connection, let fn = copySpacesForWindows else { return nil }
        let ids = [NSNumber(value: id)] as CFArray
        guard let arr = fn(cid, 0x7, ids)?.takeRetainedValue() as? [NSNumber] else { return nil }
        return arr.map { $0.uint64Value }
    }

    // MARK: Space reorder (changes state)

    private static let startReorder = sel_getUid("initWithSpaceID:displayIdentifier:index:")
    private static let runReorder = sel_getUid("invokeFallback")

    /// macOS 27's bridged operation, only if both method signatures are the ones we call
    /// (from gechr/WhichSpace, MIT).
    fileprivate static let reorderClass: AnyClass? = {
        func encoding(_ method: Method) -> String? { method_getTypeEncoding(method).map { String(cString: $0) } }
        guard #available(macOS 27, *), skyLight != nil, // loads the framework that has the class
              let cls = NSClassFromString("SLSBridgedMoveManagedSpaceToDisplayIndexOperation"),
              let start = class_getInstanceMethod(cls, startReorder),
              let run = class_getInstanceMethod(cls, runReorder),
              encoding(start) == "@36@0:8Q16@24I32", encoding(run) == "v16@0:8" else { return nil }
        return cls
    }()

    fileprivate static func reorder(space: SpaceID, displayIdentifier: String, index: UInt32) -> Bool {
        let alloc = sel_getUid("alloc")
        guard let cls = reorderClass, let meta = object_getClass(cls),
              let allocIMP = class_getMethodImplementation(meta, alloc),
              let startIMP = class_getMethodImplementation(cls, startReorder),
              let runIMP = class_getMethodImplementation(cls, runReorder),
              let allocated = unsafeBitCast(allocIMP, to: AllocFn.self)(cls, alloc),
              // init consumes alloc's +1 (releasing it on failure) and returns +1.
              let operation = unsafeBitCast(startIMP, to: ReorderInitFn.self)(
                  allocated, startReorder, space, displayIdentifier as CFString, index) else { return false }
        unsafeBitCast(runIMP, to: InvokeFn.self)(operation, runReorder)
        Unmanaged<AnyObject>.fromOpaque(operation).release()
        return true
    }
}

/// `CoreDockSendDragWindowMessage`: 1 starts holding a window, 2 releases it.
public final class DockWindowCarrier: WindowCarrier {
    public init() {}
    public var isAvailable: Bool { PrivateAPI.dockDrag != nil }
    public func begin(_ window: CGWindowID) { PrivateAPI.dockDrag?(1, window) }
    public func end(_ window: CGWindowID) { PrivateAPI.dockDrag?(2, window) }
}

public final class SkyLightDesktopReorderer: DesktopReordering {
    public init() {}
    public var isAvailable: Bool { PrivateAPI.reorderClass != nil }

    public func move(space: SpaceID, display: DisplayID, to position: Int) -> Bool {
        // The operation takes the display's identifier string, as listed with the Space.
        let entry = PrivateAPI.managedDisplaySpaces()?.first { entry in
            (entry["Spaces"] as? [[String: Any]] ?? []).contains { ManagedSpacesParser.spaceID($0) == space }
        }
        guard position >= 0, let identifier = entry?["Display Identifier"] as? String else { return false }
        return PrivateAPI.reorder(space: space, displayIdentifier: identifier, index: UInt32(position))
    }
}
