// Covers move and rename matching in features/indexing/folder-rescan.feature
// and features/indexing/missing-files-and-folders.feature, and "Labels stay when I rename or move a folder
// above others" in features/labeling/labels-and-moves.feature.
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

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
    // The photo that replaced it is gone too.
    #expect(try library.items("Library/Photos/IMG_0001.JPG").map(\.colorLabel) == [nil])
}

/// A check recognizes the folder itself. An index job doesn't look for that, and then matching finds each photo.
@Test(arguments: [true, false])
func folderRenameKeepsIdentityAfterIndexingAndRescanning(isIndexedFirst: Bool) async throws {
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
    if isIndexedFirst {
        try await library.indexEverything()
        #expect(try library.folder("Library/Photos").isMissing)
    }
    try await library.rescanAll()

    let renamed = try library.item("Library/Renamed/IMG_0001.JPG")
    #expect(renamed.id == original.id)
    #expect(renamed.colorLabel == .blue)
    #expect(renamed.dateAdded == original.dateAdded)
    #expect(!renamed.isMissing)
    #expect(try library.missingPaths().isEmpty)
}

/// chidori doesn't follow folders. It finds a new one with others inside, and recognizes each photo in it. The
/// upper folder has photos and a folder at two levels, so nothing goes by the depth.
@Test(arguments: ["Library/Travel", "Library/Archive/2024"])
func labelsStayWhenAFolderTwoLevelsAboveThePhotosMoves(target: String) async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    let labels: [String: Label?] = ["Italy/Rome/a.jpg": .red, "Italy/Rome/b.jpg": nil, "Italy/c.jpg": .blue]
    nas.addFolders("Library/Archive", "Library/2024", "Library/2024/Italy", "Library/2024/Italy/Rome")
    for (path, content) in zip(labels.keys.sorted(), "abc") { nas.addPhoto("Library/2024/\(path)", content) }
    try await library.indexEverything()
    try await library.rescanAll()
    for case (let path, let label?) in labels { try library.label("Library/2024/\(path)", label) }
    let before = try labels.keys.map { ($0, try library.item("Library/2024/\($0)")) }

    nas.move("Library/2024", to: target)
    try await library.rescanAll()
    try await library.indexEverything()
    try await library.rescanAll()

    for (path, old) in before {
        let new = try library.item("\(target)/\(path)")
        #expect(new.id == old.id)
        #expect(new.colorLabel == labels[path])
        #expect(!new.isMissing)
    }
    #expect(try library.missingPaths().isEmpty)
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
    nas.addFile("Library/Third/other.jpg", size: 100, content: "e")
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
    let clock = FakeClock()
    let catalog = try makeCatalog()
    let hasher = StalledReads(blocks: { $0.hasSuffix("slow.jpg") })
    let timeLimit = ManualTimeLimit()
    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: nas,
        decoder: nas.decoder,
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
    _ = try catalog.database.recordFolderCheck(folderID: dst.id, checkedAt: 100, listedModifiedAt: nil)
    _ = try catalog.database.recordFolderCheck(folderID: src.id, checkedAt: 200, listedModifiedAt: nil)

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
        decoder: nas.decoder,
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
