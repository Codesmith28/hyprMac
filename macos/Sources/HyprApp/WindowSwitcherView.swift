import AppKit
import HyprKit
import HyprPlatform
import SwiftUI

/// The switcher's sizes, in one place.
enum SwitcherLayout {
    static let screenMargin: CGFloat = 64
    static let padding: CGFloat = 22
    static let gap: CGFloat = 14
    /// Header, footer, the gaps around them and the panel padding.
    static let chromeHeight: CGFloat = 170
    static let minContentWidth: CGFloat = 560
    static let cardMargin: CGFloat = 9
    static let cardHeader: CGFloat = 26
    static let cardSpacing: CGFloat = 6
    /// Narrower cards drop the window count.
    static let countThreshold: CGFloat = 190
    /// Narrower cards show "3" instead of "Desktop 3".
    static let nameThreshold: CGFloat = 125
    static let minTile = CGSize(width: 33, height: 26)
    /// The width of a Desktop with two windows showing, when the screen has room.
    static let preferredUnit: CGFloat = 280
    /// A row of minimized and hidden windows under the miniature, with the space above it.
    static let shelfRow: CGFloat = 30
    static let shelfSpacing: CGFloat = 3

    /// The card sizes of one switcher: a card is as wide as its share of showing windows, and all are equally high.
    struct Cards {
        /// The width of a card with share 1.
        let unit: CGFloat
        let height: CGFloat
        /// The height of one row of stowed windows.
        let shelfRow: CGFloat

        func width(windows: Int) -> CGFloat { (unit * SwitcherLayout.share(windows: windows)).rounded(.down) }

        func rowWidth(_ windows: [Int]) -> CGFloat {
            windows.reduce(0) { $0 + width(windows: $1) } + SwitcherLayout.gap * CGFloat(max(0, windows.count - 1))
        }
    }

    /// The windows that decide how wide a card is. Stowed ones only make it taller, but a card with some isn't "empty".
    static func windowsForWidth(_ desktop: SwitcherSnapshot.Desktop) -> Int {
        desktop.windows.isEmpty ? 0 : max(1, desktop.showingCount)
    }

    /// Relative card width. It stops growing at 6 windows, so one full Desktop can't crush the others.
    static func share(windows: Int) -> CGFloat { windows == 0 ? 0.6 : min(2, 0.5 + 0.25 * CGFloat(windows)) }

    /// Cards at `preferredUnit`, so the panel grows and shrinks with the open windows; smaller if `screen` is.
    /// `rows` holds `windowsForWidth` of each Desktop, `shelfRows` the most rows of stowed windows on one.
    static func cards(rows: [[Int]], shelfRows: Int = 0, aspect: CGFloat, screen: CGSize) -> Cards {
        let aspect = max(aspect, 0.5)
        let shares: [CGFloat] = rows.map { $0.reduce(0) { $0 + share(windows: $1) } }
        let count = CGFloat(max(1, rows.reduce(0) { $0 + $1.count }))
        let mean = max(0.6, shares.reduce(0, +) / count)
        let available = screen.width - screenMargin - padding * 2
        let byWidth = zip(rows, shares).map { (available - gap * CGFloat($0.count - 1)) / max(0.6, $1) }.min() ?? available
        let rowHeight = (screen.height - screenMargin - chromeHeight - gap * CGFloat(rows.count - 1)) / CGFloat(max(1, rows.count))
        let chrome = cardHeader + cardSpacing + cardMargin * 2
        // The shelf gets at most half of a card; past that its rows shrink.
        let shelfRow = min(Self.shelfRow, max(0, rowHeight - chrome) / 2 / CGFloat(max(1, shelfRows)))
        let shelf = shelfRow * CGFloat(shelfRows)
        let byHeight = ((rowHeight - chrome - shelf) * aspect + cardMargin * 2) / mean
        let unit = max(1, min(preferredUnit, byWidth, byHeight))
        // The average card keeps the display's proportions; wider and narrower ones stretch their miniature.
        return Cards(unit: unit, height: max(0, unit * mean - cardMargin * 2) / aspect + shelf + chrome, shelfRow: shelfRow)
    }

