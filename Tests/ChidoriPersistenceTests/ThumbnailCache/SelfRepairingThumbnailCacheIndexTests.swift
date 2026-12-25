// Covers features/thumbnails/thumbnail-cache-recovery.feature.
import Foundation
import GRDB
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func entry(_ name: String, fileSize: Int64 = 100) throws -> ThumbnailCacheEntry {
    try ThumbnailCacheEntry(
        key: try ThumbnailKey.make(
            spec: .current,
            volumeID: 1,
            path: try RelativePath("Library/\(name).jpg"),
            fileSize: 100,
            modifiedAt: 1_000,
            editVersion: 0
        ),
        itemID: 1,
        spec: .current,
        editVersion: 0,
        fileSize: fileSize,
        lastAccess: 10
    )
}

private final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func add() { count.withLock { $0 += 1 } }
}

struct SelfRepairingThumbnailCacheIndexTests {
    private func withFolder(_ body: (URL, URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-thumb-repair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder, folder.appendingPathComponent(SelfRepairingThumbnailCacheIndex.fileName))
    }

    private func damage(_ url: URL) throws {
        let size = try Data(contentsOf: url).count
        let file = try FileHandle(forWritingTo: url)
        try file.write(contentsOf: Data(repeating: 0x5A, count: size))
        try file.close()
    }

