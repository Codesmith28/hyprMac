import AppKit
import HyprKit

/// Displays a brief, non-persistent HUD / OSD overlay panel when window state changes (floated / tiled),
/// workspace switches, or windows are thrown between desktops.
public final class OSDNotifier {
    private var panel: NSPanel?
    private var visualEffectView: OSDEffectView?
    private var imageView: NSImageView?
    private var label: NSTextField?
    private var stackView: NSStackView?
    private var dismissWorkItem: DispatchWorkItem?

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
        onMain { $0.display(title: Self.title(app: app, state == .floating ? "Floated" : "Tiled"),
                            icon: Self.icon(for: state)) }
    }

    public func showCentered(app: String?) {
        onMain { $0.display(title: Self.title(app: app, "Centered"), icon: Self.symbol("viewfinder", "scope", "target")) }
    }

    public func showSpaceSwitch(toSpace: Int) {
        onMain { $0.display(title: "Desktop \(toSpace)", icon: Self.symbol("rectangle.stack", "macwindow")) }
    }

    /// The arrow points left only when both desktops are known and the window moves down in number.
    public func showSpaceThrow(app: String?, fromSpace: Int? = nil, toSpace: Int) {
        onMain { osd in
            let isLeft = fromSpace.map { toSpace < $0 } ?? false
            let icon = isLeft ? Self.symbol("arrow.left.to.line", "arrow.backward.square")
                              : Self.symbol("arrow.right.to.line", "arrow.forward.square")
            osd.display(title: Self.title(app: app, "Desktop \(toSpace)", separator: " ➔ "), icon: icon)
        }
    }

    /// A short plain message: a lightweight notice that would otherwise be a notification.
    public func showNotice(_ text: String, symbol: String = "exclamationmark.triangle") {
        onMain { $0.display(title: text, icon: Self.symbol(symbol)) }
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

    /// Generates a 9-slice resizable rounded rectangle mask image matching the corner radius.
    /// Setting this on `NSVisualEffectView.maskImage` ensures WindowServer compositor clips
    /// the blur material cleanly without rectangular bleed at the rounded corners.
    public static func makeCapsuleMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2.0
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        return image
    }

    private func setupPanelIfNeeded() -> NSPanel {
        if let panel { return panel }

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 140, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.alphaValue = 0.0

        let effect = OSDEffectView(frame: p.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 140, height: 44))
        effect.material = .hudWindow
        effect.state = .active
        effect.blendingMode = .behindWindow

        let iconView = NSImageView()
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .labelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24)
        ])

        let textLabel = NSTextField(labelWithString: "")
        textLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        textLabel.textColor = .labelColor
        textLabel.alignment = .left
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.maximumNumberOfLines = 1
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            textLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 320)
        ])

        let stack = NSStackView(views: [iconView, textLabel])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false

        effect.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: effect.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: effect.centerYAnchor),
        ])

        p.contentView = effect

        self.panel = p
        self.visualEffectView = effect
        self.imageView = iconView
        self.label = textLabel
        self.stackView = stack
        return p
    }

    private func targetFrame(for size: NSSize) -> NSRect {
        // The display of the window acted on (focused window via AX), else the mouse's display.
        let screen = OSDDisplay.currentScreen()
            ?? NSScreen.main
            ?? NSScreen.screens.first

        let visibleRect = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = visibleRect.midX - (size.width / 2.0)
        let preferredY = visibleRect.minY + 120.0
        let y = min(visibleRect.maxY - size.height - 20.0, max(visibleRect.minY + 60.0, preferredY))
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func display(title: String, icon: NSImage?) {
        let panel = setupPanelIfNeeded()

        // Cancel pending fade-out timer
        dismissWorkItem?.cancel()
        dismissWorkItem = nil

        label?.stringValue = title
        label?.invalidateIntrinsicContentSize()
        imageView?.image = icon
        imageView?.invalidateIntrinsicContentSize()
        stackView?.layoutSubtreeIfNeeded()

        // Sizing: dynamically computed from stack fitting size plus padding (horizontal: 18pt each side, vertical: 10pt top/bottom)
        let paddingH: CGFloat = 18.0
        let paddingV: CGFloat = 10.0

        let stackFitting = stackView?.fittingSize ?? NSSize(width: 80, height: 24)
        let height = ceil(stackFitting.height + (paddingV * 2.0))
        let width = max(height, ceil(stackFitting.width + (paddingH * 2.0)))
        let cornerRadius = height / 2.0

        // Rounded corners: the 9-slice mask image is the only clip; the view strokes its own border.
        visualEffectView?.cornerRadius = cornerRadius

        panel.isOpaque = false
        panel.backgroundColor = .clear

        let panelSize = NSSize(width: width, height: height)
        let targetRect = targetFrame(for: panelSize)

        // Disable CoreAnimation actions during instantaneous frame/content updates so quick successions stay in sync
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(targetRect, display: true)
        panel.invalidateShadow()

        let isAlreadyVisible = panel.isVisible && panel.alphaValue > 0.05

        if isAlreadyVisible {
            // Already visible: instantly snap to full opacity without fade delay
            panel.alphaValue = 0.95
            CATransaction.commit()
            panel.orderFrontRegardless()
        } else {
            // First appearance: fast smooth fade-in
            panel.alphaValue = 0.0
            CATransaction.commit()
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.08
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 0.95
            }
        }

        // Stays visible for ~1.2s then fades out smoothly (~0.20s) to alpha 0
        let workItem = DispatchWorkItem { [weak panel] in
            guard let panel else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.20
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0.0
            }, completionHandler: {
                if panel.alphaValue == 0.0 {
                    panel.orderOut(nil)
                }
            })
        }
        self.dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }
}
