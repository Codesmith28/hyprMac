import AppKit
import HyprPlatform

/// The highlight that shows where a dragged tile will land. Built on first use, then reused.
final class DropPreviewPanel {
    private let panel: NSPanel
    private let view = NSView()

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        view.wantsLayer = true
        view.layer?.cornerRadius = 10
        view.layer?.borderWidth = 2
        panel.contentView = view
    }

    /// `frame` is in top-left coordinates; nil hides the highlight.
    func show(_ frame: CGRect?) {
        guard let frame, let primary = NSScreen.screens.first else { return panel.orderOut(nil) }
        // Set each time: the accent colour can change while the app runs.
        view.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        // The conversion is its own inverse.
        panel.setFrame(DisplayGeometry.topLeft(fromAppKit: frame, primaryHeight: primary.frame.height), display: true)
        panel.orderFrontRegardless()
    }
}
