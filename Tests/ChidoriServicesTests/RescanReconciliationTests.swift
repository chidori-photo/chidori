import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func scheduledRescanBackfillsFingerprintsForPresentAndNewItems() async throws {
    let catalog = try makeRescanCatalog()
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(catalog: catalog, path: "Library/2024/existing.jpg", randomKey: 1),
    ])
    let existingBefore = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let existingFP = try fingerprint("a")
    let newFP = try fingerprint("b", size: 200)
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("existing.jpg", size: 100, modified: 1_000),
        regularEntry("new.jpg", size: 200, modified: 2_000),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/existing.jpg"): .success(existingFP),
        rescanAbsolute("Library/2024/new.jpg"): .success(newFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let report = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(report.addedItemCount == 1)
    #expect(report.updatedItemCount == 0)
    #expect(report.newlyMissingItemCount == 0)
    #expect(report.adoptedRenameMoveCount == 0)
    #expect(hasher.calledPaths == [
        rescanAbsolute("Library/2024/existing.jpg"),
        rescanAbsolute("Library/2024/new.jpg"),
    ])

    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path.displayPath, $0) })
    let existingAfter = try #require(byPath["Library/2024/existing.jpg"])
    #expect(existingAfter.id == existingBefore.id)
    #expect(existingAfter.randomKey == existingBefore.randomKey)
    #expect(existingAfter.dateAdded == existingBefore.dateAdded)
    #expect(existingAfter.contentFingerprint == existingFP)
    let newAfter = try #require(byPath["Library/2024/new.jpg"])
    #expect(newAfter.contentFingerprint == newFP)
    #expect(newAfter.fileSize == 200)
}

@Test func scheduledRescanAdoptsUnambiguousRenameAndHashesOtherNewPaths() async throws {
    let catalog = try makeRescanCatalog()
    let cachedFP = try fingerprint("c", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/old.jpg",
            randomKey: 1,
            contentFingerprint: cachedFP
        ),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let otherFP = try fingerprint("d", size: 999)
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
        regularEntry("other.jpg", size: 999, modified: 2_500),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/renamed.jpg"): .success(cachedFP),
        rescanAbsolute("Library/2024/other.jpg"): .success(otherFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let report = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(report.adoptedRenameMoveCount == 1)
    #expect(report.addedItemCount == 1)
    #expect(report.updatedItemCount == 0)
    #expect(report.newlyMissingItemCount == 0)

    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 2)
    let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path.displayPath, $0) })
    #expect(byPath["Library/2024/old.jpg"] == nil)
    let adopted = try #require(byPath["Library/2024/renamed.jpg"])
    #expect(adopted.id == original.id)
    #expect(adopted.randomKey == original.randomKey)
    #expect(adopted.dateAdded == original.dateAdded)
    #expect(!adopted.isMissing)
    #expect(adopted.contentFingerprint == cachedFP)
    #expect(adopted.metadata == .photo(try PhotoMetadata(
        captureDate: 100,
        width: 200,
        height: 100,
        orientation: .up
    )))
    let other = try #require(byPath["Library/2024/other.jpg"])
    #expect(other.id != original.id)
    #expect(other.contentFingerprint == otherFP)
    #expect(hasher.calledPaths == [
        rescanAbsolute("Library/2024/other.jpg"),
        rescanAbsolute("Library/2024/renamed.jpg"),
    ])
}

@Test func scheduledRescanClearsProvisionalFlagWhenNoMissingMatchExists() async throws {
    let catalog = try makeRescanCatalog()
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("new.jpg", size: 200, modified: 2_000),
    ])
    let newFP = try fingerprint("6", size: 200)
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/new.jpg"): .success(newFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )
    let openReport = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)
    #expect(openReport.addedItemCount == 1)
    #expect(hasher.calledPaths.isEmpty)
    let created = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    #expect(created.isProvisional)
    #expect(created.contentFingerprint == nil)

    let scheduledReport = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(scheduledReport.addedItemCount == 0)
    #expect(scheduledReport.updatedItemCount == 0)
    #expect(scheduledReport.adoptedRenameMoveCount == 0)
    #expect(hasher.calledPaths == [rescanAbsolute("Library/2024/new.jpg")])
    let afterScheduled = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    #expect(afterScheduled.id == created.id)
    #expect(afterScheduled.randomKey == created.randomKey)
    #expect(afterScheduled.dateAdded == created.dateAdded)
    #expect(!afterScheduled.isProvisional)
    #expect(afterScheduled.contentFingerprint == newFP)
}

