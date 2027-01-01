// Covers features/thumbnails/thumbnail-cache-recovery.feature.
import Foundation
import SQLite3
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// A catalog and a thumbnail cache in temporary folders beside each other.
private struct Folders {
    let root: URL
    var catalog: URL { root.appendingPathComponent("Chidori/catalog.sqlite") }
    var cache: URL { root.appendingPathComponent("Cache/Chidori", isDirectory: true) }
    var index: URL { AppCacheLocation.cacheIndexURL(in: cache) }

    init() throws {
        root = try makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    }

    func open(
        generator: FakeThumbnailGenerator = FakeThumbnailGenerator(),
        budget: ThumbnailCacheBudget? = nil
    ) throws -> AppEnvironment {
        try makeTestEnvironment(
            databaseURL: catalog,
            // The files of `request`. A thumbnail is kept only if its file is still the same.
            fileSystem: FakeFileSystem(["/Volumes/Test/Library": (1...50).map {
                FileEntry(name: "\($0).jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
            }]),
            thumbnailGenerator: generator,
            thumbnailCacheDirectoryURL: cache,
            thumbnailBudget: budget
        )
    }

    /// The thumbnail files that are really on the disk.
    func thumbnailFiles() -> Set<String> {
        let all = FileManager.default.enumerator(atPath: cache.appendingPathComponent("thumbs").path)
        return Set((all?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".jpg") })
    }

    func delete() {
        chmod(cache.path, 0o700)
        chmod(cache.appendingPathComponent("thumbs").path, 0o700)
        try? FileManager.default.removeItem(at: root)
    }
}

private func request(_ number: Int) throws -> ThumbnailRequest {
    try ThumbnailRequest(
        itemID: Int64(number),
        kind: .photo,
        absolutePath: "/Volumes/Test/Library/\(number).jpg",
        mountPath: "/Volumes/Test",
        volumeID: 1,
        relativePath: try RelativePath("Library/\(number).jpg"),
        fileSize: 100,
        modifiedAt: 1_000,
        editVersion: 0
    )
}

private func fileNumber(of url: URL) throws -> Int {
    try #require(
        FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int)
}

/// Overwrites the whole file in place, as a failing disk could.
private func damage(_ url: URL) throws {
    let size = try Data(contentsOf: url).count
    let file = try FileHandle(forWritingTo: url)
    try file.write(contentsOf: Data(repeating: 0x5A, count: size))
    try file.close()
}

private func execute(_ sql: String, on url: URL) throws {
    var database: OpaquePointer?
    try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
    defer { sqlite3_close(database) }
    try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
}

private func number(_ sql: String, in url: URL) throws -> Int {
    var database: OpaquePointer?
    try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
    defer { sqlite3_close(database) }
    var statement: OpaquePointer?
    try #require(sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK)
    defer { sqlite3_finalize(statement) }
    try #require(sqlite3_step(statement) == SQLITE_ROW)
    return Int(sqlite3_column_int64(statement, 0))
}

/// Names only the folders that the test chose, and none for caches if that is nil.
private final class ChosenFoldersFileManager: FileManager, @unchecked Sendable {
    let support: URL
    let caches: URL?

    init(support: URL, caches: URL?) {
        self.support = support
        self.caches = caches
        super.init()
    }

    override func urls(
        for directory: FileManager.SearchPathDirectory, in domainMask: FileManager.SearchPathDomainMask
    ) -> [URL] {
        switch directory {
        case .applicationSupportDirectory: [support]
        case .cachesDirectory: caches.map { [$0] } ?? []
        default: []
        }
    }
}

/// Whether new thumbnails appear and are kept.
private func expectWorkingCache(
    _ environment: AppEnvironment,
    _ number: Int = 1,
    sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    let service = environment.thumbnailService
    _ = try await service.requestThumbnail(for: request(number))
    let again = try await service.requestThumbnail(for: request(number))
    #expect(again.cacheHit, sourceLocation: sourceLocation)
}

struct ThumbnailCacheRecoveryTests {
    enum BadIndex: CaseIterable {
        case notADatabase, damaged, empty, unreadable, fromANewerVersion, withoutItsTables
    }

    @Test(arguments: BadIndex.allCases)
    func aBadIndexIsReplacedWhenTheAppOpens(_ bad: BadIndex) async throws {
        let folders = try Folders()
        defer { folders.delete() }
        do {
            let environment = try folders.open()
            try addLibraryRoot(to: environment)
            try await expectWorkingCache(environment, 7)
            await environment.thumbnailCleanup?.waitUntilDone()
        }
        let catalog = try fileNumber(of: folders.catalog)
        switch bad {
        case .notADatabase: try Data("not a database".utf8).write(to: folders.index)
        case .damaged: try damage(folders.index)
        case .empty: try Data().write(to: folders.index)
        case .unreadable: chmod(folders.index.path, 0)
        case .fromANewerVersion:
            try execute("INSERT INTO grdb_migrations VALUES ('thumbnail_cache_v99')", on: folders.index)
        case .withoutItsTables:
            try execute(
                "DROP TABLE thumbnail_cache; DROP TABLE thumbnail_cache_total", on: folders.index)
        }

        let environment = try folders.open()

        #expect(environment.keepsThumbnails)
        try await expectWorkingCache(environment)
        await environment.thumbnailCleanup?.waitUntilDone()
        // The old thumbnail isn't counted anymore, so it is gone too.
        #expect(folders.thumbnailFiles().count == 1)
        #expect(try environment.catalogStore.rootFolder() != nil)
        #expect(try fileNumber(of: folders.catalog) == catalog)
    }

