// Covers move and rename matching in features/indexing/folder-rescan.feature
// and features/indexing/missing-files-and-folders.feature.
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private struct MoveLibrary {
    let nas = FakeNAS()
    let clock = AdjustableClock()
    let catalog: TestCatalog
    let indexer: CatalogIndexer

    init() throws {
        catalog = try makeCatalog()
        indexer = makeIndexer(
            catalog: catalog,
            fileSystem: nas,
            decoder: nas,
            connection: nas,
            contentHasher: nas,
            clock: clock,
            reader: NASReader(maxReads: 1)
        )
        nas.addFolders("Library/Other")
        nas.addFile("Library/Other/known.jpg")
    }

    func indexEverything() async throws {
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
    }

    func rescanAll() async throws {
        try await indexer.rescanScheduledFolders()
    }

    func rescan(_ path: String, policy: RescanPolicy = .scheduled) async throws -> RescanReport {
        let folder = try folder(path)
        return try await indexer.rescanFolder(folder.id, policy: policy)
    }

    func rescanWithLimit(_ limit: Int) async throws {
        let limited = makeIndexer(
            catalog: catalog,
            fileSystem: nas,
            decoder: nas,
            connection: nas,
            contentHasher: nas,
            clock: clock,
            reader: NASReader(maxReads: 1),
            rescanHashingLimit: limit
        )
        try await limited.rescanScheduledFolders()
    }

    func folder(_ path: String) throws -> Folder {
        try #require(try catalog.database.folders().first { $0.path.displayPath == path })
    }

    func allItems() throws -> [MediaItem] {
        try catalog.database.folders().flatMap { try catalog.database.mediaItems(inFolder: $0.id) }
    }

    func items(_ path: String) throws -> [MediaItem] {
        try allItems().filter { $0.path.displayPath == path }
    }

    func item(_ path: String) throws -> MediaItem {
        let found = try items(path)
        #expect(found.count == 1)
        return try #require(found.first)
    }

    func label(_ path: String, _ label: Label = .red) throws {
        _ = try catalog.database.setMediaItemColorLabel(itemID: try item(path).id, label: label)
    }

    func presentPaths(_ folderPath: String) throws -> [String] {
        try catalog.database.folders()
            .filter { $0.path.displayPath == folderPath }
            .flatMap { try catalog.database.mediaItems(inFolder: $0.id) }
            .filter { !$0.isMissing }
            .map { String($0.path.displayPath.dropFirst(folderPath.count + 1)) }
            .sorted()
    }

    func missingPaths() throws -> [String] {
        try allItems().filter(\.isMissing).map(\.path.displayPath).sorted()
    }
}

@Test(arguments: [true, false])
func movedFileKeepsIdentityWhicheverFolderIsRescannedFirst(sourceFirst: Bool) async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Src", "Library/Dst")
    nas.addFile("Library/Src/a.jpg", content: "a")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/a.jpg")
    let original = try library.item("Library/Src/a.jpg")

    nas.move("Library/Src/a.jpg", to: "Library/Dst/a.jpg")
    if sourceFirst {
        _ = try await library.rescan("Library/Src")
        _ = try await library.rescan("Library/Dst")
    } else {
        _ = try await library.rescan("Library/Dst")
        _ = try await library.rescan("Library/Src")
    }

    let moved = try library.item("Library/Dst/a.jpg")
    #expect(moved.id == original.id)
    #expect(moved.colorLabel == .red)
    #expect(moved.dateAdded == original.dateAdded)
    #expect(!moved.isMissing)
    #expect(!moved.isProvisional)
    #expect(try library.items("Library/Src/a.jpg").isEmpty)
}

@Test func fileMovedIntoFolderIndexedLaterKeepsIdentity() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Src")
    nas.addFile("Library/Src/a.jpg", content: "a")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/a.jpg")
    let original = try library.item("Library/Src/a.jpg")
    library.clock.advance(by: 1_000)

    nas.addFolders("Library/Later")
    nas.move("Library/Src/a.jpg", to: "Library/Later/a.jpg")
    try await library.rescanAll()
    #expect(try library.folder("Library/Later").indexState == .notIndexed)
    #expect(try library.item("Library/Src/a.jpg").isMissing)

    try await library.indexEverything()
    try await library.rescanAll()

    let moved = try library.item("Library/Later/a.jpg")
    #expect(moved.id == original.id)
    #expect(moved.colorLabel == .red)
    #expect(moved.dateAdded == original.dateAdded)
    #expect(!moved.isMissing)
    #expect(!moved.isProvisional)
    #expect(try library.missingPaths().isEmpty)
}

