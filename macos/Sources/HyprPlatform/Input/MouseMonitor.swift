import AppKit
import Foundation

/// Global left-mouse monitor. Synthetic events (ours) are ignored.
public protocol MouseMonitoring: AnyObject {
    func start(_ handler: @escaping (PlatformEvent) -> Void)
    func stop()
}

public final class SystemMouseMonitor: MouseMonitoring {
    private var monitor: Any?
    public init() {}

    /// Must be called on the main thread.
    public func start(_ handler: @escaping (PlatformEvent) -> Void) {
        stop()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
            let userData = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
            guard !SyntheticEventMarker.isSynthetic(userData: userData) else { return }
            let p = event.cgEvent?.location ?? .zero // top-left global
            handler(event.type == .leftMouseDown ? .userDragBegan(p) : .userDragEnded(p))
        }
    }

    public func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
    }
}
