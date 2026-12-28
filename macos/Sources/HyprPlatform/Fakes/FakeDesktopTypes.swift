import CoreGraphics
import Foundation

/// A titlebar area of a fake window that hit-tests as `role`: `from`/`to` are fractions of the
/// width, `top`/`bottom` points below the window's top edge (the titlebar is 28 pt).
/// `resolvesWindow: false` models an element whose owning window AX can't resolve.
public struct FakeTitlebarRegion: Equatable, Sendable {
    public var from: CGFloat
    public var to: CGFloat
    public var top: CGFloat
    public var bottom: CGFloat
    public var role: String
    public var resolvesWindow: Bool
    public init(from: CGFloat, to: CGFloat, top: CGFloat = 0, bottom: CGFloat = 28, role: String,
                resolvesWindow: Bool = true) {
        self.from = from
        self.to = to
        self.top = top
        self.bottom = bottom
        self.role = role
        self.resolvesWindow = resolvesWindow
    }
}

/// Per-window quirk injection.
public struct FakeWindowQuirks: Equatable, Sendable {
    /// Setting a smaller size clamps to this.
    public var minSize: CGSize?
    /// Report `minSize` through `facts` (most apps don't).
    public var exposesMinSize = false
    /// Moves/resizes are clamped to the display's visible frame (needs size→position→size).
    public var clampToDisplay = false
    /// The first K AX calls on this window fail with `cannotComplete`.
    public var notReadyCalls = 0
    /// The window closes on the first write (`invalidUIElement`).
    public var closesOnWrite = false
    /// The app reverts to its previous size right after a resize.
    public var snapsBack = false
    /// Drag events after a titlebar mouse-down that move nothing. 0: the window server drags the
    /// window from the first event (AppKit). Herdr-like apps start the window drag late, and
    /// the motion already queued by then is lost.
    public var dragLag = 0
    /// Titlebar hit-test regions (e.g. a tab `AXRadioButton`); elsewhere the titlebar is the window.
    public var titlebarRegions: [FakeTitlebarRegion] = []
    /// Real macOS: a minimized standard window reports subrole "AXDialog" (observed on macOS 26/27).
    public var minimizedReportsDialog = true
    /// Only the window server lists it: a closed window's leftover, or an app's helper (`unknownWindow`).
    public var unknownToAX = false
    /// The app put it away on close: off screen and not listed, but it still answers and keeps its Space.
    public var orderedOut = false
    public init() {}
}

/// Every AX call the fake backend received, in order.
public enum FakeAXCall: Equatable, Sendable {
    case setMessagingTimeout(pid_t, Float)
    case windows(pid_t)
    case facts(WindowRef)
    case frame(WindowRef)
    case setPosition(WindowRef, CGPoint)
    case setSize(WindowRef, CGSize)
    case bool(AXBoolAttribute, WindowRef)
    case setBool(AXBoolAttribute, Bool, WindowRef)
    case raise(WindowRef)
    case enhancedUI(pid_t)
    case setEnhancedUI(pid_t, Bool)
    case focusedApplication
    case focusedWindow(pid_t)
    case elementAt(CGPoint)

    public var isWrite: Bool {
        switch self {
        case .setPosition, .setSize, .setBool, .setEnhancedUI, .raise: return true
        default: return false
        }
    }
}

extension FakeAXCall {
    var target: WindowRef? {
        switch self {
        case .facts(let r), .frame(let r), .setPosition(let r, _), .setSize(let r, _), .bool(_, let r), .setBool(_, _, let r), .raise(let r):
            return r
        default: return nil
        }
    }

    var pid: pid_t? {
        switch self {
        case .setMessagingTimeout(let p, _), .windows(let p), .enhancedUI(let p), .setEnhancedUI(let p, _), .focusedWindow(let p):
            return p
        default: return target?.pid
        }
    }
}