@Test func scheduledRescanLeavesAmbiguousDuplicatesMissingAndAddsNewItems() async throws {
    let catalog = try makeRescanCatalog()
    let sharedFP = try fingerprint("f", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/oldA.jpg",
            randomKey: 1,
            contentFingerprint: sharedFP
        ),
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/oldB.jpg",
            randomKey: 2,
            contentFingerprint: sharedFP
        ),
    ])
    let originalItems = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    let originalIDs = Set(originalItems.map(\.id))
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("newA.jpg", size: 100, modified: 1_000),
        regularEntry("newB.jpg", size: 100, modified: 1_000),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/newA.jpg"): .success(sharedFP),
        rescanAbsolute("Library/2024/newB.jpg"): .success(sharedFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let report = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(report.adoptedRenameMoveCount == 0)
    #expect(report.addedItemCount == 2)
    #expect(report.newlyMissingItemCount == 2)
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 4)
    let missing = items.filter(\.isMissing)
    #expect(missing.count == 2)
    #expect(Set(missing.map(\.id)) == originalIDs)
    #expect(missing.allSatisfy { $0.contentFingerprint == sharedFP })
    let added = items.filter { !$0.isMissing && !originalIDs.contains($0.id) }
    #expect(added.count == 2)
    #expect(Set(added.map(\.path.canonicalKey)) == Set([
        "library/2024/newa.jpg",
        "library/2024/newb.jpg",
    ]))
    #expect(added.allSatisfy { $0.contentFingerprint == sharedFP })
}

@Test func scheduledRescanAdoptsDeferredRenameAfterFolderOpenCreatedNewItem() async throws {
    let catalog = try makeRescanCatalog()
    let cachedFP = try fingerprint("7", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/old.jpg",
            randomKey: 1,
            contentFingerprint: cachedFP
        ),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/renamed.jpg"): .success(cachedFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let openReport = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)
    #expect(openReport.adoptedRenameMoveCount == 0)
    #expect(openReport.addedItemCount == 1)
    #expect(openReport.newlyMissingItemCount == 1)
    #expect(hasher.calledPaths.isEmpty)
    let afterOpen = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(afterOpen.count == 2)

    let scheduledReport = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(scheduledReport.adoptedRenameMoveCount == 1)
    #expect(scheduledReport.addedItemCount == 0)
    #expect(scheduledReport.updatedItemCount == 0)
    #expect(scheduledReport.newlyMissingItemCount == 0)
    #expect(hasher.calledPaths == [rescanAbsolute("Library/2024/renamed.jpg")])
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 1)
    let adopted = try #require(items.first)
    #expect(adopted.id == original.id)
    #expect(adopted.randomKey == original.randomKey)
    #expect(adopted.dateAdded == original.dateAdded)
    #expect(adopted.path.displayPath == "Library/2024/renamed.jpg")
    #expect(!adopted.isMissing)
    #expect(adopted.contentFingerprint == cachedFP)
}

@Test func scheduledRescanRecoversWhenFirstHashFailsAndLaterAdoptsRename() async throws {
    let catalog = try makeRescanCatalog()
    let cachedFP = try fingerprint("8", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/old.jpg",
            randomKey: 1,
            contentFingerprint: cachedFP
        ),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
    ])
    let failingIndexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: RescanHasher(outcomes: [
            rescanAbsolute("Library/2024/renamed.jpg"): .failure(.ioFailure(5)),
        ])
    )
    let firstReport = try await failingIndexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(firstReport.adoptedRenameMoveCount == 0)
    #expect(firstReport.addedItemCount == 1)
    #expect(firstReport.newlyMissingItemCount == 1)
    let afterFirst = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(afterFirst.count == 2)

    let succeedingHasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/renamed.jpg"): .success(cachedFP),
    ])
    let succeedingIndexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: succeedingHasher
    )
    let secondReport = try await succeedingIndexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(secondReport.adoptedRenameMoveCount == 1)
    #expect(secondReport.addedItemCount == 0)
    #expect(secondReport.updatedItemCount == 0)
    #expect(secondReport.newlyMissingItemCount == 0)
    #expect(succeedingHasher.calledPaths == [rescanAbsolute("Library/2024/renamed.jpg")])
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 1)
    let adopted = try #require(items.first)
    #expect(adopted.id == original.id)
    #expect(adopted.randomKey == original.randomKey)
    #expect(adopted.dateAdded == original.dateAdded)
    #expect(adopted.path.displayPath == "Library/2024/renamed.jpg")
    #expect(!adopted.isMissing)
    #expect(adopted.contentFingerprint == cachedFP)
}

