import CoreGraphics
import Foundation

/// Finding a safe spot to hold a window by its titlebar: candidate points, then a check that the
/// Accessibility hit and the window server both agree the spot belongs to the window.
extension SpaceMover {
    /// Roles that are controls, never a grab point.
    public static let rejectedRoles: Set<String> = [
        "AXButton", "AXRadioButton", "AXTab", "AXTextField", "AXSearchField",
        "AXPopUpButton", "AXMenuButton", "AXComboBox", "AXSlider", "AXCheckBox",
        "AXColorWell", "AXIncrementor", "AXScrollBar", "AXProgressIndicator"
    ]
    /// Non-window roles accepted when they belong to the window (titlebar / tab-strip / unified toolbar area).
    public static let acceptedAreaRoles: Set<String> = [
        "AXGroup", "AXUnknown", "AXToolbar", "AXTabGroup", "AXStaticText",
        "AXHeading", "AXImage", "AXGenericElement", "AXSplitGroup"
    ]

    /// Candidate grab points: `titlebarOffset` below the top edge at 25 %, 50 %, 75 % of the
    /// width and at `trafficLightsOffset` from the left edge (clamped inside the window).
    public static func grabCandidates(for frame: CGRect, titlebarOffset: CGFloat = 8,
                                      trafficLightsOffset: CGFloat = 80) -> [CGPoint] {
        let y = frame.minY + titlebarOffset
        let xs = [0.25, 0.5, 0.75].map { frame.minX + frame.width * $0 } +
            [min(frame.minX + trafficLightsOffset, frame.maxX - 1)]
        return xs.map { CGPoint(x: $0, y: y) }
    }

    /// A hit is a safe grab point if it is the window itself, or an accepted area role
    /// of that same window. Controls (tabs, buttons, fields, etc.) are rejected.
    public static func isAcceptableGrab(_ hit: AXHit?, for window: WindowRef) -> Bool {
        guard let hit, !rejectedRoles.contains(hit.role) else { return false }
        let belongsToWindow = (hit.window == window) || (hit.isWindowItself && hit.pid == window.pid)
        guard belongsToWindow else { return false }
        if hit.isWindowItself || hit.role == "AXWindow" { return true }
        return acceptedAreaRoles.contains(hit.role)
    }

    /// The topmost on-screen layer-0 window containing `point` (window-server truth).
    public static func topmostWindow(at point: CGPoint, in onscreen: [OnscreenWindow]) -> CGWindowID? {
        onscreen.first { $0.layer == 0 && $0.isOnscreen && $0.bounds.contains(point) }?.id
    }

    /// Checks whether the window server agrees the target window (or its child/accessory surface) is topmost at `point`.
    public static func isWindowServerAgreement(
        at point: CGPoint,
        target: WindowRef,
        frame: CGRect,
        hit: AXHit?,
        in onscreen: [OnscreenWindow]
    ) -> Bool {
        guard let top = onscreen.first(where: { $0.layer == 0 && $0.isOnscreen && $0.bounds.contains(point) }) else {
            return true
        }
        if top.id == target.windowID { return true }
        if let hitWin = hit?.window, top.id == hitWin.windowID { return true }
        if top.pid == target.pid { return true }
        return false
    }

    /// All candidates in primary search order: the normal band, then (if enabled) the thin band.
    public func candidates(for frame: CGRect) -> [CGPoint] {
        var pts = Self.grabCandidates(for: frame, titlebarOffset: configuration.titlebarOffset,
                                      trafficLightsOffset: configuration.trafficLightsOffset)
        if configuration.thinBandFallback {
            pts += Self.grabCandidates(for: frame, titlebarOffset: configuration.thinBandOffset,
                                       trafficLightsOffset: configuration.trafficLightsOffset)
        }
        return pts
    }

    /// Dynamically finds grab points in the safe non-control spaces between and around the traffic light buttons.
    /// This corner is universally titlebar in macOS and immune to full tab bars or centered search bars.
    public func trafficLightCandidates(for window: WindowRef, frame: CGRect, close: CGRect?, mini: CGRect?, zoom: CGRect?) -> [CGPoint] {
        guard configuration.trafficLightsFallback else { return [] }
        var pts: [CGPoint] = []
        if let c = close, let m = mini {
            // Gap between Close (red) and Minimize (yellow)
            pts.append(CGPoint(x: (c.maxX + m.minX) / 2, y: (c.midY + m.midY) / 2))
        }
        if let m = mini, let z = zoom {
            // Gap between Minimize (yellow) and Zoom/Fullscreen (green)
            pts.append(CGPoint(x: (m.maxX + z.minX) / 2, y: (m.midY + z.midY) / 2))
        }
        if let z = zoom {
            // Just right of Zoom button
            pts.append(CGPoint(x: z.maxX + 6, y: z.midY))
        }
        if let c = close, configuration.thinBandFallback {
            // Thin margin above close button
            pts.append(CGPoint(x: c.midX, y: max(frame.minY + 2, c.minY - 3)))
        }
        return pts
    }

