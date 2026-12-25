import CoreGraphics
import Foundation

/// Builds engine window ids `(generation << 32) | CGWindowID` (see `hm_window_id`).
///
/// The generation of a `CGWindowID` increases whenever a *different* pid claims it
/// (window id reused after an app relaunch), so the engine never confuses the two.
/// Thread-safe.
public final class WindowIdentityMap: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: [CGWindowID: (pid: pid_t, gen: UInt32)] = [:]
    private var reverse: [UInt64: WindowRef] = [:]
    /// Windows that took over another one's id (native tabs).
    private var adopted: [WindowRef: UInt64] = [:]

    public init() {}

    public func engineID(for ref: WindowRef) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        if let id = adopted[ref] { return id }
        var gen: UInt32 = 0
        if let cur = generation[ref.windowID] {
            gen = cur.pid == ref.pid ? cur.gen : cur.gen &+ 1
        }
        generation[ref.windowID] = (ref.pid, gen)
        let id = (UInt64(gen) << 32) | UInt64(ref.windowID)
        reverse[id] = ref
        return id
    }

    public func ref(forEngineID id: UInt64) -> WindowRef? {
        lock.lock(); defer { lock.unlock() }
        return reverse[id]
    }

    /// `ref` takes over `id`; the window that had it gets a new id if it is ever seen on its own.
    public func rebind(engineID id: UInt64, to ref: WindowRef) {
        lock.lock(); defer { lock.unlock() }
        if let old = reverse[id] {
            adopted[old] = nil
            if let cur = generation[old.windowID] { generation[old.windowID] = (cur.pid, cur.gen &+ 1) }
        }
        adopted[ref] = id
        reverse[id] = ref
    }

    /// Drop the reverse mapping (the generation counter is kept so ids are never reused).
    public func forget(engineID id: UInt64) {
        lock.lock(); defer { lock.unlock() }
        if let ref = reverse.removeValue(forKey: id), adopted[ref] == id { adopted[ref] = nil }
    }
}