@Test func ambiguousCrossFolderMoveIsNeverMatched() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Src", "Library/Dst")
    nas.addFile("Library/Src/a.jpg", content: "a")
    nas.addFile("Library/Src/b.jpg", content: "a")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/a.jpg", .red)
    try library.label("Library/Src/b.jpg", .blue)
    let originals = try [library.item("Library/Src/a.jpg"), library.item("Library/Src/b.jpg")]
    let originalIDs = Set(originals.map(\.id))

    nas.move("Library/Src/a.jpg", to: "Library/Dst/a.jpg")
    nas.move("Library/Src/b.jpg", to: "Library/Dst/b.jpg")
    try await library.rescanAll()

    let missing = try library.allItems().filter(\.isMissing)
    #expect(Set(missing.map(\.id)) == originalIDs)
    #expect(missing.allSatisfy { !$0.isProvisional })
    let present = try library.allItems().filter { !$0.isMissing }
    let newInDst = present.filter { $0.path.displayPath.hasPrefix("Library/Dst/") }
    #expect(newInDst.count == 2)
    #expect(newInDst.allSatisfy { !originalIDs.contains($0.id) })
    #expect(newInDst.allSatisfy { !$0.isProvisional })
}

@Test(arguments: [true, false])
func inboxRefillKeepsLabelsWithOldPhotos(inboxFirst: Bool) async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Inbox", "Library/Archive")
    nas.addFile("Library/Inbox/IMG_0001.JPG", content: "a")
    nas.setCaptureDate(100, of: "Library/Inbox/IMG_0001.JPG")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Inbox/IMG_0001.JPG", .red)
    let old = try library.item("Library/Inbox/IMG_0001.JPG")

    nas.move("Library/Inbox/IMG_0001.JPG", to: "Library/Archive/IMG_0001.JPG")
    nas.addFile("Library/Inbox/IMG_0001.JPG", size: 150, modified: 2_000, content: "b")
    nas.setCaptureDate(200, of: "Library/Inbox/IMG_0001.JPG")
    if inboxFirst {
        _ = try await library.rescan("Library/Inbox")
        _ = try await library.rescan("Library/Archive")
    } else {
        _ = try await library.rescan("Library/Archive")
        _ = try await library.rescan("Library/Inbox")
    }

    let archived = try library.item("Library/Archive/IMG_0001.JPG")
    #expect(archived.id == old.id)
    #expect(archived.colorLabel == .red)
    #expect(archived.dateAdded == old.dateAdded)
    #expect(!archived.isMissing)
    let replacement = try library.item("Library/Inbox/IMG_0001.JPG")
    #expect(replacement.id != old.id)
    #expect(replacement.colorLabel == nil)
    #expect(!replacement.isMissing)
}

@Test func newItemWithOwnLabelIsNotDiscardedAndUnlabeledNewItemGivesLabelToMissing() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Src", "Library/Dst")
    nas.addFile("Library/Src/a.jpg", content: "a")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/a.jpg", .blue)
    let old = try library.item("Library/Src/a.jpg")

    nas.move("Library/Src/a.jpg", to: "Library/Dst/a.jpg")
    _ = try await library.rescan("Library/Dst", policy: .folderOpen)
    try library.label("Library/Dst/a.jpg", .red)
    _ = try await library.rescan("Library/Dst", policy: .scheduled)

    let dst = try library.item("Library/Dst/a.jpg")
    #expect(dst.id != old.id)
    #expect(dst.colorLabel == .red)
    #expect(try library.item("Library/Src/a.jpg").id == old.id)
    #expect(try library.item("Library/Src/a.jpg").colorLabel == .blue)
    #expect(try library.item("Library/Src/a.jpg").isMissing)

    let second = try MoveLibrary()
    second.nas.addFolders("Library/Src", "Library/Dst")
    second.nas.addFile("Library/Src/a.jpg", content: "a")
    try await second.indexEverything()
    try await second.rescanAll()
    let oldUnlabeled = try second.item("Library/Src/a.jpg")
    second.nas.move("Library/Src/a.jpg", to: "Library/Dst/a.jpg")
    _ = try await second.rescan("Library/Dst", policy: .folderOpen)
    try second.label("Library/Dst/a.jpg", .red)
    _ = try await second.rescan("Library/Dst", policy: .scheduled)

    let adopted = try second.item("Library/Dst/a.jpg")
    #expect(adopted.id == oldUnlabeled.id)
    #expect(adopted.colorLabel == .red)
    #expect(try second.items("Library/Src/a.jpg").isEmpty)
}

