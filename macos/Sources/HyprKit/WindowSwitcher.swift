import CoreGraphics
import Foundation
import HyprPlatform

/// What the window switcher (⌥Tab) shows. Taken once when it opens, so nothing moves while the user picks.
public struct SwitcherSnapshot: Equatable, Sendable {
    /// Why a window isn't showing on its Desktop. The raw value is shown to the user.
    public enum Stowed: String, Sendable { case minimized, hidden }

    public struct Window: Equatable, Identifiable, Sendable {
        public var id: HyprPlatform.WindowRef { ref }
        public let ref: HyprPlatform.WindowRef
        public let app: String
        public let title: String
        /// Where it sits on its display, as fractions (0…1) of the usable area, top-left origin.
        /// Stowed windows sit in rows on a shelf below it: row N is at y = 1 + N × `shelfRowHeight`.
        public let frame: CGRect
        /// Nil for a normal window; picking a stowed one brings it back.
        public let stowed: Stowed?
        /// Which row of the shelf it is in; nil for a window that is showing.
        public var shelfRow: Int? { stowed == nil ? nil : Int(((frame.minY - 1) / SwitcherSnapshot.shelfRowHeight).rounded()) }
        public init(ref: HyprPlatform.WindowRef, app: String, title: String, frame: CGRect, stowed: Stowed? = nil) {
            self.ref = ref; self.app = app; self.title = title; self.frame = frame; self.stowed = stowed
        }
    }

    public struct Desktop: Equatable, Identifiable, Sendable {
        public let id: SpaceID
        /// The Desktop number; nil for a fullscreen Space.
        public let number: Int?
        /// Width / height of the display it is on.
        public let aspect: CGFloat
        /// Tiled windows, then floating, then stowed ones, each left to right, then top to bottom:
        /// window N is `windows[N - 1]`.
        public let windows: [Window]
        /// What going to this Desktop selects; nil when nothing shows there.
        public var firstShowing: Window? { windows.first { $0.stowed == nil } }
        public var showingCount: Int { windows.filter { $0.stowed == nil }.count }
        /// Rows of stowed windows.
        public var shelfRows: Int { windows.compactMap(\.shelfRow).max().map { $0 + 1 } ?? 0 }
        public init(id: SpaceID, number: Int?, aspect: CGFloat, windows: [Window]) {
            self.id = id; self.number = number; self.aspect = aspect; self.windows = windows
        }
    }

    /// The height of a shelf row in `Window.frame`.
    static let shelfRowHeight: CGFloat = 0.2

    /// Where the stowed windows of a Desktop go, in order. Cards are wider with more windows showing, so more fit in a row.
    static func shelfFrames(_ count: Int, showing: Int) -> [CGRect] {
        let columns = 3 + min(6, max(1, showing))
        return (0..<count).map { i in
            CGRect(x: CGFloat(i % columns) / CGFloat(columns), y: 1 + CGFloat(i / columns) * shelfRowHeight,
                   width: 1 / CGFloat(columns), height: shelfRowHeight)
        }
    }

    /// The display the switcher opens on.
    public let display: DisplayID
    /// Every Desktop and fullscreen Space, in Mission Control order.
    public let desktops: [Desktop]
    /// Every window in `desktops`, most recently focused first, stowed ones last.
    public let recent: [HyprPlatform.WindowRef]
    /// The Desktop showing on `display`.
    public let currentDesktop: SpaceID?
    /// The focused window, when it is in `desktops`; it is then first in `recent`.
    public let focused: HyprPlatform.WindowRef?
    public init(display: DisplayID, desktops: [Desktop], recent: [HyprPlatform.WindowRef], currentDesktop: SpaceID?,
                focused: HyprPlatform.WindowRef?) {
        self.display = display; self.desktops = desktops; self.recent = recent
        self.currentDesktop = currentDesktop; self.focused = focused
    }
}

/// What gets focused when the user lets go.
public enum SwitcherSelection: Equatable, Sendable {
    case window(HyprPlatform.WindowRef)
    /// An empty Desktop, or a Desktop clicked as a whole.
    case desktop(SpaceID)
}