    private func fileNumber(of url: URL) throws -> Int {
        try #require(
            FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int)
    }

    @Test func aHealthyIndexIsKept() throws {
        try withFolder { folder, _ in
            let replacements = Counter()
            let saved = try entry("a")
            try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in replacements.add() }
                .upsert(saved)
            let index = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in replacements.add() }
            #expect(try index.entry(for: saved.key) == saved)
            #expect(replacements.value == 0)
        }
    }

    /// What was being saved isn't lost, and later damage isn't repaired again.
    @Test func damageIsRepairedOnceAndTheCallIsRepeated() throws {
        try withFolder { folder, url in
            let replacements = Counter()
            let index = try SelfRepairingThumbnailCacheIndex(directory: folder) { index in
                replacements.add()
                // Whoever looks for uncounted files now must find what was being saved.
                #expect((try? index.totalBytes()) == 100)
            }
            try index.upsert(try entry("old"))
            let old = index.current.database
            try damage(url)
            let new = try entry("new")
            try index.upsert(new)
            // Closed, or it could still change files beside the new index.
            #expect(throws: ThumbnailCacheError.storageFailure) { try old.totalBytes() }
            #expect(try index.oldestEntries(limit: 10) == [new])
            #expect(try index.totalBytes() == 100)
            #expect(replacements.value == 1)

            try damage(url)
            let number = try fileNumber(of: url)
            #expect(throws: ThumbnailCacheError.damaged) { try index.upsert(new) }
            #expect(throws: ThumbnailCacheError.damaged) { try index.totalBytes() }
            #expect(try fileNumber(of: url) == number)
            #expect(replacements.value == 1)
        }
    }

    /// Nothing can be removed anymore if the stored total is lost or too small.
    @Test(arguments: [
        "DELETE FROM thumbnail_cache_total",
        "UPDATE thumbnail_cache_total SET total_bytes = 1",
        "DROP TABLE thumbnail_cache",
    ])
    func wrongContentsAreDamageToo(_ sql: String) throws {
        try withFolder { folder, url in
            let replacements = Counter()
            let index = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in replacements.add() }
            let saved = try entry("a")
            try index.upsert(saved)
            try DatabaseQueue(path: url.path).write { try $0.execute(sql: sql) }
            try index.remove(keys: [saved.key])
            #expect(try index.totalBytes() == 0)
            #expect(replacements.value == 1)
        }
    }

    /// Otherwise, two copies of the app could go on deleting each other's index.
    @Test func theNewIndexOfAnotherCopyOfTheAppIsKept() throws {
        try withFolder { folder, url in
            let first = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in }
            let second = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in }
            try damage(url)
            let a = try entry("a"), b = try entry("b")
            try first.upsert(a)
            let number = try fileNumber(of: url)
            try second.upsert(b)
            #expect(try fileNumber(of: url) == number)
            #expect(try first.totalBytes() == 200)
            #expect(try second.entry(for: a.key) == a)
        }
    }

    @Test func anIndexThatIsDeletedWhileOpenIsMadeAgain() throws {
        try withFolder { folder, url in
            let index = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in }
            try FileManager.default.removeItem(at: url)
            let saved = try entry("a")
            try index.upsert(saved)
            #expect(try ThumbnailCacheDatabase(path: url.path).entry(for: saved.key) == saved)
        }
    }

    /// Programs that free disk space delete the whole folder. SQLite then reports a plain
    /// error of the disk. `ThumbnailService` may have made the folder again already.
    @Test(arguments: [true, false])
    func anIndexWhoseFolderIsDeletedWhileOpenIsMadeAgain(_ isFolderBack: Bool) throws {
        try withFolder { parent, _ in
            let folder = parent.appendingPathComponent("Chidori", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let replacements = Counter()
            let index = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in replacements.add() }
            try index.upsert(try entry("old"))
            try FileManager.default.removeItem(at: folder)
            if isFolderBack {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            let saved = try entry("a")
            try index.upsert(saved)
            #expect(try index.oldestEntries(limit: 10) == [saved])
            #expect(replacements.value == 1)
        }
    }

    /// The folder above may be on a disk that was ejected. A folder made in its place would
    /// be on another disk. Once it is back, the index can still be made again.
    @Test(arguments: [true, false])
    func theFoldersAboveTheCacheAreNeverMade(_ isAnotherCopyFaster: Bool) throws {
        try withFolder { root, _ in
            let parent = root.appendingPathComponent("Caches", isDirectory: true)
            let folder = parent.appendingPathComponent("Chidori", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let index = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in }
            try FileManager.default.removeItem(at: parent)
            let saved = try entry("a")
            #expect(throws: ThumbnailCacheError.storageFailure) { try index.upsert(saved) }
            #expect(!FileManager.default.fileExists(atPath: parent.path))

            try FileManager.default.createDirectory(
                at: isAnotherCopyFaster ? folder : parent, withIntermediateDirectories: true)
            let other = try entry("other")
            if isAnotherCopyFaster {
                try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in }.upsert(other)
            }
            try index.upsert(saved)
            #expect(try index.entry(for: saved.key) == saved)
            // The index of the other copy is used, not replaced.
            #expect(try index.entry(for: other.key) == (isAnotherCopyFaster ? other : nil))
        }
    }

    /// For example, a file that can't be deleted, or a full disk.
    @Test func anotherFailureReplacesNothingWhileTheIndexIsThere() throws {
        try withFolder { folder, url in
            let index = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in
                Issue.record("replaced a good index")
            }
            let saved = try entry("a")
            try index.upsert(saved)
            let number = try fileNumber(of: url)
            #expect(throws: ThumbnailCacheError.storageFailure) {
                try index.remove(keys: [saved.key]) { _ in throw ThumbnailCacheError.storageFailure }
            }
            #expect(try fileNumber(of: url) == number)
            #expect(try index.entry(for: saved.key) == saved)
        }
    }

    /// Whoever locks the index can still use it.
    @Test func aLockedIndexIsNotDamaged() throws {
        try withFolder { folder, url in
            let index = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in
                Issue.record("replaced a locked index")
            }
            let number = try fileNumber(of: url)
            let other = try DatabaseQueue(path: url.path)
            try other.inTransaction(.exclusive) { _ in
                #expect(throws: ThumbnailCacheError.storageFailure) { try index.totalBytes() }
                #expect(throws: ThumbnailCacheError.storageFailure) {
                    try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in }
                }
                return .commit
            }
            #expect(try fileNumber(of: url) == number)
            #expect(try index.totalBytes() == 0)
        }
    }

    /// A catalog in the same folder has another name, so it can't be mistaken for the index.
    @Test func onlyTheIndexAndItsOwnFilesAreDeleted() throws {
        try withFolder { folder, url in
            let others = ["catalog.sqlite", "catalog.sqlite-wal", "thumbnail-cache.sqlite.txt"]
            for name in others {
                try Data(name.utf8).write(to: folder.appendingPathComponent(name))
            }
            let bad = Data(repeating: 0x5A, count: 5_000)
            for suffix in ["", "-journal", "-wal", "-shm"] {
                try bad.write(to: URL(fileURLWithPath: url.path + suffix))
            }
            let index = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in }
            try index.upsert(try entry("a"))
            for name in others {
                #expect(try Data(contentsOf: folder.appendingPathComponent(name)) == Data(name.utf8))
            }
            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path))
                == Set(others + [SelfRepairingThumbnailCacheIndex.fileName]))
        }
    }

    @Test(arguments: [true, false])
    func aLinkOrAFolderInItsPlaceIsLeftAlone(_ isLink: Bool) throws {
        try withFolder { folder, url in
            let target = folder.appendingPathComponent("other.sqlite")
            try Data().write(to: target)
            if isLink {
                try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
            } else {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
            #expect(throws: ThumbnailCacheError.storageFailure) {
                try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in }
            }
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(try Data(contentsOf: target).isEmpty)
        }
    }

    @Test func onlyFilesWithoutAnEntryAreUncounted() throws {
        try withFolder { folder, _ in
            let index = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in }
            let counted = try entry("counted"), uncounted = try entry("uncounted")
            try index.upsert(counted)
            var deleted: [ThumbnailKey] = []
            try index.deleteUncountedFiles(of: [counted.key, uncounted.key]) { deleted.append($0) }
            #expect(deleted == [uncounted.key])
        }
    }

    @Test func anIndexRemembersThatItsFilesWereChecked() throws {
        try withFolder { folder, url in
            let database = try ThumbnailCacheDatabase(path: url.path)
            #expect(try !database.hasOnlyCountedFiles())
            try database.setHasOnlyCountedFiles()
            #expect(try ThumbnailCacheDatabase(path: url.path).hasOnlyCountedFiles())
        }
    }
}
