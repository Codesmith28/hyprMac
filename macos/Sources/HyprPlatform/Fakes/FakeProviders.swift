import CoreGraphics
import Foundation

/// `WindowServerQuery` over a `FakeDesktop`: on-screen windows, front to back.
public final class FakeWindowServer: WindowServerQuery {
    let desk: FakeDesktop
    init(_ desk: FakeDesktop) { self.desk = desk }

    public func onscreenWindows() -> [OnscreenWindow] { allWindows().filter(\.isOnscreen) }

    public func allWindows() -> [OnscreenWindow] {
        desk.locked {
            desk.resolvePendingSwitch()
            return desk.zOrder.compactMap { r in
                guard let w = desk.windowTable[r] else { return nil }
                return OnscreenWindow(id: r.windowID, pid: r.pid, layer: w.layer, bounds: w.frame, alpha: w.alpha,
                                      isOnscreen: desk.onscreen(w))
            }
        }
    }
}

/// `SpaceProvider` over a `FakeDesktop`. Minimized windows report no Spaces (assumed to match
/// `CGSCopySpacesForWindows`). With `desk.spacesUnavailable` it behaves like the SkyLight fallback.
public final class FakeSpaceProvider: SpaceProvider {
    let desk: FakeDesktop
    public var spacesOverride: ((CGWindowID) -> [SpaceID]?)? {
        get { desk.locked { desk.spacesOfWindowOverride } }
        set { desk.locked { desk.spacesOfWindowOverride = newValue } }
    }
    init(_ desk: FakeDesktop) { self.desk = desk }

    public var isNativeSpacesAvailable: Bool { desk.locked { !desk.spacesUnavailable } }

    public func activeSpace(display: DisplayID) -> SpaceID {
        desk.locked {
            if desk.spacesUnavailable { return SyntheticSpaces.id(for: display) }
            desk.resolvePendingSwitch()
            return desk.displayList.first { $0.info.id == display }?.active ?? SyntheticSpaces.id(for: display)
        }
    }

    public func spaces(display: DisplayID) -> [SpaceInfo] {
        desk.locked {
            if desk.spacesUnavailable { return SyntheticSpaces.spaces(display: display) }
            return desk.displayList.first { $0.info.id == display }?.spaces ?? SyntheticSpaces.spaces(display: display)
        }
    }

    public func spaces(of window: CGWindowID) -> [SpaceID] {
        desk.locked {
            if let custom = desk.spacesOfWindowOverride?(window) { return custom }
            guard !desk.spacesUnavailable,
                  let w = desk.windowTable.values.first(where: { $0.ref.windowID == window }), !w.minimized,
                  !w.inTransition else { return [] }
            return [w.space]
        }
    }
}

public final class FakeDisplayProvider: DisplayProvider {
    let desk: FakeDesktop
    init(_ desk: FakeDesktop) { self.desk = desk }
    public func displays() -> [DisplayInfo] { desk.locked { desk.displayList.map(\.info) } }
}

public final class FakeAppProvider: AppProvider {
    let desk: FakeDesktop
    init(_ desk: FakeDesktop) { self.desk = desk }
    public func runningApplications() -> [AppInfo] {
        desk.locked { desk.appTable.values.map(\.info).sorted { $0.pid < $1.pid } }
    }
    public func application(pid: pid_t) -> AppInfo? { desk.locked { desk.appTable[pid]?.info } }
}

/// Settable `SystemStateQuery`.
public final class FakeSystemState: SystemStateQuery {
    public var isStageManagerEnabled = false
    public var displaysHaveSeparateSpaces = true
    public var isRectangleRunning = false
    public init() {}
}
