import Foundation
import ChidoriDomain
import ChidoriServices

/// A small NAS in memory. Listings, lookups, metadata, fingerprints and the
/// connection check all see the same files, so a deleted one is gone for all of
/// them. Tests can also make it answer wrongly, as during an outage.
///
/// Paths are relative to the volume, such as "Library/Trip/a.jpg".
final class FakeNAS: FileSystem, VolumeConnection, ImageDecoder, ContentHasher, @unchecked Sendable {
    private enum Node {
        case folder
        /// `content` stands for the bytes: equal ones have the same fingerprint.
        case file(size: Int64, modified: Int64, content: Character)
    }

    private let lock = NSLock()
    private var nodes: [String: Node] = ["Library": .folder]
    private var emptyListings: Set<String> = []
    private var listingErrors: [String: FileSystemError] = [:]
    private var lookupErrors: [String: FileSystemError] = [:]
    private var isConnected = true
    private var captureDates: [String: Int64?] = [:]
    private var lookedUp: [String] = []
    private var listed: [String] = []
    private var afterListing: (@Sendable (String) -> Void)?
    private var beforeLookup: (@Sendable (String) -> Void)?

    /// Every name looked up so far.
    var lookups: [String] { lock.withLock { lookedUp } }
    /// Every folder listed so far, also if that failed.
    var listings: [String] { lock.withLock { listed } }

    // MARK: - Changing files

    func addFolders(_ paths: String...) {
        lock.withLock {
            for path in paths {
                nodes[path] = .folder
            }
        }
    }

    func addFile(_ path: String, size: Int64 = 100, modified: Int64 = 1_000, content: Character = "a") {
        lock.withLock { nodes[path] = .file(size: size, modified: modified, content: content) }
    }

    /// Sets the capture date that metadata reads return for one file.
    func setCaptureDate(_ date: Int64?, of path: String) {
        lock.withLock { captureDates[path] = date }
    }

    /// Deletes a file, or a folder with everything inside it.
    func remove(_ path: String) {
        lock.withLock {
            nodes = nodes.filter { $0.key != path && !$0.key.hasPrefix(path + "/") }
        }
    }

    /// Renames or moves a file, or a folder with everything inside it.
    func move(_ path: String, to newPath: String) {
        lock.withLock {
            for (key, node) in nodes where key == path || key.hasPrefix(path + "/") {
                nodes[key] = nil
                nodes[newPath + key.dropFirst(path.count)] = node
            }
        }
    }

    // MARK: - Answering wrongly

    /// Makes listings of a folder come back empty, without an error.
    func listAsEmpty(_ path: String, _ isEmpty: Bool = true) {
        lock.withLock {
            if isEmpty { emptyListings.insert(path) } else { emptyListings.remove(path) }
        }
    }

    func failListing(of path: String, _ error: FileSystemError?) {
        lock.withLock { listingErrors[path] = error }
    }

    func failLookup(of path: String, _ error: FileSystemError?) {
        lock.withLock { lookupErrors[path] = error }
    }

    /// During an outage nothing is found, although the share is still mounted.
    func setConnected(_ value: Bool) {
        lock.withLock { isConnected = value }
    }

    func setAfterListing(_ action: (@Sendable (String) -> Void)?) {
        lock.withLock { afterListing = action }
    }

    func setBeforeLookup(_ action: (@Sendable (String) -> Void)?) {
        lock.withLock { beforeLookup = action }
    }

    // MARK: - Ports

    private func relative(_ path: String) -> String {
        String(path.dropFirst(testMountPath.count + 1))
    }

    private func node(_ path: String) -> Node? {
        lock.withLock { isConnected ? nodes[relative(path)] : nil }
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        let folder = relative(path)
        lock.withLock { listed.append(folder) }
        defer { lock.withLock { afterListing }?(folder) }
        if let error = lock.withLock({ listingErrors[folder] }) {
            throw error
        }
        switch node(path) {
        case nil: throw FileSystemError.notFound
        case .file: throw FileSystemError.notDirectory
        case .folder: break
        }
        return lock.withLock {
            guard !emptyListings.contains(folder) else {
                return []
            }
            return nodes.compactMap { key, node in
                guard key.hasPrefix(folder + "/") else {
                    return nil
                }
                let name = String(key.dropFirst(folder.count + 1))
                guard !name.contains("/") else {
                    return nil
                }
                switch node {
                case .folder:
                    return FileEntry(name: name, kind: .directory)
                case .file(let size, let modified, _):
                    return FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: modified)
                }
            }
            .sorted { $0.name < $1.name }
        }
    }

    func entryKind(atPath path: String) throws -> FileEntryKind? {
        try entry(atPath: path)?.kind
    }

    func entry(atPath path: String) throws -> FileEntry? {
        let name = relative(path)
        lock.withLock { beforeLookup }?(name)
        let error = lock.withLock {
            lookedUp.append(name)
            return lookupErrors[name]
        }
        if let error {
            throw error
        }
        let fileName = String(name.split(separator: "/").last ?? "")
        switch node(path) {
        case nil: return nil
        case .folder: return FileEntry(name: fileName, kind: .directory)
        case .file(let size, let modified, _):
            return FileEntry(name: fileName, kind: .regularFile, fileSize: size, modifiedAt: modified)
        }
    }

    func currentMount(of volume: Volume) -> VolumeMount? {
        VolumeMount(path: testMountPath, sessionID: 1)
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult {
        guard lock.withLock({ isConnected }) else {
            return .failed
        }
        if case .file(let size, _, _) = node(path), size > 0 {
            return .succeeded
        }
        return .gone
    }

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        guard case .file = node(path) else {
            throw ImageDecodingError.unreadable
        }
        let relativePath = relative(path)
        let captureDate = lock.withLock { captureDates[relativePath] ?? 100 }
        return try PhotoMetadata(captureDate: captureDate, width: 100, height: 50, orientation: .up)
    }

    func videoMetadata(atPath path: String) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }

    func quickFingerprint(atPath path: String) throws -> ContentFingerprint {
        guard case .file(let size, _, let content) = node(path) else {
            throw ContentHashingError.notFound
        }
        return try fingerprint(content, size: size)
    }
}

/// A clock that a test can move forward.
final class AdjustableClock: CatalogClock, @unchecked Sendable {
    private let lock = NSLock()
    private var now: Int64 = 5_000

    func advance(by milliseconds: Int64) {
        lock.withLock { now += milliseconds }
    }

    func nowMilliseconds() -> Int64 {
        lock.withLock { now }
    }
}