@Test func scheduledRescanAdoptsRenameAfterProvisionalWentMissingAndReappeared() async throws {
    let catalog = try makeRescanCatalog()
    let cachedFP = try fingerprint("5", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/old.jpg",
            randomKey: 1,
            contentFingerprint: cachedFP
        ),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let folderPath = rescanAbsolute("Library/2024")
    let fileSystem = RescanFileSystem()
    fileSystem.set(folderPath, [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/renamed.jpg"): .success(cachedFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let openReport = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)
    #expect(openReport.addedItemCount == 1)
    #expect(openReport.newlyMissingItemCount == 1)
    #expect(try catalog.database.mediaItems(inFolder: catalog.folder.id).count == 2)

    fileSystem.set(folderPath, [])
    let missingProvisionalReport = try await indexer.rescanFolder(
        catalog.folder.id,
        policy: .folderOpen
    )
    #expect(missingProvisionalReport.addedItemCount == 0)
    #expect(missingProvisionalReport.newlyMissingItemCount == 1)
    let bothMissing = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(bothMissing.count == 2)
    #expect(bothMissing.allSatisfy { $0.isMissing })
    #expect(bothMissing.contains(where: { $0.isProvisional }))

    fileSystem.set(folderPath, [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
    ])
    let scheduledReport = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(scheduledReport.adoptedRenameMoveCount == 1)
    #expect(scheduledReport.addedItemCount == 0)
    #expect(scheduledReport.updatedItemCount == 0)
    #expect(scheduledReport.newlyMissingItemCount == 0)
    #expect(hasher.calledPaths == [rescanAbsolute("Library/2024/renamed.jpg")])
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 1)
    let adopted = try #require(items.first)
    #expect(adopted.id == original.id)
    #expect(adopted.randomKey == original.randomKey)
    #expect(adopted.dateAdded == original.dateAdded)
    #expect(adopted.path.displayPath == "Library/2024/renamed.jpg")
    #expect(!adopted.isMissing)
    #expect(!adopted.isProvisional)
    #expect(adopted.contentFingerprint == cachedFP)
}

@Test func reindexingStaleFolderPreservesProvisionalItemForLaterRenameAdoption() async throws {
    let catalog = try makeRescanCatalog()
    let cachedFP = try fingerprint("4", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/old.jpg",
            randomKey: 1,
            contentFingerprint: cachedFP
        ),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/renamed.jpg"): .success(cachedFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let openReport = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)
    #expect(openReport.addedItemCount == 1)
    #expect(hasher.calledPaths.isEmpty)
    _ = try catalog.database.markFolderStale(folderID: catalog.folder.id)

    let scope = IndexScope.everything
    let plan = try scope.plan(rootID: catalog.root.id, folders: try catalog.database.folders())
    _ = try catalog.database.applyIndexScopePlan(plan, scope: scope)
    let jobReport = try #require(try await indexer.runNextJob())
    #expect(jobReport.indexedMediaCount == 1)
    #expect(try catalog.database.folder(id: catalog.folder.id)?.indexState == .indexed)

    let afterReindex = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(afterReindex.count == 2)
    let provisionalAfter = try #require(
        afterReindex.first(where: { $0.path.displayPath == "Library/2024/renamed.jpg" })
    )
    #expect(provisionalAfter.id != original.id)
    #expect(provisionalAfter.isProvisional)
    #expect(provisionalAfter.contentFingerprint == nil)
    #expect(try catalog.database.mediaItems(inFolder: catalog.folder.id)
        .first(where: { $0.path.displayPath == "Library/2024/old.jpg" })?.isMissing == true)
    #expect(hasher.calledPaths.isEmpty)

    let scheduledReport = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(scheduledReport.adoptedRenameMoveCount == 1)
    #expect(scheduledReport.addedItemCount == 0)
    #expect(scheduledReport.newlyMissingItemCount == 0)
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 1)
    let adopted = try #require(items.first)
    #expect(adopted.id == original.id)
    #expect(adopted.randomKey == original.randomKey)
    #expect(adopted.dateAdded == original.dateAdded)
    #expect(adopted.path.displayPath == "Library/2024/renamed.jpg")
    #expect(!adopted.isMissing)
    #expect(adopted.contentFingerprint == cachedFP)
}
