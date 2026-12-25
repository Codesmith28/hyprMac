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
    static let countThreshold: CGFloat = 220
    static let minTile = CGSize(width: 33, height: 26)

    private static func perRow(_ desktops: Int) -> Int {
        desktops > SwitcherState.maxSingleRow ? (desktops + 1) / 2 : max(1, desktops)
    }

    /// Two rows of equal length are shifted apart by half a card in total, brick style.
    static func isStaggered(_ desktops: Int) -> Bool {
        desktops > SwitcherState.maxSingleRow && desktops % 2 == 0
    }

    static func rowsWidth(desktops: Int, cardWidth: CGFloat) -> CGFloat {
        let n = CGFloat(perRow(desktops))
        let stagger = isStaggered(desktops) ? (cardWidth + gap) / 2 : 0
        return n * cardWidth + (n - 1) * gap + stagger
    }

    static func cardHeight(width: CGFloat, aspect: CGFloat) -> CGFloat {
        (width - cardMargin * 2) / max(aspect, 0.5) + cardHeader + cardSpacing + cardMargin * 2
    }

    /// The widest card (up to the preferred maximum) with which everything still fits on `screen`.
    static func cardWidth(desktops: Int, aspect: CGFloat, screen: CGSize) -> CGFloat {
        let n = perRow(desktops)
        let preferred: CGFloat = n == 1 ? 330 : n == 2 ? 310 : 285
        let slots = CGFloat(n) + (isStaggered(desktops) ? 0.5 : 0)
        let byWidth = (screen.width - screenMargin - padding * 2 - gap * (slots - 1)) / slots
        let rows: CGFloat = desktops > SwitcherState.maxSingleRow ? 2 : 1
        let rowHeight = (screen.height - screenMargin - chromeHeight - gap * (rows - 1)) / rows
        let viewportHeight = rowHeight - cardHeader - cardSpacing - cardMargin * 2
        let byHeight = viewportHeight * max(aspect, 0.5) + cardMargin * 2
        return max(1, min(preferred, byWidth, byHeight).rounded(.down))
    }

    /// A window's tile in a viewport of `size`: at its fractional frame, never too small to click, never outside.
    static func tileRect(_ frame: CGRect, in size: CGSize) -> CGRect {
        let width = min(size.width, max(minTile.width, frame.width * size.width))
        let height = min(size.height, max(minTile.height, frame.height * size.height))
        let x = max(0, min(frame.minX * size.width, size.width - width))
        let y = max(0, min(frame.minY * size.height, size.height - height))
        return CGRect(x: x, y: y, width: width, height: height)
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

    private var contentWidth: CGFloat {
        let available = screen.width - SwitcherLayout.screenMargin - SwitcherLayout.padding * 2
        return max(SwitcherLayout.rowsWidth(desktops: state.snapshot.desktops.count, cardWidth: cardWidth),
                   min(SwitcherLayout.minContentWidth, available))
    }

    private var cardWidth: CGFloat {
        // The tallest display decides, so mixed displays fit too.
        let aspect = state.snapshot.desktops.map(\.aspect).min() ?? 1.6
        return SwitcherLayout.cardWidth(desktops: state.snapshot.desktops.count, aspect: aspect, screen: screen)
    }

    private var panel: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return VStack(spacing: SwitcherLayout.gap) {
            SwitcherHeader()
            cards
            SwitcherFooter(state: state, trigger: trigger, icons: icons)
        }
        .frame(width: contentWidth)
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

    private var cards: some View {
        let rows = state.rows
        let width = cardWidth
        let shift = SwitcherLayout.isStaggered(state.snapshot.desktops.count) ? (width + SwitcherLayout.gap) / 4 : 0
        return VStack(spacing: SwitcherLayout.gap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                cardRow(row, width: width)
                    .offset(x: index == 0 ? -shift : shift)
            }
        }
    }

    private func cardRow(_ row: ArraySlice<SwitcherSnapshot.Desktop>, width: CGFloat) -> some View {
        HStack(spacing: SwitcherLayout.gap) {
            ForEach(row) { desktop in
                SwitcherCard(desktop: desktop, width: width,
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
    let isSelected: Bool
    let isCurrent: Bool
    let selectedWindow: WindowRef?
    let releaseSymbols: String
    let icons: [pid_t: NSImage]
    let onSelect: (SwitcherSelection) -> Void

    private var letter: String? { desktop.number.flatMap { SwitcherCommand.desktopLabel($0) } }

    /// macOS has no shortcut for a fullscreen Space or a Desktop past 9; focusing a window there shows it.
    private var target: SwitcherSelection {
        if (desktop.number ?? 10) > 9, let window = desktop.windows.first { return .window(window.ref) }
        return .desktop(desktop.id)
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
        .frame(width: width, height: SwitcherLayout.cardHeight(width: width, aspect: desktop.aspect))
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
            Text(desktopName(desktop))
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
        ZStack(alignment: .topLeading) {
            ForEach(Array(desktop.windows.enumerated()), id: \.element.id) { index, window in
                let rect = SwitcherLayout.tileRect(window.frame, in: size)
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
        let iconSide = max(0, min(36, size.width - 8, size.height - 8))
        return ZStack(alignment: .topLeading) {
            // Opaque under the tint, so overlapping floating windows stay readable.
            shape.fill(Color(nsColor: .windowBackgroundColor))
            shape.fill(isSelected ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.08))
            SwitcherIcon(icon: icon)
                .frame(width: iconSide, height: iconSide)
                .frame(width: size.width, height: size.height)
            if number <= 9 { badge }
        }
        .frame(width: size.width, height: size.height)
        .overlay(shape.strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.18),
                                    lineWidth: isSelected ? 2 : 1))
        .contentShape(shape)
        .onTapGesture { onSelect(.window(window.ref)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Window \(number): \(window.app), \(window.title)")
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
                Text("\(desktopName(desktop)), empty").font(.system(size: 13, weight: .semibold))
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
        return parts.joined(separator: " · ")
    }
}
