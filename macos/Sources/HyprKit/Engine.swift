import CHyprCore
import CoreGraphics
import Foundation
import HyprPlatform

/// Swift wrapper around the C++ engine (`hm_engine`). Not thread-safe: use it from the
/// coordinator's serial queue only.
///
/// Boundary rules:
/// - Every `hm_plan` is freed with `hm_plan_free` on all paths (success and error) after
///   its placements have been copied into Swift values; no C pointer escapes this file.
/// - Informational inputs (window frames, minimum sizes) are sanitised before crossing the
///   boundary: the core rejects a whole snapshot when any rect or size is non-finite or
///   larger than 1e9, so a single garbage AX value must not stop tiling for a Space.
public final class Engine {
    public struct WindowEntry: Equatable {
        public var id: UInt64
        public var state: TileState
        public var frame: CGRect
        public var minSize: CGSize
        public init(id: UInt64, state: TileState, frame: CGRect = .zero, minSize: CGSize = .zero) {
            self.id = id; self.state = state; self.frame = frame; self.minSize = minSize
        }
    }

    public enum TileState: Equatable {
        case tiled, floating, minimized, fullscreen, hidden
        var c: hm_window_state {
            switch self {
            case .tiled: return HM_WINDOW_TILED
            case .floating: return HM_WINDOW_FLOATING
            case .minimized: return HM_WINDOW_MINIMIZED
            case .fullscreen: return HM_WINDOW_FULLSCREEN
            case .hidden: return HM_WINDOW_HIDDEN
            }
        }
    }

    public struct Plan: Equatable {
        public var revision: UInt64
        public var space: UInt64
        public var placements: [(id: UInt64, frame: CGRect)]
        public static func == (a: Plan, b: Plan) -> Bool {
            a.revision == b.revision && a.space == b.space && a.placements.count == b.placements.count
                && zip(a.placements, b.placements).allSatisfy { $0.id == $1.id && $0.frame == $1.frame }
        }
    }

    /// `hm_status` codes as Swift errors.
    public enum EngineError: Error, Equatable {
        case invalidArgument
        case unknownSpace
        case unknownWindow
        case config
        case internalError
        /// A code this wrapper doesn't know (newer core).
        case status(UInt32)

        init(_ s: hm_status) {
            switch s {
            case HM_ERR_INVALID_ARGUMENT: self = .invalidArgument
            case HM_ERR_UNKNOWN_SPACE: self = .unknownSpace
            case HM_ERR_UNKNOWN_WINDOW: self = .unknownWindow
            case HM_ERR_CONFIG: self = .config
            case HM_ERR_INTERNAL: self = .internalError
            default: self = .status(s.rawValue)
            }
        }
    }

    /// Largest magnitude the core accepts (`hypr::kMaxCoordinate`).
    static let maxCoordinate = 1e9

    private let handle: OpaquePointer
    /// Last minimum size reported per window, merged per axis exactly like the core does
    /// (a positive value replaces that axis, 0 keeps it). Used to tell callers whether a
    /// report changed anything, so they can skip a pointless relayout.
    private var reportedMinSizes: [UInt64: CGSize] = [:]

    /// An invalid `config` falls back to the built-in defaults instead of crashing; use
    /// `setConfig` (which throws) to validate one. Only allocation failure is fatal.
    public init(config: Config = .defaults) {
        var c = config.c
        if let h = hm_engine_create(&c) {
            handle = h
        } else if let h = hm_engine_create(nil) {
            handle = h
        } else {
            fatalError("hm_engine_create failed (out of memory)")
        }
    }
    deinit { hm_engine_destroy(handle) }

    public func setConfig(_ config: Config) throws {
        var c = config.c
        try check(hm_engine_set_config(handle, &c))
    }

    /// `config.smart_gaps`: one tiled window on a Space → zero inner and outer gap.
    public func setSmartGaps(_ on: Bool) { hm_engine_set_smart_gaps(handle, on ? 1 : 0) }

    /// Per-display gap override; a nil side keeps the global gap, both nil removes the override.
    public func setDisplayGaps(display: UInt32, inner: Double?, outer: Double?) {
        _ = hm_engine_set_display_gaps(handle, display, inner ?? -1, outer ?? -1)
    }

