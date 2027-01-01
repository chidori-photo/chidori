import Foundation
import ChidoriServices

/// A file system in memory for tests, with the same answers as the real ones where the
/// contract asks for them. Entries are sorted by name, and failures throw, except that
/// `.notFound` looks up as nothing and `.notDirectory` on a file stands for a file whose size
/// and time the NAS can't report. A folder that only its parent's listing shows is empty.
public final class FakeFileSystem: FileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var listing: [String: [FileEntry]]
    private var failures: [String: FileSystemError] = [:]
    private var calls: [String] = []
    private var onMainThread = false
    private var beforeListing: (@Sendable (String) -> Void)?
    private var beforeLookup: (@Sendable (String) -> Void)?

    /// Runs `action` at the start of every listing, with its path.
    public func setBeforeListing(_ action: @escaping @Sendable (String) -> Void) {
        lock.withLock { beforeListing = action }
    }

    /// Runs `action` at the start of every lookup of a single name, with its path.
    public func setBeforeLookup(_ action: @escaping @Sendable (String) -> Void) {
        lock.withLock { beforeLookup = action }
    }

    private var folderTimes: [String: Int64] = [:]

    public init(_ listing: [String: [FileEntry]]) {
        self.listing = listing
    }

    public func setListing(_ entries: [FileEntry], at path: String) {
        lock.lock()
        listing[path] = entries
        lock.unlock()
    }

    public func listing(at path: String) -> [FileEntry] {
        lock.withLock { listing[path] ?? [] }
    }

    /// Makes calls for `path` throw `error`, as far as each one allows: an entry with
    /// `.notDirectory` is still a file without details, and `.notFound` is nothing.
    /// `nil` lets it succeed again.
    public func setFailure(_ error: FileSystemError?, at path: String) {
        lock.lock()
        failures[path] = error
        lock.unlock()
    }

    public func listDirectory(atPath path: String) throws -> [FileEntry] {
        lock.withLock { beforeListing }?(path)
        lock.lock()
        defer { lock.unlock() }
        calls.append(path)
        onMainThread = onMainThread || Thread.isMainThread
        if let failure = failures[path] {
            throw failure
        }
        if let entries = listing[path] {
            return entries.sorted { $0.name < $1.name }
        }
        // As on the NAS, a folder that only its parent's listing shows is empty.
        switch listedEntry(atPath: path)?.kind {
        case .directory: return []
        case nil: throw FileSystemError.notFound
        default: throw FileSystemError.notDirectory
        }
    }

    /// What the parent's listing shows. Only for use while the lock is held.
    private func listedEntry(atPath path: String) -> FileEntry? {
        let slash = path.lastIndex(of: "/") ?? path.startIndex
        let name = path[path.index(after: slash)...]
        return listing[String(path[..<slash])]?.first { $0.name == name }
    }

    /// Finds what the parent's listing shows, unless listing the path itself
    /// says that it is gone.
    public func entryKind(atPath path: String) throws -> FileEntryKind? {
        try entry(atPath: path)?.kind
    }

    public func entry(atPath path: String) throws -> FileEntry? {
        lock.withLock { beforeLookup }?(path)
        return try lock.withLock {
            onMainThread = onMainThread || Thread.isMainThread
            switch failures[path] {
            case .notFound: return nil
            case .notDirectory:
                let name = String(path.split(separator: "/").last ?? "")
                return FileEntry(name: name, kind: .regularFile)
            case let failure?: throw failure
            case nil: break
            }
            let parent = Self.parent(of: path)
            if listing[parent] == nil, let kind = listedEntry(atPath: parent)?.kind, kind != .directory {
                throw FileSystemError.notDirectory
            }
            return listedEntry(atPath: path)
        }
    }

    public func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        try entry(atPath: path)
    }

    /// What the test set with `setFolderTime`, or nil unless it says one. Without it, a
    /// check lists the folder. Throws when no folder is there, as the contract requires.
    public func folderModificationTime(atPath path: String) throws -> Int64? {
        try lock.withLock {
            if let failure = failures[path] { throw failure }
            if let entry = listedEntry(atPath: path) {
                guard entry.kind == .directory else { throw FileSystemError.notDirectory }
                return folderTimes[path]
            }
            if listing[path] != nil { return folderTimes[path] }
            throw FileSystemError.notFound
        }
    }

    public func setFolderTime(_ time: Int64, at path: String) {
        lock.withLock { folderTimes[path] = time }
    }

    public var listedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    public var listedOnMainThread: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onMainThread
    }

    public func resetCalls() {
        lock.lock()
        calls.removeAll()
        lock.unlock()
    }

    private static func parent(of path: String) -> String {
        String(path[..<(path.lastIndex(of: "/") ?? path.startIndex)])
    }
}
