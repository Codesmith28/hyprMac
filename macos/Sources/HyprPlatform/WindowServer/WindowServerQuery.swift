import CoreGraphics
import Foundation

/// Window-server view of on-screen windows (front to back).
public protocol WindowServerQuery: AnyObject {
    /// `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` — windows visible on the current
    /// Space(s) of every display, front to back.
    func onscreenWindows() -> [OnscreenWindow]
    /// Every window on every Space; `isOnscreen` tells which show; front to back only among those.
    func allWindows() -> [OnscreenWindow]
    /// Window-server bounds of one window, nil when it isn't on screen.
    func bounds(of id: CGWindowID) -> CGRect?
}

extension WindowServerQuery {
    public func bounds(of id: CGWindowID) -> CGRect? {
        onscreenWindows().first { $0.id == id }?.bounds
    }
}

public final class SystemWindowServerQuery: WindowServerQuery {
    public init() {}

    public func onscreenWindows() -> [OnscreenWindow] {
        list([.optionOnScreenOnly, .excludeDesktopElements])
    }

    public func allWindows() -> [OnscreenWindow] {
        list([.optionAll, .excludeDesktopElements])
    }

    private func list(_ opts: CGWindowListOption) -> [OnscreenWindow] {
        guard let raw = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return WindowListParser.parse(raw)
    }

    /// One-window query: cheap enough to poll while a throw waits for the drag to take hold.
    public func bounds(of id: CGWindowID) -> CGRect? {
        guard let raw = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]] else { return nil }
        return WindowListParser.parse(raw).first { $0.id == id && $0.isOnscreen }?.bounds
    }
}

/// Pure parser for `CGWindowListCopyWindowInfo` dictionaries.
public enum WindowListParser {
    public static func parse(_ raw: [[String: Any]]) -> [OnscreenWindow] {
        raw.compactMap { d in
            guard let id = (d[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (d[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { return nil }
            var bounds = CGRect.zero
            if let b = d[kCGWindowBounds as String] as? NSDictionary {
                bounds = CGRect(dictionaryRepresentation: b as CFDictionary) ?? .zero
            }
            return OnscreenWindow(
                id: id, pid: pid,
                layer: (d[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                bounds: bounds,
                alpha: (d[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1,
                isOnscreen: (d[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false)
        }
    }
}
