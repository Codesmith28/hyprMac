import CoreGraphics
import Foundation
import HyprPlatform

/// Hyprland-style user resize and drag-to-move.
/// - A drag that changed a tiled window's SIZE is adopted on mouse-up: the engine moves the adjacent
///   split ratios (`Engine.resize`) and the neighbours reflow.
/// - A tiled window dropped with the cursor on another tile splits that tile and takes the cursor's half;
///   the tiles it left take its room (`Engine.drop`).
/// - A drag of a floating window updates its recorded position (`firstSeenFrame`).
/// - Anything else snaps back through the normal reconcile. A user drag is never a fight: `handle`
///   returns before `noteFight` while dragging.
extension Coordinator {

    /// A size difference above this (points, per axis) from the last target counts as a resize.
    static let resizeTolerance: CGFloat = 2

    /// On `queue`, after the mouse button went up. Reads each touched window's live frame and
    /// adopts resizes or moves. Returns whether a plan was applied.
    @discardableResult
    func adoptUserResizes<S: Sequence>(_ windows: S) -> Bool where S.Element == HyprPlatform.WindowRef {
        dispatchPrecondition(condition: .onQueue(queue))
        var adopted = false
        for window in windows {
            guard let id = idByRef[window], let frame = try? deps.ax.frame(of: window) else { continue }
            if floatOverride[id] == true || lastStates[id] == .floating {
                firstSeenFrame[id] = frame
                if floatOverride[id] == true { saveAppState(for: window, .floating, frame: frame) }
                continue
            }
            guard !paused, lastStates[id] == .tiled, let target = lastTargets[id] else { continue }
            // The zoomed frame is not a tile: adopting a drag of it would wreck the splits underneath.
            // The reconcile snaps it back.
            if let space = engine.space(of: id), engine.zoomedWindow(space: space) == id { continue }
            if Self.resized(frame, from: target) {
                if adoptResize(window, id: id, frame: frame) { adopted = true }
            } else if Self.moved(frame, from: target) {
                if adoptDrop(window, id: id, tile: target) { adopted = true }
            }
        }
        return adopted
    }

    private static func resized(_ frame: CGRect, from tile: CGRect) -> Bool {
        abs(frame.width - tile.width) > resizeTolerance || abs(frame.height - tile.height) > resizeTolerance
    }

    private static func moved(_ frame: CGRect, from tile: CGRect) -> Bool {
        hypot(frame.midX - tile.midX, frame.midY - tile.midY) > 20
    }

    /// The engine moves the adjacent split ratios to match the window's new size.
    private func adoptResize(_ window: HyprPlatform.WindowRef, id: UInt64, frame: CGRect) -> Bool {
        guard let plan = try? engine.resize(window: id, desired: frame) else { return false }
        activity += 1
        apply(plan)
        EventLog.shared.emit("user_resize", ["window": Int(window.windowID),
                                             "w": Int(frame.width.rounded()), "h": Int(frame.height.rounded())])
        return true
    }

    /// The window the drag began on (its tile is `tile`) splits the tile under the cursor.
    private func adoptDrop(_ window: HyprPlatform.WindowRef, id: UInt64, tile: CGRect) -> Bool {
        guard let target = dropTarget(of: id, tile: tile, at: dragEnd),
              let plan = try? engine.drop(window: id, onto: target, at: dragEnd) else { return false }
        self.dragStart = nil
        activity += 1
        apply(plan)
        EventLog.shared.emit("user_drag_move", ["window": Int(window.windowID), "target": Int(target)])
        return true
    }

    /// The other tile of the same Space under `point`, if the drag began on `id`'s tile.
    private func dropTarget(of id: UInt64, tile: CGRect, at point: CGPoint) -> UInt64? {
        // Other windows can move during a drag too; only the dragged one is dropped, and only once.
        guard let dragStart, tile.contains(dragStart), let space = engine.space(of: id) else { return nil }
        return tiledWindow(at: point, space: space, except: id)
    }

    /// The window of `space` whose tile contains `point`.
    func tiledWindow(at point: CGPoint, space: UInt64, except id: UInt64? = nil) -> UInt64? {
        lastTargets.first { otherId, rect in
            otherId != id && lastStates[otherId] == .tiled && engine.space(of: otherId) == space && rect.contains(point)
        }?.key
    }

    /// Where the dragged window would land if the user let go at `point`; nil if it would snap back.
    /// On `queue`, for every mouse move of a drag: it asks the window server, since a hung app would block.
    func previewDrop(at point: CGPoint) -> CGRect? {
        guard !paused, !throwInFlight else { return nil }
        for (window, id) in idByRef {
            guard lastStates[id] == .tiled, floatOverride[id] != true, let tile = lastTargets[id],
                  let target = dropTarget(of: id, tile: tile, at: point),
                  let space = engine.space(of: id), activeSpaces.contains(space), engine.zoomedWindow(space: space) == nil,
                  let frame = deps.windowServer.bounds(of: window.windowID),
                  !Self.resized(frame, from: tile), Self.moved(frame, from: tile) else { continue }
            return engine.previewDrop(window: id, onto: target, at: point)
        }
        return nil
    }
}