    public func reconcile(display: UInt32, space: UInt64, usable: CGRect, focused: UInt64?,
                          underCursor: UInt64? = nil, windows: [WindowEntry]) throws -> Plan {
        let infos = windows.map { w in
            hm_window_info(id: w.id, state: w.state.c, frame: hm_rect(Self.sanitized(w.frame)),
                           min_w: Self.sanitizedMin(w.minSize.width), min_h: Self.sanitizedMin(w.minSize.height))
        }
        return try plan { out in
            infos.withUnsafeBufferPointer { buf in
                var snap = hm_space_snapshot(display: display, space: space, usable: hm_rect(usable),
                                             focused: focused ?? 0, windows: buf.baseAddress,
                                             window_count: buf.count, under_cursor: underCursor ?? 0)
                return hm_engine_reconcile(handle, &snap, out)
            }
        }
    }

    public func relayout(space: UInt64) throws -> Plan {
        try plan { hm_engine_relayout(handle, space, $0) }
    }

    /// The user resized `window` to `desired`: adopts the new edges by moving the adjacent split
    /// ratios and returns the plan for the window's Space. Throws `.unknownWindow` unless the window
    /// is tiled, `.invalidArgument` for a non-finite rect.
    public func resize(window: UInt64, desired: CGRect) throws -> Plan {
        try plan { hm_engine_resize(handle, window, hm_rect(desired), $0) }
    }

    /// Keyboard resize: moves the nearest boundary in `direction` by `Config.resizeStep` percent.
    /// Throws `.unknownWindow` unless the window is tiled. A blocked step is a successful no-op.
    public func resizeStep(window: UInt64, direction: Direction) throws -> Plan {
        try plan { hm_engine_resize_step(handle, window, direction.c, $0) }
    }

    /// Resets every split ratio of `space` to `split_ratio`.
    public func equalize(space: UInt64) throws -> Plan {
        try plan { hm_engine_equalize(handle, space, $0) }
    }

    /// Toggles the orientation of the split holding `window`.
    public func rotateSplit(window: UInt64) throws -> Plan {
        try plan { hm_engine_rotate_split(handle, window, $0) }
    }

    /// Toggles monocle for `window`.
    public func toggleZoom(window: UInt64) throws -> Plan {
        try plan { hm_engine_toggle_zoom(handle, window, $0) }
    }

    public func zoomedWindow(space: UInt64) -> UInt64? {
        let w = hm_engine_zoomed_window(handle, space); return w == 0 ? nil : w
    }
    /// Clears zoom in `space` (nil = every space). No plan: relayout afterwards.
    public func clearZoom(space: UInt64? = nil) { hm_engine_clear_zoom(handle, space ?? 0) }

    /// Moves a tiled window into another known Space's tree; returns (target plan, source plan).
    public func moveToSpace(window: UInt64, target: UInt64) throws -> (target: Plan, source: Plan) {
        var to = hm_plan(), from = hm_plan()
        defer { hm_plan_free(&to); hm_plan_free(&from) }
        try check(hm_engine_move_to_space(handle, window, target, &to, &from))
        return (Plan(to), Plan(from))
    }

    /// The user dropped `window` on `target`'s tile with the cursor at `point`: `window` leaves its place
    /// and gets the left, right, top or bottom half of that tile, whichever side the cursor is nearest. Throws
    /// `.unknownWindow` unless both are tiled, `.invalidArgument` for the same window or different Spaces.
    public func drop(window: UInt64, onto target: UInt64, at point: CGPoint) throws -> Plan {
        try plan { hm_engine_drop(handle, window, target, Double(point.x), Double(point.y), $0) }
    }

    /// The frame `drop` would give `window`, nil where `drop` would throw. Changes nothing.
    public func previewDrop(window: UInt64, onto target: UInt64, at point: CGPoint) -> CGRect? {
        var r = hm_rect()
        guard hm_engine_preview_drop(handle, window, target, Double(point.x), Double(point.y), &r) == HM_OK else { return nil }
        return CGRect(x: r.x, y: r.y, width: r.w, height: r.h)
    }

