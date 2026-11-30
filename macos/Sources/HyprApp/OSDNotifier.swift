import AppKit
import HyprKit

/// Displays a brief, non-persistent HUD / OSD overlay panel when window state changes (floated / tiled),
/// workspace switches, or windows are thrown between desktops.
public final class OSDNotifier {
    /// Built on first use, so the app pays nothing until the first OSD.
    private lazy var panel = OSDPanel()

    public init() {}

    /// "Ghostty: Floated" / "Floated": the app name is optional, blank counts as absent.
    private static func title(app: String?, _ text: String, separator: String = ": ") -> String {
        guard let app = app?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty else { return text }
        return "\(app)\(separator)\(text)"
    }

    /// Everything that touches AppKit runs on the main thread.
    private func onMain(_ work: @escaping (OSDNotifier) -> Void) {
        if Thread.isMainThread { work(self) } else { DispatchQueue.main.async { [self] in work(self) } }
    }

    public func show(app: String?, state: WindowToggleState) {
        onMain { $0.panel.display(title: Self.title(app: app, state == .floating ? "Floated" : "Tiled"),
                            icon: Self.icon(for: state)) }
    }

    public func showCentered(app: String?) {
        onMain { $0.panel.display(title: Self.title(app: app, "Centered"), icon: Self.symbol("viewfinder", "scope", "target")) }
    }

    public func showSpaceSwitch(toSpace: Int) {
        onMain { $0.panel.display(title: "Desktop \(toSpace)", icon: Self.symbol("rectangle.stack", "macwindow")) }
    }

    /// The arrow points left only when both desktops are known and the window moves down in number.
    public func showSpaceThrow(app: String?, fromSpace: Int? = nil, toSpace: Int) {
        onMain { osd in
            let isLeft = fromSpace.map { toSpace < $0 } ?? false
            let icon = isLeft ? Self.symbol("arrow.left.to.line", "arrow.backward.square")
                              : Self.symbol("arrow.right.to.line", "arrow.forward.square")
            osd.panel.display(title: Self.title(app: app, "Desktop \(toSpace)", separator: " ➔ "), icon: icon)
        }
    }

    /// A short plain message: a lightweight notice that would otherwise be a notification.
    public func showNotice(_ text: String, symbol: String = "exclamationmark.triangle") {
        onMain { $0.panel.display(title: text, icon: Self.symbol(symbol)) }
    }

    private static func icon(for state: WindowToggleState) -> NSImage? {
        state == .floating ? symbol("macwindow.on.rectangle", "square.on.square")
                           : symbol("rectangle.split.2x1", "square.grid.2x2")
    }

    /// The first SF Symbol that exists on this macOS, in the HUD's icon weight.
    private static func symbol(_ names: String...) -> NSImage? {
        for name in names {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
                return image.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
            }
        }
        return nil
    }
}