    /// A window's tile in a viewport of `size`: at its fractional frame, never too small to click, never outside.
    static func tileRect(_ frame: CGRect, in size: CGSize) -> CGRect {
        let width = min(size.width, max(minTile.width, frame.width * size.width))
        let height = min(size.height, max(minTile.height, frame.height * size.height))
        let x = max(0, min(frame.minX * size.width, size.width - width))
        let y = max(0, min(frame.minY * size.height, size.height - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Where `window` is drawn in a viewport of `size`, over a shelf of `shelfRows` rows, each `shelfRow` high.
    static func tileRect(_ window: SwitcherSnapshot.Window, shelfRows: Int, shelfRow: CGFloat, in size: CGSize) -> CGRect {
        let map = CGSize(width: size.width, height: max(0, size.height - CGFloat(shelfRows) * shelfRow))
        guard let row = window.shelfRow else { return tileRect(window.frame, in: map) }
        return CGRect(x: window.frame.minX * size.width, y: map.height + CGFloat(row) * shelfRow + shelfSpacing,
                      width: max(0, window.frame.width * size.width - shelfSpacing), height: max(0, shelfRow - shelfSpacing))
    }
}

private func desktopName(_ desktop: SwitcherSnapshot.Desktop) -> String {
    desktop.number.map { "Desktop \($0)" } ?? "Full screen"
}

/// The full-screen overlay: a scrim, and the panel with one card per Desktop.
struct WindowSwitcherView: View {
    let state: SwitcherState
    let trigger: KeySpec
    let icons: [pid_t: NSImage]
    let screen: CGSize
    let onSelect: (SwitcherSelection) -> Void
    let onCancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
                .contentShape(Rectangle())
                .onTapGesture(perform: onCancel)
                .accessibilityHidden(true)
            panel
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: state.selection)
    }

    private var layout: SwitcherLayout.Cards {
        // The tallest display decides, so mixed displays fit too.
        let aspect = state.snapshot.desktops.map(\.aspect).min() ?? 1.6
        let shelfRows = state.snapshot.desktops.map(\.shelfRows).max() ?? 0
        return SwitcherLayout.cards(rows: rowCounts, shelfRows: shelfRows, aspect: aspect, screen: screen)
    }

    private var rowCounts: [[Int]] { state.rows.map { $0.map(SwitcherLayout.windowsForWidth) } }

    private func contentWidth(_ layout: SwitcherLayout.Cards) -> CGFloat {
        let available = screen.width - SwitcherLayout.screenMargin - SwitcherLayout.padding * 2
        return max(rowCounts.map(layout.rowWidth).max() ?? 0, min(SwitcherLayout.minContentWidth, available))
    }

    private var panel: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let layout = self.layout
        return VStack(spacing: SwitcherLayout.gap) {
            SwitcherHeader()
            cards(layout)
            SwitcherFooter(state: state, trigger: trigger, icons: icons)
        }
        .frame(width: contentWidth(layout))
        .padding(SwitcherLayout.padding)
        .background(.regularMaterial)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1)))
        // Clicks between the cards must not reach the scrim.
        .contentShape(shape)
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Window switcher")
    }

    private func cards(_ layout: SwitcherLayout.Cards) -> some View {
        VStack(spacing: SwitcherLayout.gap) {
            ForEach(Array(state.rows.enumerated()), id: \.offset) { _, row in
                cardRow(row, layout: layout)
            }
        }
    }

    private func cardRow(_ row: ArraySlice<SwitcherSnapshot.Desktop>, layout: SwitcherLayout.Cards) -> some View {
        HStack(spacing: SwitcherLayout.gap) {
            ForEach(row) { desktop in
                SwitcherCard(desktop: desktop, width: layout.width(windows: SwitcherLayout.windowsForWidth(desktop)),
                             height: layout.height, shelfRow: layout.shelfRow,
                             isSelected: state.selectedDesktop?.id == desktop.id,
                             isCurrent: state.snapshot.currentDesktop == desktop.id,
                             selectedWindow: state.selectedWindow?.ref,
                             releaseSymbols: trigger.modifiers.symbols, icons: icons, onSelect: onSelect)
            }
        }
    }
}