/// What a key does while the switcher is open.
public enum SwitcherCommand: Equatable, Sendable {
    /// +1 = the next most recently focused window, -1 = back.
    case cycle(Int)
    case move(Direction)
    /// The first window of Desktop N.
    case desktop(Int)
    /// Window N of the selected Desktop.
    case window(Int)
    case first, last, commit, cancel

    /// Keys for Desktops 1–10: the home row.
    public static let desktopKeys: [(label: String, code: CGKeyCode)] = [
        ("A", 0), ("S", 1), ("D", 2), ("F", 3), ("G", 5), ("H", 4), ("J", 38), ("K", 40), ("L", 37), (";", 41),
    ]

    /// The home-row key of Desktop `number`, if it has one.
    public static func desktopLabel(_ number: Int) -> String? {
        desktopKeys.indices.contains(number - 1) ? desktopKeys[number - 1].label : nil
    }

    /// `trigger` is the shortcut that opened the switcher; its key keeps cycling. Nil: the key does nothing.
    public init?(keyCode: CGKeyCode, modifiers: KeyModifiers, trigger: KeySpec) {
        if UInt32(keyCode) == trigger.keyCode {
            self = .cycle(modifiers.contains(.shift) ? -1 : 1)
        } else if let i = Self.desktopKeys.firstIndex(where: { $0.code == keyCode }) {
            self = .desktop(i + 1)
        } else if let n = DigitKeys.digit(forKeyCode: keyCode) {
            self = .window(n)
        } else {
            switch keyCode {
            case 123: self = .move(.left)
            case 124: self = .move(.right)
            case 125: self = .move(.down)
            case 126: self = .move(.up)
            case 115: self = .first // Home
            case 119: self = .last // End
            case 36, 49, 76: self = .commit // Return, Space, Enter
            case 53: self = .cancel // Escape
            default: return nil
            }
        }
    }
}

/// The open switcher: a frozen snapshot and the selection in it. Pure, so tests cover all of its keys.
public struct SwitcherState: Equatable, Sendable {
    /// With more Desktops than this, the cards go in two rows.
    public static let maxSingleRow = 6

    public let snapshot: SwitcherSnapshot
    /// Nil only when there is nothing to pick.
    public private(set) var selection: SwitcherSelection?
    /// Place in `snapshot.recent` that cycling continues from; nil = before the first window.
    private var recentIndex: Int?

    /// Starts on the focused window; the shortcut that opened the switcher then cycles once.
    public init(_ snapshot: SwitcherSnapshot) {
        self.snapshot = snapshot
        if let focused = snapshot.focused {
            select(.window(focused))
        } else {
            selection = (snapshot.currentDesktop ?? snapshot.desktops.first?.id).map { .desktop($0) }
        }
    }

    /// The Desktops as drawn: one row, or two with the longer one first.
    public var rows: [ArraySlice<SwitcherSnapshot.Desktop>] {
        let all = snapshot.desktops
        guard all.count > Self.maxSingleRow else { return [all[...]] }
        return [all[..<firstRowCount], all[firstRowCount...]]
    }

    public var selectedDesktop: SwitcherSnapshot.Desktop? { desktopIndex.map { snapshot.desktops[$0] } }

    public var selectedWindow: SwitcherSnapshot.Window? {
        guard case .window(let ref) = selection else { return nil }
        return selectedDesktop?.windows.first { $0.ref == ref }
    }

    /// `commit` and `cancel` are the caller's; they change nothing here.
    public mutating func apply(_ command: SwitcherCommand) {
        switch command {
        case .cycle(let step): cycle(step)
        case .move(let direction): move(direction)
        case .desktop(let n):
            if let desktop = snapshot.desktops.first(where: { $0.number == n }) { enter(desktop) }
        case .window(let n):
            if let windows = selectedDesktop?.windows, windows.indices.contains(n - 1) { select(.window(windows[n - 1].ref)) }
        case .first: if let ref = snapshot.recent.first { select(.window(ref)) }
        case .last: if let ref = snapshot.recent.last { select(.window(ref)) }
        case .commit, .cancel: break
        }
    }

    // MARK: -

    private var firstRowCount: Int { (snapshot.desktops.count + 1) / 2 }

