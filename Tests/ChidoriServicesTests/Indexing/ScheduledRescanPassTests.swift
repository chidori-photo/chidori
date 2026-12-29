// Covers scheduled rescans of the whole library in
// features/app/scheduled-rescans.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

private final class RescanPassHasher: ContentHasher, @unchecked Sendable {
    private let lock = NSLock()
    private let fingerprint: ContentFingerprint
    private var paths: [String] = []

    init(fingerprint: ContentFingerprint) {
        self.fingerprint = fingerprint
    }

    var calledPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        lock.lock()
        paths.append(path)
        lock.unlock()
        guard fingerprint.fileSize == size else {
            throw ContentHashingError.fileChanged
        }
        return fingerprint
    }
}

private func lastRescanAt(_ catalog: RescanCatalog) throws -> Int64? {
    try catalog.database.read { db in
        try Int64.fetchOne(
            db,
            sql: "SELECT last_rescan_at FROM volumes WHERE id = ?",
            arguments: [catalog.root.volumeID]
        )
    }
}

@Test(.timeLimit(.minutes(1)))
func scheduledRescanHashesAtMostOnePassAndSavesWhenItRan() async throws {
    // So many files take half a minute on GitHub's Mac, so the test has its own limit.
    #expect(ScheduledRescan().hashingLimit == 50_000)
    let limit = 10
    let catalog = try makeRescanCatalog()
    let fileCount = limit + 1
    var entries: [FileEntry] = []
    entries.reserveCapacity(fileCount)
    var drafts: [MediaItemDraft] = []
    drafts.reserveCapacity(fileCount)
    for index in 0..<fileCount {
        let name = String(format: "photo%05d.jpg", index)
        entries.append(regularEntry(name))
        drafts.append(try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/\(name)"
        ))
    }
    try catalog.database.upsertMediaItems(drafts)

    let fileSystem = TestFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), entries)
    let hasher = RescanPassHasher(fingerprint: try fingerprint("a"))
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: makeRescanDecoder(),
        hasher: hasher,
        batchSize: fileCount
    )

    try await indexer.rescanScheduledFolders(hashingLimit: limit)

    #expect(hasher.calledPaths.count == limit)
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.filter { $0.contentFingerprint != nil }.count == limit)
    #expect(try lastRescanAt(catalog) == 5_000)
}

@Test(.timeLimit(.minutes(1)))
func scheduledRescanCompletesFolderWhoseLastHashExactLimit() async throws {
    let catalog = try makeRescanCatalog()
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(catalog: catalog, path: "Library/2024/a.jpg"),
        try makeRescanDraft(catalog: catalog, path: "Library/2024/b.jpg"),
    ])
    let fileSystem = TestFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("a.jpg"),
        regularEntry("b.jpg"),
    ])
    let hasher = RescanPassHasher(fingerprint: try fingerprint("a"))
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: makeRescanDecoder(),
        hasher: hasher
    )

    try await indexer.rescanScheduledFolders(hashingLimit: 2)

    #expect(hasher.calledPaths.count == 2)
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.allSatisfy { $0.contentFingerprint != nil })
    #expect(try catalog.database.folder(id: catalog.folder.id)?.lastCheckedAt == 5_000)
    #expect(try lastRescanAt(catalog) == 5_000)
}

@Test(.timeLimit(.minutes(1)))
func stoppedScheduledRescanKeepsNewFileHashAndContinuesNextPass() async throws {
    let catalog = try makeRescanCatalog()
    let fileSystem = TestFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("new.jpg"),
        regularEntry("slow.jpg"),
    ])
    let hasher = StalledReads(blocks: { $0.hasSuffix("slow.jpg") })
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: makeRescanDecoder(),
        hasher: hasher,
        // Then `new.jpg` is done once `slow.jpg` is being read.
        reader: NASReader(maxReads: 1)
    )

    let rescan = Task {
        try await indexer.rescanScheduledFolders()
    }
    try await hasher.waitForBlocked(1)
    rescan.cancel()
    hasher.open()
    await #expect(throws: CancellationError.self) { try await rescan.value }

    let afterStop = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(afterStop.map(\.path.displayPath) == ["Library/2024/new.jpg"])
    #expect(afterStop.first?.contentFingerprint != nil)
    #expect(try catalog.database.folder(id: catalog.folder.id)?.indexState == .indexed)

    hasher.letNewReadsPass()
    try await indexer.rescanScheduledFolders()

    #expect(hasher.readPaths.filter { $0.hasSuffix("new.jpg") }.count == 1)
    let afterSecondPass = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(afterSecondPass.count == 2)
    #expect(afterSecondPass.allSatisfy { $0.contentFingerprint != nil && !$0.isProvisional })
}