@Test func replacedPhotoThatGoesMissingMatchesByItsFirstFingerprint() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Photos", "Library/Elsewhere")
    nas.addFile("Library/Photos/IMG_0001.JPG", content: "a")
    nas.setCaptureDate(100, of: "Library/Photos/IMG_0001.JPG")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Photos/IMG_0001.JPG", .green)
    let original = try library.item("Library/Photos/IMG_0001.JPG")

    nas.addFile("Library/Photos/IMG_0001.JPG", size: 150, modified: 2_000, content: "b")
    nas.setCaptureDate(200, of: "Library/Photos/IMG_0001.JPG")
    try await library.rescanAll()

    nas.remove("Library/Photos/IMG_0001.JPG")
    nas.addFile("Library/Elsewhere/a.jpg", content: "a")
    nas.setCaptureDate(100, of: "Library/Elsewhere/a.jpg")
    try await library.rescanAll()

    let moved = try library.item("Library/Elsewhere/a.jpg")
    #expect(moved.id == original.id)
    #expect(moved.colorLabel == .green)
    #expect(!moved.isMissing)
    #expect(try library.missingPaths().isEmpty)
}

@Test func exiftoolBackupDoesNotTakeTheLabelFromCorrectedPhoto() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Photos")
    nas.addFile("Library/Photos/IMG_0001.JPG", content: "a")
    nas.setCaptureDate(100, of: "Library/Photos/IMG_0001.JPG")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Photos/IMG_0001.JPG", .purple)
    let original = try library.item("Library/Photos/IMG_0001.JPG")

    nas.addFile("Library/Photos/IMG_0001.JPG", size: 120, modified: 2_000, content: "b")
    nas.setCaptureDate(200, of: "Library/Photos/IMG_0001.JPG")
    nas.addFile("Library/Photos/IMG_0001.JPG_original", content: "a")
    nas.setCaptureDate(100, of: "Library/Photos/IMG_0001.JPG_original")
    try await library.rescanAll()

    let corrected = try library.item("Library/Photos/IMG_0001.JPG")
    #expect(corrected.id == original.id)
    #expect(corrected.colorLabel == .purple)
    let backup = try library.item("Library/Photos/IMG_0001.JPG_original")
    #expect(backup.colorLabel == nil)
    #expect(!backup.isProvisional)
}

@Test func editInAnotherAppKeepsLabelEvenWithCopyOfOriginal() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Photos", "Library/Copy")
    nas.addFile("Library/Photos/a.jpg", content: "a")
    nas.setCaptureDate(100, of: "Library/Photos/a.jpg")
    nas.addFile("Library/Copy/a.jpg", content: "a")
    nas.setCaptureDate(100, of: "Library/Copy/a.jpg")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Photos/a.jpg", .yellow)
    let original = try library.item("Library/Photos/a.jpg")
    let copy = try library.item("Library/Copy/a.jpg")

    nas.addFile("Library/Photos/a.jpg", size: 140, modified: 2_000, content: "c")
    nas.setCaptureDate(100, of: "Library/Photos/a.jpg")
    try await library.rescanAll()

    let edited = try library.item("Library/Photos/a.jpg")
    #expect(edited.id == original.id)
    #expect(edited.colorLabel == .yellow)
    let untouchedCopy = try library.item("Library/Copy/a.jpg")
    #expect(untouchedCopy.id == copy.id)
    #expect(untouchedCopy.colorLabel == nil)
    #expect(!untouchedCopy.isMissing)
}

