import Darwin
import Foundation
import Synchronization
import ChidoriDomain
import ChidoriServices

/// The thumbnail index in the cache's folder, which replaces itself when it is damaged.
///
/// Everything in it can be made again, so a new one is always better than an error. The
/// catalog must never be treated like that. So this type takes a folder, never a file: it
/// only ever deletes files that have the name of the index, and has no way to be given
/// another one.
public final class SelfRepairingThumbnailCacheIndex: ThumbnailCacheIndex, Sendable {
    public static let fileName = "thumbnail-cache.sqlite"

    /// Which file is open. A path alone doesn't tell, because another copy of the app may
    /// have put a new index there. The number (inode) belongs to one file.
    private struct OpenIndex: Sendable {
        let database: ThumbnailCacheDatabase
        let fileNumber: UInt64
        let createdAt: Date
    }

    private struct State: Sendable {
        var open: OpenIndex
        /// Replacing the index again and again would help nobody, so it happens once
        /// between two starts. After that, errors go to the caller.
        var mayReplace = true
    }

    private let path: String
    private let state: Mutex<State>
    private let onReplacement: @Sendable (SelfRepairingThumbnailCacheIndex) -> Void

    /// Opens the index in `directory`, or makes a new one if there is none, if it is
    /// damaged, or if a newer version of chidori made it.
    ///
    /// - Parameter onReplacement: Called when a damaged index was replaced later on.
    /// - Throws: `ThumbnailCacheError` if that isn't possible, for example because another
    ///   program locks the index or the disk is full. Nothing is deleted then.
    public init(
        directory: URL,
        onReplacement: @escaping @Sendable (SelfRepairingThumbnailCacheIndex) -> Void
    ) throws {
        path = directory.appendingPathComponent(Self.fileName, isDirectory: false).path
        state = Mutex(State(open: try Self.open(atPath: path)))
        self.onReplacement = onReplacement
    }

    /// The index that is in use now, and when its file was made.
    public var current: (database: ThumbnailCacheDatabase, createdAt: Date) {
        let open = state.withLock { $0.open }
        return (open.database, open.createdAt)
    }

    // MARK: - ThumbnailCacheIndex

    public func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? {
        try repairing { try $0.entry(for: key) }
    }

    public func upsert(_ entry: ThumbnailCacheEntry) throws {
        try repairing { try $0.upsert(entry) }
    }

    public func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {
        try repairing { try $0.touch(keys: keys, at: timestamp) }
    }

    public func oldestEntries(limit: Int) throws -> [ThumbnailCacheEntry] {
        try repairing { try $0.oldestEntries(limit: limit) }
    }

    public func totalBytes() throws -> Int64 {
        try repairing { try $0.totalBytes() }
    }

    public func remove(
        keys: [ThumbnailKey],
        deletingFile deleteFile: (ThumbnailKey) throws -> Void
    ) throws {
        try repairing { try $0.remove(keys: keys, deletingFile: deleteFile) }
    }

    /// See `ThumbnailCacheDatabase.deleteUncountedFiles(of:deletingFile:)`.
    public func deleteUncountedFiles(
        of keys: [ThumbnailKey],
        deletingFile deleteFile: (ThumbnailKey) throws -> Void
    ) throws {
        try repairing { try $0.deleteUncountedFiles(of: keys, deletingFile: deleteFile) }
    }

    // MARK: - Repair

    /// Runs `body`. If it finds damage, or the file of the index is gone, replaces the index
    /// and runs it once more.
    private func repairing<T>(_ body: (ThumbnailCacheDatabase) throws -> T) throws -> T {
        let open = state.withLock { $0.open }
        do {
            return try body(open.database)
        } catch let error as ThumbnailCacheError
            where error == .damaged || (error == .storageFailure && isGone(open)) {
            let (replacement, isNew) = try replacement(for: open.database)
            // Afterwards, so that what `body` saves is in the new index before anyone looks
            // for files that aren't.
            defer {
                if isNew {
                    onReplacement(self)
                }
            }
            return try body(replacement)
        }
    }