private struct SwitcherHeader: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.split.2x2").foregroundStyle(Color.accentColor).accessibilityHidden(true)
            Text("Switch window").font(.system(size: 15, weight: .semibold))
            Spacer()
            hint("A–;", "Desktop")
            hint("1–9", "window")
        }
        .lineLimit(1)
    }

    private func hint(_ keys: String, _ what: String) -> some View {
        HStack(spacing: 4) {
            KeyCap(keys, compact: true)
            Text(what).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SwitcherCard: View {
    let desktop: SwitcherSnapshot.Desktop
    let width: CGFloat
    let height: CGFloat
    let shelfRow: CGFloat
    let isSelected: Bool
    let isCurrent: Bool
    let selectedWindow: HyprPlatform.WindowRef?
    let releaseSymbols: String
    let icons: [pid_t: NSImage]
    let onSelect: (SwitcherSelection) -> Void

    private var letter: String? { desktop.number.flatMap { SwitcherCommand.desktopLabel($0) } }

    /// macOS has no shortcut for a fullscreen Space or a Desktop past 9; focusing a window there shows it.
    private var target: SwitcherSelection {
        if (desktop.number ?? 10) > 9, let window = desktop.firstShowing ?? desktop.windows.first { return .window(window.ref) }
        return .desktop(desktop.id)
    }

    private var shortName: String {
        if width < SwitcherLayout.nameThreshold, let number = desktop.number { return "\(number)" }
        return desktopName(desktop)
    }

    private var count: String { desktop.windows.isEmpty ? "empty" : "\(desktop.windows.count) win" }

    private var border: Color {
        if isSelected { return .accentColor }
        return isCurrent ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.14)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(spacing: SwitcherLayout.cardSpacing) {
            header
            viewport
        }
        .padding(SwitcherLayout.cardMargin)
        .frame(width: width, height: height)
        .background(shape.fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03)))
        .overlay(shape.strokeBorder(border, lineWidth: isSelected ? 2 : 1))
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture { onSelect(target) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(desktopName(desktop)), \(desktop.windows.count) windows")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction { onSelect(target) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            badge
            Text(shortName)
                .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                .foregroundStyle(isSelected || isCurrent ? .primary : .secondary)
            Spacer(minLength: 0)
            if width >= SwitcherLayout.countThreshold {
                Text(count)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.06)))
            }
        }
        .lineLimit(1)
        .frame(height: SwitcherLayout.cardHeader)
    }

    @ViewBuilder private var badge: some View {
        if let text = letter {
            Text(text)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.08)))
        }
    }

    private var viewport: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return GeometryReader { geo in
            if desktop.windows.isEmpty {
                empty.frame(width: geo.size.width, height: geo.size.height)
            } else {
                tiles(in: CGSize(width: geo.size.width - 4, height: geo.size.height - 4))
                    .padding(2)
            }
        }
        .background(shape.fill(Color.primary.opacity(0.05)))
        .clipShape(shape)
    }

    private func tiles(in size: CGSize) -> some View {
        let shelfRows = desktop.shelfRows
        return ZStack(alignment: .topLeading) {
            ForEach(Array(desktop.windows.enumerated()), id: \.element.id) { index, window in
                let rect = SwitcherLayout.tileRect(window, shelfRows: shelfRows, shelfRow: shelfRow, in: size)
                SwitcherTile(window: window, number: index + 1, size: rect.size,
                             isSelected: window.ref == selectedWindow, icon: icons[window.ref.pid],
                             onSelect: onSelect)
                    .offset(x: rect.minX, y: rect.minY)
                    .zIndex(window.ref == selectedWindow ? 1 : 0)
            }
        }
        .frame(width: max(0, size.width), height: max(0, size.height), alignment: .topLeading)
    }

    private var empty: some View {
        VStack(spacing: 4) {
            Image(systemName: "display").font(.system(size: 20))
            Text("Empty").font(.system(size: 13, weight: .medium))
            if isSelected {
                Text("Release \(releaseSymbols) to switch").font(.system(size: 11))
            } else if let text = letter {
                Text("Press \(text) to switch").font(.system(size: 11))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
    }
}

private struct SwitcherTile: View {
    let window: SwitcherSnapshot.Window
    let number: Int
    let size: CGSize
    let isSelected: Bool
    let icon: NSImage?
    let onSelect: (SwitcherSelection) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        // On the narrow shelf tiles the icon goes beside the number, not under it.
        let inset: CGFloat = window.stowed != nil && number <= 9 && size.width >= 40 ? 17 : 0
        let iconSide = max(0, min(36, size.width - inset - 8, size.height - 8))
        return ZStack(alignment: .topLeading) {
            // Opaque under the tint, so overlapping floating windows stay readable.
            shape.fill(Color(nsColor: .windowBackgroundColor))
            shape.fill(isSelected ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.08))
            SwitcherIcon(icon: icon)
                .frame(width: iconSide, height: iconSide)
                .opacity(window.stowed == nil ? 1 : 0.5)
                .frame(width: max(0, size.width - inset), height: size.height)
                .padding(.leading, inset)
            if number <= 9 { badge }
        }
        .frame(width: size.width, height: size.height)
        .overlay(shape.strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.18),
                                    lineWidth: isSelected ? 2 : 1))
        .contentShape(shape)
        .onTapGesture { onSelect(.window(window.ref)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Window \(number): \(window.app), \(window.title)" + (window.stowed.map { ", \($0.rawValue)" } ?? ""))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect(.window(window.ref)) }
    }

    private var badge: some View {
        Text("\(number)")
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .frame(width: 16, height: 16)
            .background(RoundedRectangle(cornerRadius: 3).fill(isSelected ? Color.accentColor : Color.primary.opacity(0.1)))
            .padding(3)
    }
}

