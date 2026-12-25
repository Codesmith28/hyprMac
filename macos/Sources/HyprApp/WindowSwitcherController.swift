import AppKit
import HyprKit
import HyprPlatform
import SwiftUI

/// Never takes keyboard focus: the keys arrive through `KeyGrabber`, and the user's app stays key.
private final class SwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class SwitcherHostingView: NSHostingView<WindowSwitcherView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns one window switching session, from the shortcut to letting go.
@MainActor
final class WindowSwitcherController {
    private struct Session {
        let trigger: KeySpec
        /// Commands that arrived before the snapshot, in order.
        var pending: [SwitcherCommand]
        var commitRequested = false
        /// Nil until the snapshot lands.
        var state: SwitcherState?
        var icons: [pid_t: NSImage] = [:]
    }

    private let takeSnapshot: (@escaping (SwitcherSnapshot?) -> Void) -> Void
    private let focus: (SwitcherSelection) -> Void
    private let grabber = KeyGrabber()
    private var session: Session?
    /// Tells a late snapshot that its session is gone.
    private var generation = 0
    private var releaseTimer: Timer?
    private var panel: NSPanel?
    private var host: SwitcherHostingView?

    init(takeSnapshot: @escaping (@escaping (SwitcherSnapshot?) -> Void) -> Void,
         focus: @escaping (SwitcherSelection) -> Void) {
        self.takeSnapshot = takeSnapshot
        self.focus = focus
    }

    /// The switcher shortcut: opens a session, or cycles the open one.
    func press(_ trigger: KeySpec, backwards: Bool) {
        let step = SwitcherCommand.cycle(backwards ? -1 : 1)
        if session != nil { return handle(step) }
        generation += 1
        let current = generation
        session = Session(trigger: trigger, pending: [step])
        if grabber.start({ [weak self] code, modifiers in self?.key(code, modifiers) }) {
            // Polled, not event driven: one check covers quick taps, missed events and secure input.
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkRelease() } // it runs on the main run loop
            }
            RunLoop.main.add(timer, forMode: .common)
            releaseTimer = timer
        } else {
            session?.commitRequested = true
        }
        takeSnapshot { [weak self] snapshot in self?.opened(snapshot, generation: current) }
    }

    private func key(_ code: CGKeyCode, _ modifiers: KeyModifiers) {
        guard let trigger = session?.trigger,
              let command = SwitcherCommand(keyCode: code, modifiers: modifiers, trigger: trigger) else { return }
        handle(command)
    }

    private func handle(_ command: SwitcherCommand) {
        guard var s = session, !s.commitRequested else { return }
        switch command {
        case .commit: commit()
        case .cancel: end(fade: true)
        default:
            if s.state != nil {
                s.state?.apply(command)
                session = s
                render()
            } else {
                s.pending.append(command)
                session = s
            }
        }
    }

    private static func isHeld(_ trigger: KeySpec) -> Bool {
        KeyGrabber.heldModifiers.contains(trigger.modifiers)
    }

    private func checkRelease() {
        if let trigger = session?.trigger, !Self.isHeld(trigger) { commit() }
    }

    private func opened(_ snapshot: SwitcherSnapshot?, generation: Int) {
        guard generation == self.generation, var s = session, s.state == nil else { return }
        guard let snapshot else { return end(fade: false) }
        var state = SwitcherState(snapshot)
        for command in s.pending { state.apply(command) }
        s.pending = []
        s.state = state
        session = s
        // A quick tap never shows the overlay.
        if s.commitRequested || !Self.isHeld(s.trigger) { commit() } else { show(snapshot) }
    }

    private func commit() {
        guard let state = session?.state else {
            // No snapshot yet: remember it, and give the keyboard back right away.
            session?.commitRequested = true
            releaseInput()
            return
        }
        finish(state.selection, in: state.snapshot)
    }

    private func finish(_ selection: SwitcherSelection?, in snapshot: SwitcherSnapshot) {
        // Hidden without a fade, so the target isn't covered.
        end(fade: false)
        guard let selection else { return }
        if case .window(let ref) = selection, ref == snapshot.focused { return }
        focus(selection)
    }

    private func releaseInput() {
        grabber.stop()
        releaseTimer?.invalidate()
        releaseTimer = nil
    }

    private func end(fade: Bool) {
        session = nil
        releaseInput()
        guard let p = panel else { return }
        panel = nil
        host = nil
        guard fade else { return p.orderOut(nil) }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
    }

    // MARK: - panel

    private func show(_ snapshot: SwitcherSnapshot) {
        for pid in Set(snapshot.desktops.flatMap { $0.windows.map(\.ref.pid) }) {
            let app = NSRunningApplication(processIdentifier: pid)
            // The bundle's icon is what Finder and the Dock show; the running app's own can differ (Zen).
            session?.icons[pid] = app?.bundleURL.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? app?.icon
        }
        let screen = Self.screen(for: snapshot.display)
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        guard let view = makeView(screen: frame.size) else { return }
        let hosting = SwitcherHostingView(rootView: view)
        // The panel covers the screen; the content must not resize it.
        hosting.sizingOptions = []

        let p = SwitcherPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        p.contentView = hosting
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.setFrame(frame, display: true)
        panel = p
        host = hosting
        p.orderFrontRegardless()
    }

    private func render() {
        guard let panel, let view = makeView(screen: panel.frame.size) else { return }
        host?.rootView = view
    }

    private func makeView(screen: CGSize) -> WindowSwitcherView? {
        guard let s = session, let state = s.state else { return nil }
        return WindowSwitcherView(
            state: state, trigger: s.trigger, icons: s.icons, screen: screen,
            onSelect: { [weak self] in self?.finish($0, in: state.snapshot) },
            onCancel: { [weak self] in self?.end(fade: true) })
    }

    private static func screen(for display: DisplayID) -> NSScreen? {
        let number = NSDeviceDescriptionKey("NSScreenNumber")
        return NSScreen.screens.first { ($0.deviceDescription[number] as? NSNumber)?.uint32Value == display }
            ?? NSScreen.main
    }
}
