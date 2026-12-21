import CoreGraphics
import Foundation

/// Recognises moved/resized notifications caused by our own writes.
///
/// The executor records every frame it expects a window to pass through; an observed frame
/// within `tolerance` points of a record younger than `window` seconds is an echo. Thread-safe.
public final class EchoFilter: @unchecked Sendable {
    public let window: TimeInterval
    public let tolerance: CGFloat
    private let lock = NSLock()
    private var records: [WindowRef: [(frame: CGRect, at: TimeInterval)]] = [:]
    private var inFlight: [WindowRef: Int] = [:]
    private var writeEpochs: [WindowRef: UInt64] = [:]

    public init(window: TimeInterval = 1.0, tolerance: CGFloat = 2) {
        self.window = window
        self.tolerance = tolerance
    }

    /// Marks the start of an executor write for `ref` (pair with `endWrite`).
    /// While a write is in flight, any moved/resized event for `ref` — including
    /// clamped intermediate frames before the read-back is recorded — is an echo.
    public func beginWrite(_ ref: WindowRef) {
        lock.lock()
        inFlight[ref, default: 0] += 1
        writeEpochs[ref, default: 0] &+= 1
        lock.unlock()
    }

    public func endWrite(_ ref: WindowRef) {
        lock.lock()
        if let n = inFlight[ref] {
            inFlight[ref] = n > 1 ? n - 1 : nil
            writeEpochs[ref, default: 0] &+= 1
        }
        lock.unlock()
    }

    /// Monotonic counter incremented when a write starts or ends for `ref`.
    /// Callers that read a window's frame before calling `isEcho` can compare epochs
    /// before and after the read to ignore intermediate frames from an overlapping write.
    public func writeEpoch(_ ref: WindowRef) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        return writeEpochs[ref, default: 0]
    }

    public func record(_ ref: WindowRef, frame: CGRect, at now: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        var list = records[ref, default: []].filter { now - $0.at <= window }
        list.append((frame, now))
        records[ref] = list
    }

    public func isEcho(_ ref: WindowRef, observedFrame: CGRect, now: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if inFlight[ref, default: 0] > 0 { return true }
        return records[ref, default: []].contains {
            now - $0.at <= window && now >= $0.at - window && $0.frame.isApproximately(observedFrame, tolerance: tolerance)
        }
    }

    public func forget(_ ref: WindowRef) {
        lock.lock()
        records[ref] = nil
        inFlight[ref] = nil
        writeEpochs[ref] = nil
        lock.unlock()
    }

    public func forget(pid: pid_t) {
        lock.lock()
        records = records.filter { $0.key.pid != pid }
        inFlight = inFlight.filter { $0.key.pid != pid }
        writeEpochs = writeEpochs.filter { $0.key.pid != pid }
        lock.unlock()
    }
}