    private var desktopIndex: Int? {
        switch selection {
        case .window(let ref): snapshot.desktops.firstIndex { $0.windows.contains { $0.ref == ref } }
        case .desktop(let id): snapshot.desktops.firstIndex { $0.id == id }
        case nil: nil
        }
    }

    private mutating func select(_ new: SwitcherSelection) {
        selection = new
        if case .window(let ref) = new { recentIndex = snapshot.recent.firstIndex(of: ref) }
    }

    private mutating func enter(_ desktop: SwitcherSnapshot.Desktop) {
        select(desktop.firstShowing.map { .window($0.ref) } ?? .desktop(desktop.id))
    }

    /// Through the windows, most recent first; through the Desktops when no window is open.
    private mutating func cycle(_ step: Int) {
        let recent = snapshot.recent
        if recent.isEmpty {
            stepDesktop(step)
        } else {
            let from = recentIndex ?? (step > 0 ? -1 : 0)
            select(.window(recent[(from + step + recent.count) % recent.count]))
        }
    }

    private mutating func stepDesktop(_ step: Int) {
        guard let at = desktopIndex else { return }
        let count = snapshot.desktops.count
        enter(snapshot.desktops[(at + step + count) % count])
    }

    /// The nearest window that way, else the next row (up/down) or the next Desktop (left/right).
    private mutating func move(_ direction: Direction) {
        guard let at = desktopIndex else { return }
        let desktops = snapshot.desktops
        let from = selectedWindow
        if let from, let next = Self.neighbour(of: from, in: desktops[at].windows, direction) {
            return select(.window(next.ref))
        }
        let forward = direction == .right || direction == .down
        guard direction == .up || direction == .down else {
            let next = desktops[(at + (forward ? 1 : -1) + desktops.count) % desktops.count]
            guard let from, let entry = Self.entry(to: next, from: from, direction) else { return enter(next) }
            return select(.window(entry.ref))
        }
        if desktops.count > Self.maxSingleRow, forward == (at < firstRowCount) {
            return enter(desktops[forward ? min(at + firstRowCount, desktops.count - 1) : at - firstRowCount])
        }
        guard from != nil else { return stepDesktop(forward ? 1 : -1) }
        // Nothing further that way: wrap around inside the Desktop.
        let byHeight = desktops[at].windows.sorted { $0.frame.midY < $1.frame.midY }
        if let wrapped = forward ? byHeight.first : byHeight.last { select(.window(wrapped.ref)) }
    }

    /// The closest window in `direction`; up and down prefer one that shares a column, and reach the shelf.
    private static func neighbour(of window: SwitcherSnapshot.Window, in windows: [SwitcherSnapshot.Window],
                                  _ direction: Direction) -> SwitcherSnapshot.Window? {
        let a = window.frame
        let isSideways = direction == .left || direction == .right
        func score(_ b: CGRect) -> CGFloat? {
            let dx = b.midX - a.midX, dy = b.midY - a.midY
            let along: CGFloat = switch direction {
            case .left: -dx
            case .right: dx
            case .up: -dy
            case .down: dy
            }
            guard along > 0.05 else { return nil }
            if isSideways { return along + abs(dy) * 0.8 }
            let sharesColumn = min(a.maxX, b.maxX) - max(a.minX, b.minX) > 0.01
            return along * 2 + abs(dx) + (sharesColumn ? 0 : 1)
        }
        return windows.filter { $0.ref != window.ref && (!isSideways || ($0.stowed == nil) == (window.stowed == nil)) }
            .compactMap { w in score(w.frame).map { (w, $0) } }
            .min { $0.1 < $1.1 }?.0
    }

    /// Going left or right into `desktop`: the window at the edge crossed, level with the one left behind.
    private static func entry(to desktop: SwitcherSnapshot.Desktop, from window: SwitcherSnapshot.Window,
                              _ direction: Direction) -> SwitcherSnapshot.Window? {
        func score(_ r: CGRect) -> CGFloat {
            (direction == .right ? r.minX : 1 - r.maxX) * 2 + abs(r.midY - window.frame.midY)
        }
        return desktop.windows.filter { ($0.stowed == nil) == (window.stowed == nil) }
            .min { score($0.frame) < score($1.frame) }
    }
}