    /// Whether the file that is open was deleted or replaced. If the whole folder is deleted,
    /// SQLite's error looks like that of a failing disk, so only the path tells. If it can't
    /// be looked up, nobody knows, and nothing may be replaced.
    private func isGone(_ open: OpenIndex) -> Bool {
        switch try? Self.lookUp(path) {
        case .nothing: true
        case .file(let number, _, _): number != open.fileNumber
        case .somethingElse, nil: false
        }
    }

    private func replacement(
        for damaged: ThumbnailCacheDatabase
    ) throws -> (database: ThumbnailCacheDatabase, isNew: Bool) {
        try state.withLock { state in
            // Someone else may have found the same damage first.
            guard state.open.database === damaged else {
                return (state.open.database, false)
            }
            guard state.mayReplace else {
                throw ThumbnailCacheError.damaged
            }
            // Only the cache's own folder: if the one above is gone too, its disk may just be
            // away. This comes first, so that such a failure doesn't use up the replacement.
            guard mkdir((path as NSString).deletingLastPathComponent, 0o755) == 0 || errno == EEXIST else {
                throw ThumbnailCacheError.storageFailure
            }
            state.mayReplace = false
            // SQLite writes to other files beside the index and finds them by name. An open
            // connection could still change those of the new index, so close it first.
            try? damaged.close()
            // Another file is there already if another copy of the app was faster, and none
            // if someone emptied or deleted the cache's folder.
            if case .file(let number, _, _) = try Self.lookUp(path), number == state.open.fileNumber {
                try Self.deleteIndex(atPath: path)
            }
            state.open = try Self.open(atPath: path)
            return (state.open.database, true)
        }
    }

    private static func open(atPath path: String) throws -> OpenIndex {
        switch try lookUp(path) {
        case .nothing:
            break
        case .somethingElse:
            // chidori never puts a link or a folder there, so it isn't chidori's to delete.
            // Following a link could even change the file it leads to.
            throw ThumbnailCacheError.storageFailure
        case .file(_, _, let isEmpty):
            // SQLite would fill an empty file, but its age would then say nothing about
            // which thumbnails are older than the index.
            if isEmpty || access(path, R_OK | W_OK) != 0 {
                try deleteIndex(atPath: path)
            }
        }
        let database: ThumbnailCacheDatabase
        do {
            database = try ThumbnailCacheDatabase(path: path)
        } catch ThumbnailCacheError.damaged {
            try deleteIndex(atPath: path)
            database = try ThumbnailCacheDatabase(path: path)
        }
        guard case .file(let number, let createdAt, _) = try lookUp(path) else {
            throw ThumbnailCacheError.storageFailure
        }
        return OpenIndex(database: database, fileNumber: number, createdAt: createdAt)
    }

    /// Deletes the index and the files that SQLite keeps beside it.
    ///
    /// The index goes first. If chidori ends in between, SQLite ignores what is left of an
    /// index that is gone. `unlink` deletes neither folders nor what a link leads to.
    private static func deleteIndex(atPath path: String) throws {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            guard unlink(path + suffix) == 0 || errno == ENOENT else {
                throw ThumbnailCacheError.storageFailure
            }
        }
    }

    private enum PathContent {
        case nothing
        case file(number: UInt64, createdAt: Date, isEmpty: Bool)
        case somethingElse
    }

    /// Looks at the path itself: `lstat` doesn't follow a link there, as `stat` would.
    private static func lookUp(_ path: String) throws -> PathContent {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT {
                return .nothing
            }
            throw ThumbnailCacheError.storageFailure
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            return .somethingElse
        }
        let created = info.st_birthtimespec
        return .file(
            number: info.st_ino,
            createdAt: Date(
                timeIntervalSince1970: Double(created.tv_sec) + Double(created.tv_nsec) / 1e9
            ),
            isEmpty: info.st_size == 0
        )
    }
}
