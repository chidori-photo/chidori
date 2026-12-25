import Foundation
import os
import Synchronization
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence
import ChidoriFileSystem

/// Never log paths here.
private let logger = Logger(subsystem: "photo.chidori", category: "thumbnails")

/// The thumbnail cache as the app found it at its start.
///
/// Nothing about the cache may keep the library from opening, so `open` never fails.
struct OpenedThumbnailCache {
    let fileStore: any ThumbnailFileStore
    let index: any ThumbnailCacheIndex
    /// Nil if the cache can't be used, and thumbnails are shown without one.
    let cleanup: UncountedThumbnailCleanup?

    /// - Parameter directory: The cache's folder. Everything that is deleted is in there, so
    ///   nothing here may look for a folder by itself. Nil if there is none.
    static func open(in directory: URL?) -> OpenedThumbnailCache {
        do {
            guard let directory else {
                throw ThumbnailCacheError.storageFailure
            }
            let thumbnails = directory.appendingPathComponent("thumbs", isDirectory: true)
            try FileManager.default.createDirectory(at: thumbnails, withIntermediateDirectories: true)
            guard FileManager.default.isWritableFile(atPath: directory.path),
                  FileManager.default.isWritableFile(atPath: thumbnails.path) else {
                throw ThumbnailCacheError.storageFailure
            }
            let fileStore = LocalThumbnailFileStore(rootURL: directory)
            let cleanup = UncountedThumbnailCleanup(fileStore: fileStore)
            let index = try SelfRepairingThumbnailCacheIndex(directory: directory) { index in
                logger.error("Replaced a damaged thumbnail index")
                cleanup.start(for: index)
            }
            cleanup.start(for: index)
            return OpenedThumbnailCache(fileStore: fileStore, index: index, cleanup: cleanup)
        } catch {
            // The error of a file operation can contain a path, so it isn't marked public.
            logger.error("Showing thumbnails without a cache: \(error)")
            return OpenedThumbnailCache(
                fileStore: NoThumbnailCache(), index: NoThumbnailCache(), cleanup: nil)
        }
    }
}

/// Deletes thumbnail files that the index doesn't know, in the background.
///
/// The limit of the cache counts only what is in the index. A new index is empty, so files
/// from before would stay on the disk for good. Those that are shown again before their turn
/// get an entry from `ThumbnailService` and stay.
final class UncountedThumbnailCleanup: Sendable {
    private let fileStore: LocalThumbnailFileStore
    private let task = Mutex<Task<Void, Never>?>(nil)

    init(fileStore: LocalThumbnailFileStore) {
        self.fileStore = fileStore
    }

    /// Starts over, because what ran before may have looked into an index that is gone.
    func start(for index: SelfRepairingThumbnailCacheIndex) {
        let fileStore = self.fileStore
        task.withLock { task in
            task?.cancel()
            task = Task.detached(priority: .utility) {
                do {
                    try Self.run(index: index, fileStore: fileStore)
                } catch is CancellationError {
                    // The next run does it.
                } catch {
                    // The index still says that this isn't done, so the next start tries again.
                    logger.error("Failed looking for uncounted thumbnails: \(error, privacy: .public)")
                }
            }
        }
    }

    /// Only tests need this.
    func waitUntilDone() async {
        while let running = task.withLock({ $0 }) {
            await running.value
            if task.withLock({ $0 }) == running {
                return
            }
        }
    }

    private static func run(
        index: SelfRepairingThumbnailCacheIndex,
        fileStore: LocalThumbnailFileStore
    ) throws {
        let (database, createdAt) = index.current
        guard try !database.hasOnlyCountedFiles() else {
            return
        }
        // A thumbnail that is being saved right now has no entry yet, but is newer.
        try fileStore.forEachFolderOfKeys(savedBefore: createdAt) { keys, deleteFile in
            try Task.checkCancellation()
            try index.deleteUncountedFiles(of: keys) { key in
                do {
                    try deleteFile(key)
                } catch {
                    // One file that can't be deleted must not keep the others.
                    logger.error("Failed deleting uncounted thumbnail \(key.hex, privacy: .public)")
                }
            }
        }
        try Task.checkCancellation()
        // `database`, not `index`: a replacement that came just now needs a run of its own.
        try database.setHasOnlyCountedFiles()
    }
}

/// Stands in for a cache that can't be used: it keeps nothing and never fails.
private struct NoThumbnailCache: ThumbnailFileStore, ThumbnailCacheIndex {
    func readThumbnail(for key: ThumbnailKey) -> Data? { nil }
    func writeThumbnail(_ data: Data, for key: ThumbnailKey) {}
    func removeThumbnail(for key: ThumbnailKey) {}
    func entry(for key: ThumbnailKey) -> ThumbnailCacheEntry? { nil }
    func upsert(_ entry: ThumbnailCacheEntry) {}
    func touch(keys: [ThumbnailKey], at timestamp: Int64) {}
    func oldestEntries(limit: Int) -> [ThumbnailCacheEntry] { [] }
    func totalBytes() -> Int64 { 0 }
    func remove(keys: [ThumbnailKey], deletingFile deleteFile: (ThumbnailKey) throws -> Void) {}
}

extension AppModel {
    /// Why thumbnails aren't kept, for the settings. Nil while the cache works.
    ///
    /// The start tells whether the folder can be used. An index that gets damaged later, and
    /// again after it was replaced, is noticed when the settings read the space used.
    var thumbnailCacheProblem: String? {
        guard case .ready(let environment) = phase,
              !environment.keepsThumbnails || thumbnailSpace == .unreadable else {
            return nil
        }
        return "chidori can't use its cache folder, so it makes thumbnails again each time. "
            + "Check disk space and the permissions of ~/Library/Caches, then reopen chidori."
    }
}