    /// Swaps the tree positions of two tiled windows on the same Space and returns the
    /// resulting plan. Throws `.unknownWindow` if either is not tiled, `.invalidArgument` if
    /// they are on different Spaces.
    public func swap(window a: UInt64, with b: UInt64) throws -> Plan {
        try plan { hm_engine_swap(handle, a, b, $0) }
    }

    /// Records a minimum size discovered by read-back (0 on an axis = unknown, keeps the previous
    /// value; throws `.unknownWindow` for windows the engine doesn't hold). Returns `true` only when
    /// the stored minimum changed, i.e. when a relayout can produce different geometry. Callers
    /// should skip the relayout on `false`: re-reporting an unsatisfiable minimum otherwise loops
    /// write → read-back → report → relayout → write.
    public func reportMinSizeChanged(window: UInt64, size: CGSize) throws -> Bool {
        let w = Self.sanitizedMin(size.width), h = Self.sanitizedMin(size.height)
        do {
            try check(hm_engine_report_min_size(handle, window, w, h))
        } catch {
            reportedMinSizes[window] = nil
            throw error
        }
        let old = reportedMinSizes[window] ?? .zero
        let merged = CGSize(width: w > 0 ? w : old.width, height: h > 0 ? h : old.height)
        reportedMinSizes[window] = merged
        return merged != old
    }

    public func forget(window: UInt64) {
        hm_engine_forget_window(handle, window)
        reportedMinSizes[window] = nil
    }
    /// Forgets every discovered minimum size (Retile All). No plan: relayout afterwards.
    public func resetMinSizes() {
        hm_engine_reset_min_sizes(handle)
        reportedMinSizes.removeAll()
    }
    public func space(of window: UInt64) -> UInt64? {
        let s = hm_engine_space_of(handle, window); return s == 0 ? nil : s
    }
    public func tiledCount(space: UInt64) -> Int { Int(hm_engine_tiled_count(handle, space)) }

    public static var version: String { String(cString: hm_version()) }

    private func check(_ s: hm_status) throws {
        if s != HM_OK { throw EngineError(s) }
    }

    /// Runs one C call that fills an `hm_plan`. The plan is freed on every path once its
    /// placements are copied into Swift values.
    private func plan(_ call: (UnsafeMutablePointer<hm_plan>) -> hm_status) throws -> Plan {
        var plan = hm_plan()
        defer { hm_plan_free(&plan) }
        try check(call(&plan))
        return Plan(plan)
    }

    // MARK: sanitising

    private static func isUsable(_ v: CGFloat) -> Bool { v.isFinite && abs(Double(v)) <= maxCoordinate }

    /// Frames are informational for the core; anything it would reject becomes `.zero`.
    static func sanitized(_ r: CGRect) -> CGRect {
        [r.origin.x, r.origin.y, r.size.width, r.size.height].allSatisfy(isUsable) ? r : .zero
    }

    /// Minimum sizes: non-finite, negative or absurd values mean "unknown" (0).
    static func sanitizedMin(_ v: CGFloat) -> Double { isUsable(v) && v > 0 ? Double(v) : 0 }
}

extension Direction {
    var c: hm_direction {
        switch self {
        case .left: return HM_DIR_LEFT
        case .down: return HM_DIR_DOWN
        case .up: return HM_DIR_UP
        case .right: return HM_DIR_RIGHT
        }
    }
}

extension hm_rect {
    /// Raw origin and size (not `minX`/`width`, which standardise only one half of a
    /// rect with a negative size).
    init(_ r: CGRect) {
        self.init(x: Double(r.origin.x), y: Double(r.origin.y), w: Double(r.size.width), h: Double(r.size.height))
    }
    var cg: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

extension Engine.Plan {
    /// Copies the placements out of a C plan (the caller still frees it).
    init(_ p: hm_plan) {
        revision = p.revision
        space = p.space
        placements = UnsafeBufferPointer(start: p.placements, count: p.count).map { ($0.id, $0.frame.cg) }
    }
}