@Test func folderRenameKeepsIdentityAfterIndexingAndRescanning() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Photos")
    nas.addFile("Library/Photos/IMG_0001.JPG", content: "a")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Photos/IMG_0001.JPG", .blue)
    let original = try library.item("Library/Photos/IMG_0001.JPG")
    library.clock.advance(by: 1_000)

    nas.move("Library/Photos", to: "Library/Renamed")
    try await library.rescanAll()
    #expect(try library.folder("Library/Photos").isMissing)
    #expect(try library.folder("Library/Renamed").indexState == .notIndexed)

    try await library.indexEverything()
    try await library.rescanAll()

    let renamed = try library.item("Library/Renamed/IMG_0001.JPG")
    #expect(renamed.id == original.id)
    #expect(renamed.colorLabel == .blue)
    #expect(renamed.dateAdded == original.dateAdded)
    #expect(!renamed.isMissing)
    #expect(try library.missingPaths().isEmpty)
}

@Test func limitedPassKeepsFirstReplacedFingerprintWhenPhotoChangesAgain() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Photos")
    nas.addFile("Library/Photos/IMG.jpg", size: 100, content: "1")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Photos/IMG.jpg")
    let firstFingerprint = try library.item("Library/Photos/IMG.jpg").contentFingerprint

    nas.addFile("Library/Photos/IMG.jpg", size: 150, modified: 2_000, content: "2")
    nas.setCaptureDate(200, of: "Library/Photos/IMG.jpg")
    try await library.rescanAll()
    let replaced = try library.item("Library/Photos/IMG.jpg")
    #expect(replaced.replacedFingerprint == firstFingerprint)

    nas.addFile("Library/Photos/IMG.jpg", size: 180, modified: 3_000, content: "3")
    nas.setCaptureDate(300, of: "Library/Photos/IMG.jpg")
    nas.addFile("Library/Photos/other.jpg", size: 120, content: "q")
    try await library.rescanWithLimit(1)

    let afterLimit = try library.item("Library/Photos/IMG.jpg")
    #expect(afterLimit.contentFingerprint == (try fingerprint("3", size: 180)))
    #expect(afterLimit.replacedFingerprint == firstFingerprint)
}

@Test func emptyNewFileStaysOrdinaryWhenPassStopsAtLimit() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Photos")
    nas.addFile("Library/Photos/a_empty.jpg", size: 0, content: "e")
    nas.addFile("Library/Photos/b.jpg", size: 100, content: "b")
    try await library.indexEverything()
    try await library.rescanAll()
    #expect(try library.item("Library/Photos/a_empty.jpg").isProvisional == false)
    #expect(try library.item("Library/Photos/b.jpg").isProvisional == false)

    nas.addFile("Library/Photos/c_empty.jpg", size: 0, content: "f")
    nas.addFile("Library/Photos/d.jpg", size: 100, content: "d")
    try await library.rescanWithLimit(1)
    // The pass reaches its limit before the next file, so only the empty file
    // is stored, and it is not provisional.
    #expect(try library.item("Library/Photos/c_empty.jpg").isProvisional == false)
    #expect(try library.items("Library/Photos/d.jpg").isEmpty)

    // A later pass hashes the remaining file, and the empty file stays
    // ordinary.
    try await library.rescanAll()
    #expect(try library.item("Library/Photos/c_empty.jpg").isProvisional == false)
    #expect(try library.item("Library/Photos/d.jpg").isProvisional == false)
}

@Test func restoringOriginalFileForgetsReplacedFingerprintAndKeepsLabel() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Photos", "Library/Copy")
    nas.addFile("Library/Photos/IMG.jpg", size: 100, content: "1")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Photos/IMG.jpg")
    let original = try library.item("Library/Photos/IMG.jpg")
    let originalFingerprint = try #require(original.contentFingerprint)

    nas.addFile("Library/Photos/IMG.jpg", size: 150, modified: 2_000, content: "2")
    nas.setCaptureDate(200, of: "Library/Photos/IMG.jpg")
    try await library.rescanAll()
    try await library.rescanAll()
    let replaced = try library.item("Library/Photos/IMG.jpg")
    #expect(replaced.contentFingerprint == (try fingerprint("2", size: 150)))
    #expect(replaced.replacedFingerprint == originalFingerprint)

    nas.addFile("Library/Copy/IMG.jpg", size: 100, content: "1")
    _ = try await library.rescan("Library/Copy", policy: .folderOpen)
    nas.addFile("Library/Photos/IMG.jpg", size: 100, modified: 1_000, content: "1")
    nas.setCaptureDate(100, of: "Library/Photos/IMG.jpg")
    try await library.rescanAll()

    let photos = try library.item("Library/Photos/IMG.jpg")
    let copy = try library.item("Library/Copy/IMG.jpg")
    #expect(photos.id == original.id)
    #expect(photos.colorLabel == .red)
    #expect(photos.replacedFingerprint == nil)
    #expect(photos.contentFingerprint == originalFingerprint)
    #expect(!photos.isProvisional)
    #expect(copy.id != original.id)
    #expect(copy.colorLabel == nil)
    #expect(!copy.isProvisional)
}

