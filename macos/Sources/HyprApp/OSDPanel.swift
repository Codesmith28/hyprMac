import AppKit
import os

/// The HUD window behind `OSDNotifier`: a capsule with an icon and one line of text that fades in,
/// stays ~1.2s and fades out. Built on first use, then reused; a new message replaces the old one.
final class OSDPanel {
    private let panel: NSPanel
    private let effect: OSDEffectView
    private let iconView = NSImageView()
    private let textLabel = NSTextField(labelWithString: "")
    private let stack: NSStackView
    private var dismissWorkItem: DispatchWorkItem?
    private var displayGeneration = 0

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 140, height: 44),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0.0

        effect = OSDEffectView(frame: panel.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 140, height: 44))
        effect.material = .hudWindow
        effect.state = .active
        effect.blendingMode = .behindWindow

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .labelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
        ])

        textLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        textLabel.textColor = .labelColor
        textLabel.alignment = .left
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.maximumNumberOfLines = 1
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([textLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 320)])

        stack = NSStackView(views: [iconView, textLabel])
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
        panel.contentView = effect
    }

    func display(title: String, icon: NSImage?) {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        displayGeneration += 1
        let gen = displayGeneration

        textLabel.stringValue = title
        textLabel.invalidateIntrinsicContentSize()
        iconView.image = icon
        iconView.invalidateIntrinsicContentSize()
        stack.layoutSubtreeIfNeeded()

        // Sized to the stack plus 18pt / 10pt padding; the capsule's radius is half its height.
        let fitting = stack.fittingSize
        let height = max(24.0, ceil(fitting.height + 10.0 * 2.0))
        let width = max(height, ceil(fitting.width + 18.0 * 2.0))
        effect.cornerRadius = height / 2.0

        let targetFrame = Self.frame(for: NSSize(width: width, height: height))

        // No implicit animations: quick successions of messages must stay in sync.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(targetFrame, display: true)
        effect.layoutSubtreeIfNeeded()
        panel.invalidateShadow()
        let alreadyVisible = panel.isVisible && panel.alphaValue > 0.05
        panel.alphaValue = alreadyVisible ? 0.95 : 0.0
        CATransaction.commit()
        panel.orderFrontRegardless()
        log.info("osd display '\(title, privacy: .public)' frame=\(NSStringFromRect(targetFrame), privacy: .public) visible=\(alreadyVisible)")
        if !alreadyVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.08
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 0.95
            }
        }
        scheduleFadeOut(generation: gen)
    }

    private func scheduleFadeOut(generation gen: Int) {
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.displayGeneration == gen else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.20
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                self.panel.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                guard let self, self.displayGeneration == gen else { return }
                self.panel.orderOut(nil)
            })
        }
        dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }

    private static func frame(for size: NSSize) -> NSRect {
        let screen = OSDDisplay.currentScreen() ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = visible.midX - size.width / 2.0
        let y = min(visible.maxY - size.height - 20.0, max(visible.minY + 60.0, visible.minY + 120.0))
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }
}