    @Test func damageThatIsFoundLaterIsRepairedOnce() async throws {
        let folders = try Folders()
        defer { folders.delete() }
        let environment = try folders.open()
        await environment.thumbnailCleanup?.waitUntilDone()
        try await expectWorkingCache(environment, 1)
        let first = try fileNumber(of: folders.index)

        try damage(folders.index)
        try await expectWorkingCache(environment, 2)
        let second = try fileNumber(of: folders.index)
        #expect(second != first)
        await environment.thumbnailCleanup?.waitUntilDone()
        #expect(folders.thumbnailFiles().count == 1)

        try damage(folders.index)
        for number in 3...5 {
            let result = try await environment.thumbnailService.requestThumbnail(for: request(number))
            #expect(!result.data.isEmpty)
        }
        #expect(try fileNumber(of: folders.index) == second)
        #expect(folders.thumbnailFiles().count == 1)
    }

    @Test func deletingTheWholeCacheWhileTheAppRunsOnlyEmptiesIt() async throws {
        let folders = try Folders()
        defer { folders.delete() }
        let environment = try folders.open()
        await environment.thumbnailCleanup?.waitUntilDone()
        try await expectWorkingCache(environment, 1)

        try FileManager.default.removeItem(at: folders.cache)

        // The first one was cached, the second one wasn't.
        for number in 1...2 {
            try await expectWorkingCache(environment, number)
        }
        await environment.thumbnailCleanup?.waitUntilDone()
        #expect(folders.thumbnailFiles().count == 2)
    }

    @Test func oldThumbnailsWithoutAnIndexDontStayOnTheDisk() async throws {
        let folders = try Folders()
        defer { folders.delete() }
        let files = FileManager.default
        do {
            let environment = try folders.open()
            for number in 1...20 {
                _ = try await environment.thumbnailService.requestThumbnail(for: request(number))
            }
            await environment.thumbnailCleanup?.waitUntilDone()
        }
        #expect(folders.thumbnailFiles().count == 20)
        try files.removeItem(at: folders.index)
        let foreign = folders.cache.appendingPathComponent("thumbs/notes.txt")
        try Data("mine".utf8).write(to: foreign)

        // Seven bytes each, so there is room for ten.
        let environment = try folders.open(
            budget: try ThumbnailCacheBudget(highWaterBytes: 70, lowWaterBytes: 35))
        await environment.thumbnailCleanup?.waitUntilDone()

        #expect(folders.thumbnailFiles().isEmpty)
        #expect(files.fileExists(atPath: foreign.path))
        for number in 1...20 {
            _ = try await environment.thumbnailService.requestThumbnail(for: request(number))
        }
        #expect((1...10).contains(folders.thumbnailFiles().count))
    }

    @Test func aCleanupThatDidNotFinishGoesOnAtTheNextStart() async throws {
        let folders = try Folders()
        defer { folders.delete() }
        do {
            let environment = try folders.open()
            _ = try await environment.thumbnailService.requestThumbnail(for: request(1))
            await environment.thumbnailCleanup?.waitUntilDone()
        }
        // As if chidori had ended after making the new index: it is there, but nobody has
        // looked at the files yet.
        try execute("DELETE FROM thumbnail_cache; PRAGMA user_version = 0", on: folders.index)
        let index = try fileNumber(of: folders.index)
        // Its file is older than the index.
        let file = try #require(folders.thumbnailFiles().first)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_000)],
            ofItemAtPath: folders.cache.appendingPathComponent("thumbs/\(file)").path
        )

        let environment = try folders.open()
        await environment.thumbnailCleanup?.waitUntilDone()