@Test func matchingWaitsForAnotherSameSizeProvisionalItemToBeHashed() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Src", "Library/Dst", "Library/Third")
    nas.addFile("Library/Src/a.jpg", content: "a")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/a.jpg", .red)
    let original = try library.item("Library/Src/a.jpg")

    nas.move("Library/Src/a.jpg", to: "Library/Dst/a.jpg")
    _ = try await library.rescan("Library/Src")
    nas.addFile("Library/Third/other.jpg", size: 100, content: "z")
    _ = try await library.rescan("Library/Third", policy: .folderOpen)
    _ = try await library.rescan("Library/Dst", policy: .scheduled)

    // Third's provisional item has the same size and is still without a
    // fingerprint, so Dst's item must wait before taking the identity.
    #expect(try library.item("Library/Dst/a.jpg").isProvisional)
    #expect(try library.item("Library/Src/a.jpg").isMissing)

    _ = try await library.rescan("Library/Third", policy: .scheduled)

    let moved = try library.item("Library/Dst/a.jpg")
    #expect(moved.id == original.id)
    #expect(moved.colorLabel == .red)
    #expect(!moved.isProvisional)
    #expect(try library.items("Library/Src/a.jpg").isEmpty)
}

@Test func stoppedPassFinishesMoveMatchingOnNextPass() async throws {
    let nas = FakeNAS()
    let clock = AdjustableClock()
    let catalog = try makeCatalog()
    let hasher = StalledReads(blocks: { $0.hasSuffix("slow.jpg") })
    let timeLimit = ManualTimeLimit()
    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: nas,
        decoder: nas,
        connection: nas,
        contentHasher: hasher,
        clock: clock,
        reader: NASReader(maxReads: 1, maxThreads: 64) { timeLimit.schedule($0) }
    )
    nas.addFolders("Library/Other", "Library/Src", "Library/Dst")
    nas.addFile("Library/Other/known.jpg")
    nas.addFile("Library/Src/a.jpg", content: "a")
    func runJob() async throws {
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
    }
    try await runJob()
    try await indexer.rescanScheduledFolders()
    let original = try #require(
        try catalog.database.folders()
            .filter { $0.path.displayPath == "Library/Src" }
            .flatMap { try catalog.database.mediaItems(inFolder: $0.id) }
            .first
    )
    _ = try catalog.database.setMediaItemColorLabel(itemID: original.id, label: .red)
    let dst = try #require(try catalog.database.folders().first { $0.path.displayPath == "Library/Dst" })
    let src = try #require(try catalog.database.folders().first { $0.path.displayPath == "Library/Src" })
    _ = try catalog.database.recordFolderCheck(folderID: dst.id, checkedAt: 100)
    _ = try catalog.database.recordFolderCheck(folderID: src.id, checkedAt: 200)

    nas.move("Library/Src/a.jpg", to: "Library/Dst/a.jpg")
    nas.addFile("Library/Src/slow.jpg", size: 150, content: "c")
    let rescan = Task { try await indexer.rescanScheduledFolders() }
    try await hasher.waitForBlocked(1)
    rescan.cancel()
    hasher.open()
    _ = try? await rescan.value

    let secondIndexer = makeIndexer(
        catalog: catalog,
        fileSystem: nas,
        decoder: nas,
        connection: nas,
        contentHasher: nas,
        clock: clock,
        reader: NASReader(maxReads: 1)
    )
    try await secondIndexer.rescanScheduledFolders()

    let moved = try #require(
        try catalog.database.folders()
            .filter { $0.path.displayPath == "Library/Dst" }
            .flatMap { try catalog.database.mediaItems(inFolder: $0.id) }
            .first { $0.path.displayPath == "Library/Dst/a.jpg" }
    )
    #expect(moved.id == original.id)
    #expect(moved.colorLabel == .red)
    #expect(!moved.isMissing)
    let missing = try catalog.database.folders()
        .flatMap { try catalog.database.mediaItems(inFolder: $0.id) }
        .filter(\.isMissing)
    #expect(missing.isEmpty)
}
