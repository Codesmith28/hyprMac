import AppKit
import Foundation

/// Ensures only a single instance of hyprMac runs per user session.
///
/// An atomic kernel file lock (`flock`) decides, so that two simultaneous starts (LaunchAgent +
/// Login Items) can't both exit. LaunchServices (`NSRunningApplication`) only names the winner,
/// and stands in when the lock file can't be opened.
public final class SingleInstanceLock: @unchecked Sendable {
    public enum LockResult: Equatable, Sendable {
        case acquired
        case alreadyRunning(pid: pid_t)
        case lockHeldByOtherProcess
        case cannotCreateLockDirectory(String)

        public var isAcquired: Bool { self == .acquired }
    }

    public let lockPath: String
    public let bundleID: String
    private let otherInstance: (String) -> pid_t?
    private var fileDescriptor: Int32 = -1
    private let lock = NSLock()

    public static var defaultLockPath: String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("hyprMac/hyprMac.lock").path
    }

    public static var defaultBundleID: String {
        Bundle.main.bundleIdentifier ?? "dev.codesmith28.hyprmac"
    }

    public static func runningInstance(bundleID: String) -> pid_t? {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { $0.processIdentifier != me && !$0.isTerminated }?.processIdentifier
    }

    public init(lockPath: String = defaultLockPath, bundleID: String = defaultBundleID,
                otherInstance: @escaping (String) -> pid_t? = SingleInstanceLock.runningInstance) {
        self.otherInstance = otherInstance
        self.lockPath = lockPath
        self.bundleID = bundleID
    }

    deinit {
        release()
    }

    /// Attempts to acquire the single-instance lock.
    ///
    /// - Returns: `.acquired` if this process is the sole active instance, or a failure case if another is running.
    @discardableResult
    public func acquire() -> LockResult {
        lock.lock()
        defer { lock.unlock() }

        let currentPID = ProcessInfo.processInfo.processIdentifier

        // 1. Ensure lockfile directory exists.
        let dir = (lockPath as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        } catch {
            return .cannotCreateLockDirectory(error.localizedDescription)
        }

        // 2. Atomic kernel file lock to prevent simultaneous startup race conditions.
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            return otherInstance(bundleID).map { LockResult.alreadyRunning(pid: $0) } ?? .acquired
        }

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return otherInstance(bundleID).map { LockResult.alreadyRunning(pid: $0) } ?? .lockHeldByOtherProcess
        }

        fileDescriptor = fd

        // Record PID in lockfile for diagnostic inspection.
        ftruncate(fd, 0)
        let pidStr = "\(currentPID)\n"
        _ = pidStr.withCString { write(fd, $0, strlen($0)) }

        return .acquired
    }

    /// Releases the lock and closes the lockfile.
    public func release() {
        lock.lock()
        defer { lock.unlock() }
        if fileDescriptor >= 0 {
            flock(fileDescriptor, LOCK_UN)
            close(fileDescriptor)
            fileDescriptor = -1
        }
    }

    /// True if this lock instance currently holds the file lock.
    public var isHeld: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fileDescriptor >= 0
    }
}