@Test(.timeLimit(.minutes(1)))
func stoppedScheduledRescanSavesNoTime() async throws {
    let catalog = try makeRescanCatalog()
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(catalog: catalog, path: "Library/2024/a.jpg"),
    ])
    let fileSystem = TestFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [regularEntry("a.jpg"), regularEntry("new.jpg")])
    let hasher = StalledReads()
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: makeRescanDecoder(),
        hasher: hasher
    )

    let rescan = Task {
        try await indexer.rescanScheduledFolders()
    }
    try await hasher.waitForBlocked(1)
    rescan.cancel()
    hasher.open()
    await #expect(throws: CancellationError.self) { try await rescan.value }

    #expect(try catalog.database.folder(id: catalog.folder.id)?.indexState == .indexed)
    #expect(try lastRescanAt(catalog) == nil)
}

// MARK: - Several folders

/// An indexed library with two photos each in `A`, `B` and `C`, which all changed since. `A`
/// was checked longest ago, and nothing has a fingerprint yet.
private struct ThreeFolders {
    let nas = FakeNAS()
    let clock = FakeClock()
    let catalog: TestCatalog
    let indexer: CatalogIndexer
    let hasher: StalledReads

    /// `blocks` chooses by path which hashes block.
    init(blocks: @escaping @Sendable (String) -> Bool = { _ in false }) async throws {
        catalog = try makeCatalog()
        hasher = StalledReads(blocks: blocks)
        indexer = makeIndexer(
            catalog: catalog, fileSystem: nas, decoder: nas.decoder, connection: nas,
            contentHasher: hasher, clock: clock
        )
        for name in ["A", "B", "C"] {
            nas.addFolders("Library/" + name)
            nas.addFile("Library/\(name)/1.jpg")
            nas.addFile("Library/\(name)/2.jpg")
        }
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        changePhotos(at: 2_000)
        try catalog.database.write { db in
            try db.execute(sql: "UPDATE folders SET last_checked_at = id")
        }
    }

    /// Gives all photos this modification time.
    func changePhotos(at time: Int64) {
        for name in ["A", "B", "C"] {
            for number in 1...2 { nas.addFile("Library/\(name)/\(number).jpg", modified: time) }
        }
    }

    func folder(_ name: String) throws -> Folder {
        try #require(try catalog.database.folders().first { $0.displayName == name })
    }

    /// Only an index job may index it then.
    func markNeverIndexed(_ name: String) throws {
        try catalog.database.write { db in
            try db.execute(
                sql: """
                    UPDATE folders SET index_state = 'notIndexed', last_checked_at = NULL
                    WHERE display_name = ?
                    """,
                arguments: [name]
            )
        }
    }

    /// The files that were hashed, such as "A/1.jpg", in order.
    var hashed: [String] { hasher.readPaths.map { String($0.suffix(7)) } }

    var savedTime: Int64? {
        get throws { try catalog.database.lastScheduledRescanAt(volumeID: catalog.root.volumeID) }
    }
}

@Test(.timeLimit(.minutes(1)))
func hashingLimitCountsAllFoldersAndTheRestIsReadLater() async throws {
    let library = try await ThreeFolders()
    var check = ScheduledRescan(hashingLimit: 3)
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(library.hashed == ["A/1.jpg", "A/2.jpg", "B/1.jpg"])
    #expect(try library.savedTime == 5_000)
    // It looked at the others all the same.
    #expect(try ["A", "B", "C"].map { try library.folder($0).lastCheckedAt } == [5_000, 5_000, 5_000])
    let changed = try library.catalog.database.mediaItems(inFolder: library.folder("C").id)
    #expect(changed.map(\.modifiedAt) == [2_000, 2_000])

    library.clock.advance(by: 1_000)
    let listings = library.nas.listings.count
    try await library.indexer.fingerprintWhatIsLeft(after: check, hashingLimit: 3)
    #expect(library.hashed.dropFirst(3) == ["B/2.jpg", "C/1.jpg", "C/2.jpg"])
    #expect(library.nas.listings.count == listings)
    #expect(try library.savedTime == 5_000)
}

@Test(.timeLimit(.minutes(1)))
func finishedRescanSavesItsTimeAndADisconnectedOneDoesNot() async throws {
    let library = try await ThreeFolders()
    library.nas.setAfterListing { if $0 == "Library/B" { library.nas.setConnected(false) } }
    library.nas.remove("Library/B/2.jpg")

    await #expect(throws: IndexingError.self) {
        try await library.indexer.rescanScheduledFolders()
    }
    #expect(library.hashed == ["A/1.jpg", "A/2.jpg"])
    #expect(try library.savedTime == nil)

    library.nas.setAfterListing(nil)
    library.nas.setConnected(true)
    try await library.indexer.rescanScheduledFolders()
    #expect(try library.savedTime == 5_000)
}