        #expect(folders.thumbnailFiles().isEmpty)
        #expect(try fileNumber(of: folders.index) == index)
        // Looking through a million files at every start would be a waste.
        #expect(try number("PRAGMA user_version", in: folders.index) == 1)
    }

    @Test func aFileThatCannotBeDeletedDoesNotKeepTheOthers() async throws {
        let folders = try Folders()
        defer { folders.delete() }
        do {
            let environment = try folders.open()
            for number in 1...20 {
                _ = try await environment.thumbnailService.requestThumbnail(for: request(number))
            }
            await environment.thumbnailCleanup?.waitUntilDone()
        }
        try FileManager.default.removeItem(at: folders.index)
        // The cleanup goes through the folders in this order.
        let first = try #require(folders.thumbnailFiles().sorted().first)
        let folder = folders.cache.appendingPathComponent("thumbs/\(first)").deletingLastPathComponent()
        chmod(folder.path, 0o500)
        defer { chmod(folder.path, 0o700) }

        let environment = try folders.open()
        await environment.thumbnailCleanup?.waitUntilDone()

        #expect(folders.thumbnailFiles() == [first])
    }

    @MainActor
    @Test func aLockedIndexKeepsNothingFromOpening() async throws {
        let folders = try Folders()
        defer { folders.delete() }
        do {
            let environment = try folders.open()
            try await expectWorkingCache(environment)
            await environment.thumbnailCleanup?.waitUntilDone()
        }
        let index = try fileNumber(of: folders.index)
        var other: OpaquePointer?
        try #require(sqlite3_open(folders.index.path, &other) == SQLITE_OK)
        defer { sqlite3_close(other) }
        try #require(sqlite3_exec(other, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)

        try await expectNoCacheButThumbnails(folders)

        #expect(try fileNumber(of: folders.index) == index)
        #expect(folders.thumbnailFiles().count == 1)
    }

    @MainActor
    @Test(arguments: ["", "thumbs"])
    func anUnwritableCacheFolderKeepsNothingFromOpening(_ folder: String) async throws {
        let folders = try Folders()
        defer { folders.delete() }
        do {
            let environment = try folders.open()
            try await expectWorkingCache(environment)
            await environment.thumbnailCleanup?.waitUntilDone()
        }
        try damage(folders.index)
        let index = try fileNumber(of: folders.index)
        chmod(folders.cache.appendingPathComponent(folder).path, 0o500)

        try await expectNoCacheButThumbnails(folders)

        #expect(try fileNumber(of: folders.index) == index)
        #expect(folders.thumbnailFiles().count == 1)
    }

    @MainActor
    @Test func aCacheFolderThatCannotBeMadeKeepsNothingFromOpening() async throws {
        let folders = try Folders()
        defer { folders.delete() }
        try FileManager.default.removeItem(at: folders.cache)
        try Data("x".utf8).write(to: folders.cache)

        try await expectNoCacheButThumbnails(folders)
    }

    /// The one way in which the paths of the two databases could still be mixed up.
    @MainActor
    @Test func anIndexThatLinksToTheCatalogLeavesTheCatalogAlone() async throws {
        let folders = try Folders()
        defer { folders.delete() }
        do {
            let environment = try folders.open()
            try addLibraryRoot(to: environment)
            await environment.thumbnailCleanup?.waitUntilDone()
        }
        try FileManager.default.removeItem(at: folders.index)
        try FileManager.default.createSymbolicLink(
            at: folders.index, withDestinationURL: folders.catalog)
        let catalog = try fileNumber(of: folders.catalog)

        try await expectNoCacheButThumbnails(folders)

        #expect(try fileNumber(of: folders.catalog) == catalog)
        #expect(try folders.open().catalogStore.rootFolder() != nil)
        var database: OpaquePointer?
        try #require(sqlite3_open(folders.catalog.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        #expect(sqlite3_exec(database, "SELECT 1 FROM thumbnail_cache", nil, nil, nil) == SQLITE_ERROR)
    }

    /// chidori deletes files in this folder. If it asked macOS for one by itself, a test
    /// would delete thumbnails from the real cache.
    @Test(arguments: [true, false])
    func onlyTheFolderThatTheCallerNamesIsCleanedUp(_ namesOne: Bool) async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let caches = root.appendingPathComponent("Caches", isDirectory: true)
        let old = caches.appendingPathComponent(
            "Chidori Dev/\(try ThumbnailKey(hex: String(repeating: "a", count: 64)).relativePath)")
        try FileManager.default.createDirectory(
            at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old)

        let environment = try AppEnvironment.openDefault(
            build: .development,
            thumbnailCacheSettingsStore: .ephemeral(),
            backupStores: nil,
            fileManager: ChosenFoldersFileManager(
                support: root.appendingPathComponent("Support", isDirectory: true),
                caches: namesOne ? caches : nil)
        )
        await environment.thumbnailCleanup?.waitUntilDone()

        // Without a folder, there is no cache, rather than one somewhere else.
        #expect(environment.keepsThumbnails == namesOne)
        #expect(FileManager.default.fileExists(atPath: old.path) != namesOne)
    }

    /// Opens the app, and expects thumbnails and a message in the settings.
    @MainActor
    private func expectNoCacheButThumbnails(
        _ folders: Folders,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let environment = try folders.open()
        let model = AppModel(openEnvironment: { environment })
        #expect(model.thumbnailCacheProblem == nil, sourceLocation: sourceLocation)
        await model.start()
        #expect(model.thumbnailCacheProblem != nil, sourceLocation: sourceLocation)
        let result = try await environment.thumbnailService.requestThumbnail(for: request(1))
        #expect(!result.data.isEmpty, sourceLocation: sourceLocation)
        // The limit can still be changed.
        await model.updateThumbnailCacheCap(ThumbnailCacheSettings.minimumCapBytes)
        #expect(model.thumbnailCacheSettingsError == nil, sourceLocation: sourceLocation)
    }
}