private struct SwitcherIcon: View {
    let icon: NSImage?

    var body: some View {
        if let icon {
            Image(nsImage: icon).resizable().scaledToFit()
        } else {
            Image(systemName: "macwindow").resizable().scaledToFit().foregroundStyle(.secondary)
        }
    }
}

/// What letting go will focus.
private struct SwitcherFooter: View {
    let state: SwitcherState
    let trigger: KeySpec
    let icons: [pid_t: NSImage]

    var body: some View {
        HStack(spacing: 12) {
            if let window = state.selectedWindow {
                SwitcherIcon(icon: icons[window.ref.pid]).frame(width: 34, height: 34).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(window.title.isEmpty ? window.app : window.title).font(.system(size: 13, weight: .semibold))
                    Text(detail(window)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else if let desktop = state.selectedDesktop {
                Text(desktopName(desktop) + (desktop.windows.isEmpty ? ", empty" : "")).font(.system(size: 13, weight: .semibold))
            }
            Spacer(minLength: 12)
            Text("Release \(trigger.modifiers.symbols) to switch · Esc to cancel")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .layoutPriority(1)
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(height: 40)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    /// "Safari · Desktop 3 (D) · #2"
    private func detail(_ window: SwitcherSnapshot.Window) -> String {
        guard let desktop = state.selectedDesktop else { return window.app }
        var place = desktopName(desktop)
        if let letter = desktop.number.flatMap({ SwitcherCommand.desktopLabel($0) }) { place += " (\(letter))" }
        var parts = [window.app, place]
        if let at = desktop.windows.firstIndex(where: { $0.ref == window.ref }) { parts.append("#\(at + 1)") }
        if let stowed = window.stowed { parts.append(stowed.rawValue) }
        return parts.joined(separator: " · ")
    }
}