    /// Finer grid of candidate grab points across the titlebar band (avoiding traffic lights and right margin).
    public func fineGridCandidates(for frame: CGRect) -> [CGPoint] {
        let minX = frame.minX + max(configuration.trafficLightsOffset, 70)
        let maxX = frame.maxX - 16
        guard maxX > minX else { return [] }
        var xs: [CGFloat] = []
        func add(_ candidates: [CGFloat]) {
            for x in candidates where x >= minX && x <= maxX && !xs.contains(where: { abs($0 - x) < 0.5 }) {
                xs.append(x)
            }
        }
        add([frame.minX + configuration.trafficLightsOffset + 10, frame.minX + configuration.trafficLightsOffset + 25])
        let fractions: [CGFloat] = [0.15, 0.20, 0.30, 0.35, 0.40, 0.45, 0.55, 0.60, 0.65, 0.70, 0.80, 0.85, 0.90]
        add(fractions.map { frame.minX + frame.width * $0 })
        add([maxX - 80, maxX - 40])
        if xs.isEmpty { xs.append((minX + maxX) / 2) }
        let primary = candidates(for: frame)
        var pts: [CGPoint] = []
        for yOffset in configuration.fineGridYOffsets {
            let y = frame.minY + yOffset
            guard y < frame.maxY - 1 else { continue }
            for x in xs {
                let p = CGPoint(x: x, y: y)
                if !primary.contains(where: { abs($0.x - p.x) < 0.5 && abs($0.y - p.y) < 0.5 }) {
                    pts.append(p)
                }
            }
        }
        return pts
    }

    /// First candidate whose AX hit is an acceptable grab for `window` AND where the window
    /// server agrees `window` is the topmost layer-0 window (guards against overlaps and AX
    /// resolving to the wrong window).
    public func findGrabPoint(for window: WindowRef, frame: CGRect) -> CGPoint? {
        let onscreen = windowServer?.onscreenWindows()
        func firstUsable(_ points: [CGPoint], onReject: (CGPoint, GrabRejection) -> Void = { _, _ in }) -> CGPoint? {
            points.first { p in
                guard let why = rejection(of: p, for: window, frame: frame, onscreen: onscreen) else { return true }
                onReject(p, why)
                return false
            }
        }

        // 1. Dynamic traffic light gaps (highest priority when real AX buttons exist)
        let (close, mini, zoom) = ax.trafficLightButtons(of: window)
        if close != nil || mini != nil || zoom != nil,
           let p = firstUsable(trafficLightCandidates(for: window, frame: frame, close: close, mini: mini, zoom: zoom)) {
            Log.mover.debug("grab point found in traffic light area at \(p.debugDescription)")
            return p
        }

        // 2. Primary candidates
        if let p = firstUsable(candidates(for: frame), onReject: { p, why in
            switch why {
            case .notAGrab(let role): Log.mover.debug("grab candidate \(p.debugDescription) rejected: \(role)")
            case .covered: Log.mover.debug("grab candidate \(p.debugDescription) rejected: another window is on top")
            }
        }) { return p }

        // 3. Fine grid candidates
        if configuration.fineGridFallback,
           let p = firstUsable(fineGridCandidates(for: frame), onReject: { p, why in
               switch why {
               case .notAGrab(let role): Log.mover.debug("fine grid candidate \(p.debugDescription) rejected: \(role)")
               case .covered: Log.mover.debug("fine grid candidate \(p.debugDescription) rejected: another window is on top")
               }
           }) {
            Log.mover.debug("grab point found via fine grid at \(p.debugDescription)")
            return p
        }
        return nil
    }

    enum GrabRejection {
        /// AX hit a control or another window; `role` is the hit's role ("nil" when nothing was hit).
        case notAGrab(role: String)
        /// Another window is on top according to the window server.
        case covered
    }

    private func rejection(of p: CGPoint, for window: WindowRef, frame: CGRect,
                           onscreen: [OnscreenWindow]?) -> GrabRejection? {
        let hit = try? ax.element(at: p)
        guard Self.isAcceptableGrab(hit, for: window) else { return .notAGrab(role: hit?.role ?? "nil") }
        if let list = onscreen, !Self.isWindowServerAgreement(at: p, target: window, frame: frame, hit: hit, in: list) {
            return .covered
        }
        return nil
    }
}
