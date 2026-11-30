import Foundation

/// Manual clock: `sleep` advances time instantly and is logged. Thread-safe.
public final class FakeClock: TimeSource, @unchecked Sendable {
    private let lock = NSLock()
    private var t: TimeInterval
    private var log: [TimeInterval] = []

    public init(start: TimeInterval = 1000) { t = start }

    public func now() -> TimeInterval { lock.lock(); defer { lock.unlock() }; return t }

    public func sleep(_ seconds: TimeInterval) {
        lock.lock(); log.append(seconds); t += max(0, seconds); lock.unlock()
    }

    public func advance(by seconds: TimeInterval) { lock.lock(); t += seconds; lock.unlock() }

    /// Every `sleep` duration requested so far.
    public var sleeps: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return log }
}

/// `DelayScheduler` that records delays and runs work only when told.
public final class FakeDelayScheduler: DelayScheduler, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [(TimeInterval, () -> Void)] = []
    public private(set) var requestedDelays: [TimeInterval] = []
    public init() {}

    public func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) {
        lock.lock(); requestedDelays.append(delay); queue.append((delay, work)); lock.unlock()
    }

    public var pendingCount: Int { lock.lock(); defer { lock.unlock() }; return queue.count }

    /// Runs only the oldest scheduled work item. Returns false if nothing was pending.
    @discardableResult
    public func runNext() -> Bool {
        lock.lock()
        guard !queue.isEmpty else { lock.unlock(); return false }
        let (_, work) = queue.removeFirst()
        lock.unlock()
        work()
        return true
    }

    /// Runs scheduled work (including work scheduled while running) until none is left.
    public func runAll() {
        while true {
            lock.lock()
            guard !queue.isEmpty else { lock.unlock(); return }
            let (_, work) = queue.removeFirst()
            lock.unlock()
            work()
        }
    }
}
