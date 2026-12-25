import Darwin
import Dispatch
import Foundation

/// Calls `onChange` when the config file is saved with different content.
///
/// Editors save atomically (write a temp file, rename it over the target), which replaces the
/// file's inode, so this watches the parent directory as well as the file. It debounces bursts
/// of events and compares a fingerprint (mtime,
/// size, content hash) so a `touch` or a re-save of identical content does nothing. It works
/// when the file doesn't exist yet and when the directory itself appears later.
public final class ConfigWatcher {
    struct Fingerprint: Equatable {
        var mtime: timespec
        var size: Int
        var contentHash: Int?
        /// Content decides when both sides were hashed (so a `touch` or an identical re-save is
        /// not a change); mtime + size decide for files too big to hash.
        static func == (a: Fingerprint, b: Fingerprint) -> Bool {
            if let x = a.contentHash, let y = b.contentHash { return x == y }
            return a.contentHash == nil && b.contentHash == nil && a.size == b.size
                && a.mtime.tv_sec == b.mtime.tv_sec && a.mtime.tv_nsec == b.mtime.tv_nsec
        }
    }

    public let path: URL
    private let debounce: TimeInterval
    private let retryInterval: TimeInterval
    private let queue: DispatchQueue
    private let onChange: () -> Void

    // All state below is confined to `queue`.
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?
    private var retry: DispatchWorkItem?
    private var last: Fingerprint?
    private var running = false

    /// `onChange` runs on `queue`.
    public init(path: URL, debounce: TimeInterval = 0.3, retryInterval: TimeInterval = 2,
                queue: DispatchQueue = DispatchQueue(label: "dev.codesmith28.hyprmac.config-watcher"),
                onChange: @escaping () -> Void) {
        self.path = path; self.debounce = debounce; self.retryInterval = retryInterval
        self.queue = queue; self.onChange = onChange
    }

    deinit { stopNow() }

    /// Starts watching. The file's current state is the baseline: only later changes fire.
    public func start() {
        queue.sync {
            guard !running else { return }
            running = true
            last = fingerprint()
            attach()
            schedule() // the file may have changed between the baseline and the watch
        }
    }

    public func stop() { queue.sync { stopNow() } }

    private func stopNow() {
        running = false
        pending?.cancel(); pending = nil
        retry?.cancel(); retry = nil
        detach()
    }

    // MARK: watching

    /// (Re)opens every watch: the file itself (in-place writes), its folder (atomic saves) and, for a
    /// symlink, the target's folder. Called again after each event, so replaced files are picked up.
    private func attach() {
        guard running else { return }
        detach()
        let real = path.resolvingSymlinksInPath()
        let folders = Set([path.deletingLastPathComponent().path, real.deletingLastPathComponent().path])
        var complete = true
        for folder in folders where !watch(folder) { complete = false } // doesn't exist yet
        // A missing file shows up as a folder event, except behind a link we can't resolve yet.
        let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: path.path)) != nil
        if !watch(real.path), isLink { complete = false }
        if !complete { scheduleRetry() }
    }

    private func detach() {
        sources.forEach { $0.cancel() }
        sources.removeAll()
    }

    private func watch(_ item: String) -> Bool {
        let fd = open(item, O_EVTONLY)
        guard fd >= 0 else { return false }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete, .link, .attrib], queue: queue)
        src.setEventHandler { [weak self] in
            self?.attach()
            self?.schedule()
        }
        src.setCancelHandler { close(fd) }
        sources.append(src)
        src.resume()
        return true
    }

    private func scheduleRetry() {
        retry?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.running else { return }
            self.retry = nil
            self.attach()
            self.schedule()
        }
        retry = item
        queue.asyncAfter(deadline: .now() + retryInterval, execute: item)
    }

    // MARK: debounce + change detection

    private func schedule() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.check() }
        pending = item
        queue.asyncAfter(deadline: .now() + debounce, execute: item)
    }

    private func check() {
        pending = nil
        guard running else { return }
        let now = fingerprint()
        guard now != last else { return }
        last = now
        // A deleted file leaves the previous settings in place; nothing to reload.
        if now != nil { onChange() }
    }

    /// Hashing is capped; bigger files (the loader rejects them anyway) use mtime + size alone.
    private static let hashLimit = 256 * 1024

    private func fingerprint() -> Fingerprint? {
        var st = stat()
        guard stat(path.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        var hash: Int?
        if st.st_size <= Self.hashLimit, let data = try? Data(contentsOf: path) {
            var h = Hasher(); h.combine(data); hash = h.finalize()
        }
        return Fingerprint(mtime: st.st_mtimespec, size: Int(st.st_size), contentHash: hash)
    }
}
