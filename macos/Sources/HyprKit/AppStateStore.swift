import CoreGraphics
import Foundation

/// Saved window state for an application bundle.
public struct SavedAppState: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case floating
        case tiled
        case fullscreen
    }

    public var state: State
    public var frame: CGRect?

    public init(state: State, frame: CGRect? = nil) {
        self.state = state
        self.frame = frame
    }
}

/// Persists application window states (floating / tiled / fullscreen, and frames) across close and reopen.
/// File storage is at `~/.config/hyprmac/state.json`. Loads on initialization, writes changes atomically.
public final class AppStateStore: @unchecked Sendable {
    public static var defaultPath: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/hyprmac/state.json")
    }

    /// Keys under this prefix hold app settings (`AppSettings`), not window states.
    static let settingPrefix = "dev.codesmith28.hyprmac.setting."
    /// In the file only. Without it the window entries predate "explicit choices only" and are dropped.
    private static let versionKey = "dev.codesmith28.hyprmac.state_version_2"

    public let path: URL?
    private let lock = NSLock()
    private var mapping: [String: SavedAppState] = [:]

    public init(path: URL? = AppStateStore.defaultPath) {
        self.path = path
        load()
    }

    public func savedState(for bundleID: String) -> SavedAppState? {
        lock.lock()
        defer { lock.unlock() }
        return mapping[bundleID]
    }

    /// Applies `change` and writes the result under the lock, so an older snapshot never wins.
    private func mutate(_ change: (inout [String: SavedAppState]) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&mapping)
        persist(mapping)
    }

    /// Drops every saved window state, keeping the app settings.
    public func forgetWindowStates() {
        mutate { $0 = $0.filter { $0.key.hasPrefix(Self.settingPrefix) } }
    }

    public func save(bundleID: String, state: SavedAppState) {
        mutate { $0[bundleID] = state }
    }

    public func save(bundleID: String, state: SavedAppState.State, frame: CGRect? = nil) {
        save(bundleID: bundleID, state: SavedAppState(state: state, frame: frame))
    }

    public func remove(bundleID: String) {
        mutate { $0.removeValue(forKey: bundleID) }
    }

    public func clear() {
        mutate { $0.removeAll() }
    }

    public var states: [String: SavedAppState] {
        lock.lock()
        defer { lock.unlock() }
        return mapping
    }

    public subscript(bundleID: String) -> SavedAppState? {
        get { savedState(for: bundleID) }
        set {
            if let newValue {
                save(bundleID: bundleID, state: newValue)
            } else {
                remove(bundleID: bundleID)
            }
        }
    }

    private func load() {
        guard let path else { return }
        guard FileManager.default.fileExists(atPath: path.path) else { return }
        guard let data = try? Data(contentsOf: path) else { return }
        guard var decoded = try? JSONDecoder().decode([String: SavedAppState].self, from: data) else {
            // Set the unreadable file aside: the next save would overwrite it.
            let bad = path.appendingPathExtension("bad")
            try? FileManager.default.removeItem(at: bad)
            try? FileManager.default.moveItem(at: path, to: bad)
            return
        }
        if decoded.removeValue(forKey: Self.versionKey) != nil {
            mapping = decoded
        } else {
            mutate { $0 = decoded.filter { $0.key.hasPrefix(Self.settingPrefix) } }
        }
    }

    private func persist(_ snapshot: [String: SavedAppState]) {
        guard let path else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var file = snapshot
            file[Self.versionKey] = SavedAppState(state: .tiled)
            let data = try encoder.encode(file)
            let dir = path.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: path, options: .atomic)
        } catch {
            // Write failed (e.g. read-only filesystem)
        }
    }
}