/// Something interrupts the rescan while it hashes the first photo in `B`.
@Test(.timeLimit(.minutes(1)))
func interruptedRescanContinuesWithinItsHashingLimit() async throws {
    let library = try await ThreeFolders { $0.hasSuffix("B/1.jpg") }
    defer { library.hasher.open() }
    // `Gone` is looked up once, and `Bad` fails once. Neither is tried again.
    library.nas.addFolders("Library/Gone", "Library/Bad")
    _ = try queueEverything(library.catalog)
    _ = try await library.indexer.runNextJob()
    library.changePhotos(at: 3_000)
    try library.catalog.database.write { db in
        try db.execute(sql: "UPDATE folders SET last_checked_at = id")
    }
    library.nas.remove("Library/Gone")
    _ = try library.catalog.database.markFolderMissing(folderID: library.folder("Gone").id)
    library.nas.failListing(of: "Library/Bad", .permissionDenied)
    // `Bad` comes first.
    try library.catalog.database.write { db in
        try db.execute(sql: "UPDATE folders SET last_checked_at = 0 WHERE display_name = 'Bad'")
    }
    let listings = library.nas.listings.count
    let lookups = library.nas.lookups.count

    let interrupted = Task {
        var rescan = ScheduledRescan(hashingLimit: 5)
        await #expect(throws: CancellationError.self) {
            try await library.indexer.rescanScheduledFolders(&rescan)
        }
        return rescan
    }
    try await library.hasher.waitForBlocked(1)
    interrupted.cancel()
    var rescan = await interrupted.value
    #expect(try library.savedTime == nil)
    library.hasher.open()
    try await library.indexer.rescanScheduledFolders(&rescan)

    // The attempt that was cut off counts too.
    #expect(library.hashed == ["A/1.jpg", "A/2.jpg", "B/1.jpg", "B/1.jpg", "B/2.jpg"])
    #expect(library.nas.listings.dropFirst(listings) == [
        "Library/Bad", "Library", "Library/A", "Library/B", "Library/B", "Library/C",
    ])
    #expect(library.nas.lookups.dropFirst(lookups) == ["Library/Gone"])
    #expect(try library.savedTime == 5_000)
}

@Test(.timeLimit(.minutes(1)))
func rescanTellsWhatItChangedAlsoWhenInterrupted() async throws {
    let library = try await ThreeFolders { $0.hasSuffix("B/new.jpg") }
    defer { library.hasher.open() }

    try await library.indexer.rescanScheduledFolders()
    var unchanged = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&unchanged)
    #expect(unchanged.changes.isEmpty)

    library.nas.addFile("Library/A/new.jpg")
    library.nas.addFolders("Library/B/New")
    library.nas.addFile("Library/B/new.jpg")
    let interrupted = Task {
        var rescan = ScheduledRescan()
        try? await library.indexer.rescanScheduledFolders(&rescan)
        return rescan
    }
    try await library.hasher.waitForBlocked(1)
    interrupted.cancel()
    var rescan = await interrupted.value
    let found = rescan.takeChanges()
    #expect(found.hasFolderChanges)
    #expect(try found.itemFolderIDs == [library.folder("A").id, library.folder("B").id])
    #expect(rescan.changes.isEmpty)
}

@Test(.timeLimit(.minutes(1)))
func rescanTellsWhenFoldersChangeTheirState() async throws {
    let library = try await ThreeFolders()
    let a = try library.folder("A")
    let b = try library.folder("B")

    library.nas.failListing(of: "Library/A", .permissionDenied)
    var failing = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&failing)
    #expect(try library.folder("A").indexState == .stale)
    #expect(failing.changes.hasFolderChanges)

    library.nas.failListing(of: "Library/A", nil)
    var recovering = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&recovering)
    #expect(try library.catalog.database.folder(id: a.id)?.indexState == .indexed)
    #expect(recovering.changes.hasFolderChanges)

    // `B` was never indexed, so it is only found again and not rescanned.
    _ = try library.catalog.database.markFolderMissing(folderID: b.id)
    try library.markNeverIndexed("B")
    var returning = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&returning)
    #expect(try library.catalog.database.folder(id: b.id)?.isMissing == false)
    #expect(returning.changes.hasFolderChanges)
}

/// `C` is deleted.
@Test(.timeLimit(.minutes(1)), arguments: [true, false])
func rescanTellsWhenAFolderIsGone(isParentIndexed: Bool) async throws {
    let library = try await ThreeFolders()
    library.nas.remove("Library/C")
    if !isParentIndexed {
        try library.markNeverIndexed("Library")
    }

    var rescan = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&rescan)

    #expect(rescan.changes.hasFolderChanges)
    #expect(try library.folder("C").isMissing)
}

/// `B` was there in two spellings. Now one is left, or neither is listed although
/// looking it up fails.
@Test(.timeLimit(.minutes(1)), arguments: [true, false])
func rescanTellsWhenASecondSpellingIsGone(isListed: Bool) async throws {
    let library = try await ThreeFolders()
    try library.catalog.database.write { db in
        try db.execute(sql: "UPDATE folders SET other_name = 'b' WHERE display_name = 'B'")
    }
    if !isListed {
        library.nas.remove("Library/B")
        library.nas.failLookup(of: "Library/B", .permissionDenied)
        try library.markNeverIndexed("B")
    }

    var rescan = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&rescan)

    #expect(rescan.changes.hasFolderChanges)
    #expect(try library.folder("B").otherName == nil)
    #expect(try !library.folder("B").isMissing)
}
