// Covers what a check does if it can't save that a folder couldn't be read, in
// features/indexing/folder-rescan.feature.
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// `A` and then `B` have been indexed, and `A` can't be read anymore.
private func makeLibraryWithUnreadableFolder() async throws -> CheckedLibrary {
    let library = try await CheckedLibrary()
    library.clock.advance(by: 1)
    try await library.index("B", ["b.jpg"])
    library.nas.failListing(of: "Library/A", .permissionDenied)
    return library
}

/// Reading other folders goes on after one that can't be read. But the catalog would refuse the next
/// one as well, and the folder would seem to be in order.
@Test(.timeLimit(.minutes(1)), arguments: [true, false], [CatalogError.macFull, .damaged])
func aCheckThatCannotSaveThatAFolderIsUnreadableFails(ofAllFolders: Bool, refusal: CatalogError) async throws {
    let library = try await makeLibraryWithUnreadableFolder()
    let checks = library.open()
    let before = try library.folder("A")
    let others = try library.folder("B")
    let listed = library.nas.listings.count
    library.catalog.writer.setStaleFailure(refusal)

    func check() async -> ChangeChecks.End? {
        ofAllFolders ? await checks.runForUser() : await checks.runForUser(inFolders: [before.id, others.id])
    }
    guard case .failed(let error)? = await check() else {
        Issue.record("The check didn't fail")
        return
    }
    #expect(error as? CatalogError == refusal)
    #expect(library.events.received.suffix(2) == [.ended(.failed), .over(.failed)])
    #expect(try library.folder("A") == before)
    #expect(try library.savedTime == nil)
    #expect(library.listedFolders(after: listed) == ["A"])
    // One of chosen folders says nothing about when all are due.
    if ofAllFolders { #expect(await checks.dueCheck() == nil) }

    library.catalog.writer.setStaleFailure(nil)
    guard case .gotThrough? = await check() else {
        Issue.record("The second check didn't get through")
        return
    }
    #expect(try library.folder("A").indexState == .stale)
    #expect(library.listedFolders(after: listed) == ["A", "A", "B"])
}

@Test(arguments: [CatalogError.macFull, .damaged])
func whatACheckFoundDoesNotNameAFolderWhoseStateWasNotSaved(refusal: CatalogError) async throws {
    let library = try await makeLibraryWithUnreadableFolder()
    let folderID = try library.folder("A").id
    var rescan = ScheduledRescan(ofFolders: [folderID])
    library.catalog.writer.setStaleFailure(refusal)
    await #expect(throws: refusal) { try await library.indexer.rescanScheduledFolders(&rescan) }
    #expect(rescan.folderReport == FolderCheckReport(folderIDs: [folderID], checkedFolderCount: 0))
    #expect(!rescan.checkedFolderIDs.contains(folderID))
    #expect(!rescan.changes.hasFolderChanges)
}

@Test(arguments: [RescanPolicy.folderOpen, .scheduled], [CatalogError.macFull, .damaged])
func openingAnUnreadableFolderSaysWhyItsStateCannotBeSaved(policy: RescanPolicy, refusal: CatalogError) async throws {
    let library = try await makeLibraryWithUnreadableFolder()
    let before = try library.folder("A")
    library.catalog.writer.setStaleFailure(refusal)
    await #expect(throws: refusal) { try await library.indexer.rescanFolder(before.id, policy: policy) }
    #expect(try library.folder("A") == before)

    library.catalog.writer.setStaleFailure(nil)
    await #expect(throws: IndexingError.fileSystemFailure(folderID: before.id, error: .permissionDenied)) {
        try await library.indexer.rescanFolder(before.id, policy: policy)
    }
    #expect(try library.folder("A").indexState == .stale)
}

/// The other one may be working on the folder, so it alone says what becomes of it.
@Test(.timeLimit(.minutes(1)), arguments: [true, false])
func aCheckThatWasReplacedSaysNothingAboutAnUnreadableFolder(isStale: Bool) async throws {
    let library = try await makeLibraryWithUnreadableFolder()
    if isStale { _ = try library.catalog.database.markFolderStale(folderID: library.folder("A").id) }
    let before = try library.folder("A")
    let gate = TestGate()
    defer { gate.open() }
    library.nas.setAfterListing { if $0 == "Library/A" { gate.wait() } }
    let listed = library.nas.listings.count

    let replaced = Task {
        var rescan = ScheduledRescan()
        await #expect(throws: CancellationError.self) {
            try await library.indexer.rescanScheduledFolders(&rescan)
        }
        return rescan
    }
    try await waitUntil { library.nas.listings.count > listed }
    // Like opening a folder, but nothing has to be read for it while the one read at a time is held up.
    _ = await library.indexer.beginRun(.rescan)
    gate.open()
    var rescan = await replaced.value
    #expect(!rescan.checkedFolderIDs.contains(before.id))
    #expect(library.indexer.readFailures.all.folderIDs.isEmpty)
    #expect(try library.folder("A") == before)

    try await library.indexer.rescanScheduledFolders(&rescan)
    #expect(rescan.checkedFolderIDs.contains(before.id))
    #expect(library.indexer.readFailures.all.folderIDs == [before.id])
    #expect(try library.folder("A").indexState == .stale)
}
