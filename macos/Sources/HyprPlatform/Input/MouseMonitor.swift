import AppKit
import Foundation

/// Global left-mouse monitor. Synthetic events (ours) are ignored.
public protocol MouseMonitoring: AnyObject {
    func start(_ handler: @escaping (PlatformEvent) -> Void)
    func stop()
}

public final class SystemMouseMonitor: MouseMonitoring {
    private var monitor: Any?
    private var lastMove: TimeInterval = 0
    /// At most one `userDragMoved` per this many seconds.
    private static let moveInterval: TimeInterval = 0.03
    public init() {}

    /// Must be called on the main thread.
    public func start(_ handler: @escaping (PlatformEvent) -> Void) {
        stop()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged]) { [weak self] event in
            let userData = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
            guard !SyntheticEventMarker.isSynthetic(userData: userData) else { return }
            let p = event.cgEvent?.location ?? .zero // top-left global
            switch event.type {
            case .leftMouseDown: handler(.userDragBegan(p))
            case .leftMouseUp: handler(.userDragEnded(p))
            default:
                guard let self, event.timestamp - self.lastMove >= Self.moveInterval else { return }
                self.lastMove = event.timestamp
                handler(.userDragMoved(p))
            }
        }
    }

    public func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
    }
}
