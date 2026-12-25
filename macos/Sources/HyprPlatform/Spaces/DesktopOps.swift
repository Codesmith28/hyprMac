import CoreGraphics
import Foundation

/// Has the Dock hold a window while the Desktop switches, as it does for a window dragged by its
/// titlebar. Needs no grab point and never touches the mouse.
public protocol WindowCarrier: AnyObject {
    /// False when the system function is missing; the throw then uses the titlebar drag.
    var isAvailable: Bool { get }
    func begin(_ window: CGWindowID)
    /// Always called after `begin`, even when the switch failed. 0 releases whatever is held.
    func end(_ window: CGWindowID)
}

/// Changes the order of native Spaces.
public protocol DesktopReordering: AnyObject {
    var isAvailable: Bool { get }
    /// Asks macOS to put `space` at `position` (0-based, in `SpaceProvider.spaces(display:)` order).
    /// Returns whether the request was sent; the caller must read the order back.
    func move(space: SpaceID, display: DisplayID, to position: Int) -> Bool
}

public enum DesktopMoveResult: Equatable, Sendable {
    case moved(from: Int)
    case alreadyThere
    /// `available` is nil when native Spaces are unavailable.
    case noSuchDesktop(available: Int?)
    /// Desktop N belongs to another display; Spaces can't change displays this way.
    case onAnotherDisplay
    /// A fullscreen Space is showing, or this macOS can't reorder Spaces.
    case unsupported
    /// The request was sent but the order didn't change.
    case notConfirmed
}

/// Moves the whole Desktop shown on a display to position N; the others shift to make room.
/// `move` blocks while it confirms the new order, so call it off the coordinator queue.
public final class DesktopMover {
    private let spaces: SpaceProvider
    private let displays: DisplayProvider
    private let reorderer: DesktopReordering?
    private let clock: TimeSource

    public init(spaces: SpaceProvider, displays: DisplayProvider, reorderer: DesktopReordering?,
                clock: TimeSource = SystemTimeSource()) {
        self.spaces = spaces; self.displays = displays; self.reorderer = reorderer; self.clock = clock
    }

    public func move(desktopOn display: DisplayID, to n: Int) -> DesktopMoveResult {
        let list = spaces.spaces(display: display)
        let active = spaces.activeSpace(display: display)
        guard let from = list.firstIndex(where: { $0.id == active }), let current = list[from].index else {
            return .unsupported
        }
        guard let to = list.firstIndex(where: { $0.index == n }) else {
            let all = displays.displays().map(\.id)
            if spaces.desktop(n, displays: all) != nil { return .onAnotherDisplay }
            return .noSuchDesktop(available: spaces.desktopCount(displays: all))
        }
        if to == from { return .alreadyThere }
        guard let reorderer, reorderer.isAvailable else { return .unsupported }

        var expected = list.map(\.id)
        expected.remove(at: from)
        expected.insert(active, at: to)
        guard reorderer.move(space: active, display: display, to: to) else { return .unsupported }

        // Two reads in a row. A Desktop added or closed meanwhile doesn't count as failure.
        var matched = false
        let deadline = clock.now() + 1
        while clock.now() < deadline {
            clock.sleep(0.05)
            let actual = spaces.spaces(display: display).map(\.id)
            let agrees = actual.contains(active) && actual.filter(expected.contains) == expected.filter(actual.contains)
            if agrees && matched { return .moved(from: current) }
            matched = agrees
        }
        return .notConfirmed
    }
}
