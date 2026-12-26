// Covers features/labeling/ratings.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private extension UndoTest {
    func rate(_ rating: Rating, _ ids: Int64...) async throws {
        _ = try await changes.setRatings(catalog.mediaItems(ids: ids), rating: rating)
    }

    func ratings() throws -> [Rating] {
        try catalog.mediaItems(inFolder: root.id).sorted { $0.id < $1.id }.map(\.rating)
    }

    /// Saves the photo with this ID again as a file that chidori can't show, or as a photo.
    func save(_ id: Int64, as kind: MediaKind, size: Int64 = 100) throws {
        let path = try #require(try items(id).first).path
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: root.volumeID, folderID: root.id, kind: kind, path: path,
            metadata: kind == .unsupported ? .unsupported : .photo(PhotoMetadata(width: 10, height: 20)),
            fileSize: size, modifiedAt: 1_000, dateAdded: 1)])
    }
}

@Test(arguments: CatalogKind.allCases)
func severalPhotosAreRatedRejectedAndUnratedAtOnce(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.label(.red, 1)
    try await test.add("Rome", to: 2)
    let others = try test.state()
    try await test.rate(.stars(.three), 1)
    for rating in [.stars(.five), .rejected, .unrated] as [Rating] {
        let (items, change) = try await test.changes.setRatings(test.items(1, 2), rating: rating)
        #expect(items.map(\.rating) == [rating, rating])
        #expect(try items == test.items(1, 2), "what is returned is what the catalog has")
        #expect(change.photos.map(\.itemID) == [1, 2] && change.leftOutCount == 0)
        #expect(try test.ratings() == [rating, rating, .unrated, .unrated])
        #expect(try test.state() == others, "labels and keywords stay")
    }
    #expect(try test.catalog.setMediaItemRatings([], rating: .rejected).items.isEmpty)
}

@Test(arguments: CatalogKind.allCases, ["changed", "gone"])
func ifOnePhotoIsAnotherOneNoRatingChanges(kind: CatalogKind, what: String) async throws {
    let test = try UndoTest(kind)
    try await test.rate(.stars(.two), 1)
    var shown = try test.items(1, 2)
    let error: CatalogError
    if what == "changed" {
        try test.save("b", size: 500)
        error = .mediaItemMoved(2)
    } else {
        shown[1] = try MediaItem(
            id: 99, volumeID: 1, folderID: 1, kind: .photo, path: RelativePath("Library/z.jpg"),
            metadata: .photo(PhotoMetadata()), fileSize: 1, modifiedAt: 1, dateAdded: 1, contentFingerprint: nil)
        error = .mediaItemNotFound(99)
    }
    await #expect(throws: error) { try await test.changes.setRatings(shown, rating: .rejected) }
    #expect(try test.ratings().prefix(2) == [.stars(.two), .unrated])
    #expect(await test.changes.state.undo == .rate(.stars(.two)))
}

/// Photos of the selection that nobody scrolled to.
@Test(arguments: CatalogKind.allCases)
func unseenPhotosAreRatedToo(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let folder = try #require(try test.catalog.folder(id: test.root.id))
    let contents = FolderContents(folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: [1, 2, 3]), items: [])
    _ = try await test.changes.setRatings(
        test.items(1), unseen: UnseenMediaItems(ids: [2, 3], in: contents), rating: .rejected)
    #expect(try test.ratings() == [.rejected, .rejected, .rejected, .unrated])
}

@Test(arguments: CatalogKind.allCases, [Rating.rejected, .stars(.one)])
func filesThatCannotBeShownGetNoRating(kind: CatalogKind, rating: Rating) async throws {
    let test = try UndoTest(kind)
    // The window still shows a photo there.
    let shown = try test.items(1, 2)
    try test.save(2, as: .unsupported)
    let (items, change) = try await test.changes.setRatings(shown, rating: rating)
    #expect(items.map(\.rating) == [rating, .unrated])
    #expect(change.photos.map(\.itemID) == [1])
    #expect(change.leftOutCount == 1 && change.otherCount == 0)
    #expect(try await test.changes.undo()?.undone.leftOutCount == 0, "undo leaves none out that never got it")

    let nothing = try await test.changes.setRatings(test.items(2), rating: rating).change
    #expect(nothing.photos.isEmpty && nothing.leftOutCount == 1)
    #expect(await test.changes.state.isAfterEmptyChange)
}

@Test(arguments: CatalogKind.allCases)
func aPhotoThatCannotBeShownForAWhileKeepsItsRating(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.rate(.stars(.four), 1, 2)
    try test.save(1, as: .unsupported)
    #expect(try test.ratings().prefix(2) == [.stars(.four), .stars(.four)])
    let removed = try await test.changes.setRatings(test.items(1, 2), rating: .unrated).change
    #expect(removed.photos.count == 2 && removed.leftOutCount == 0 && removed.otherCount == 1)
    let undone = try #require(try await test.changes.undo()).undone
    #expect(undone.leftOutCount == 0 && undone.change.otherCount == 1)
    #expect(try test.ratings().prefix(2) == [.stars(.four), .stars(.four)])

    _ = try await test.changes.redo()
    try test.save(1, as: .unsupported, size: 200)
    let other = try #require(try await test.changes.undo()).undone
    #expect(other.change.itemIDs == [2] && other.leftOutCount == 1 && other.leftOutOtherCount == 1)
}

@Test(arguments: CatalogKind.allCases)
func undoGivesEachPhotoBackTheRatingItHad(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.rate(.stars(.three), 1)
    try await test.rate(.rejected, 2)
    let before = try test.ratings()
    try await test.rate(.rejected, 1, 2, 3)
    let after = try test.ratings()
    #expect(after == [.rejected, .rejected, .rejected, .unrated])
    #expect(await test.changes.state == .init(undo: .rate(.rejected)))
    for _ in 1...2 {
        let undone = try #require(try await test.changes.undo())
        #expect(undone.action == .rate(.rejected) && undone.undone.leftOutCount == 0)
        // Photo 2 was rejected all along.
        #expect(undone.undone.change.itemIDs == [1, 3])
        #expect(try test.ratings() == before)
        _ = try await test.changes.redo()
        #expect(try test.ratings() == after)
    }
}

@Test(arguments: CatalogKind.allCases, ["file", "rating"])
func aPhotoThatChangedSinceKeepsItsRating(kind: CatalogKind, what: String) async throws {
    let test = try UndoTest(kind)
    try await test.rate(.stars(.four), 1, 2)
    if what == "file" {
        try test.rewrite(1, size: 200)
    } else {
        // Not through the history.
        _ = try test.catalog.setMediaItemRatings(test.items(1), rating: .rejected)
    }
    let undone = try #require(try await test.changes.undo()).undone
    #expect(undone.leftOutCount == 1 && undone.change.itemIDs == [2])
    #expect(try test.ratings().prefix(2) == [what == "file" ? .stars(.four) : .rejected, .unrated])
}

/// Photo 1 is missing, and the new item 5 at another place turns out to be the same one.
@Test(arguments: CatalogKind.allCases, [Rating.rejected, .stars(.two), .unrated])
func aMatchBringsTheRatingAlongAndUndoLeavesIt(kind: CatalogKind, onBoth: Rating) async throws {
    let test = try UndoTest(kind)
    try test.catalog.upsertMediaItems([MediaItemDraft(
        volumeID: test.root.volumeID, folderID: test.root.id, kind: .photo, path: RelativePath("Library/new.jpg"),
        metadata: .photo(PhotoMetadata(width: 10, height: 20)), fileSize: 100, modifiedAt: 1_000, dateAdded: 1,
        isProvisional: true)])
    let moved = try #require(try test.items(1).first).copy(path: RelativePath("Library/new.jpg"))
    try await test.rate(.rejected, 5)
    if onBoth != .unrated { try await test.rate(onBoth, 1) }
    try test.catalog.markMediaItemsMissing(ids: [1])
    let adopted = try test.catalog.applyRenameMoveAdoptions(
        markingMissingIDs: [], adoptions: [RenameMoveAdoption(item: moved, removeProvisionalID: 5)])
    guard onBoth != .stars(.two) else {
        #expect(adopted.isEmpty, "two different ratings are never merged")
        #expect(try test.items(1, 5).map(\.rating) == [.stars(.two), .rejected])
        return
    }
    #expect(adopted.map(\.id) == [1] && adopted.map(\.rating) == [.rejected])
    #expect(try await test.changes.undo()?.undone.leftOutCount == 1)
    #expect(try test.items(1).map(\.rating) == [.rejected])
}

@Test(arguments: CatalogKind.allCases)
func newRatingsAskForFingerprints(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.rate(.rejected, 1)
    #expect(test.newlyAnnotated.take() == [[1]])
    try await test.rate(.unrated, 1, 2)
    #expect(test.newlyAnnotated.take().isEmpty)
    _ = try await test.changes.undo()
    #expect(test.newlyAnnotated.take() == [[1]])
}

/// The catalog and not the item says which photos have to be read (`DueReads`).
@Test(arguments: CatalogKind.allCases)
func theFirstRatingMakesAReadDue(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    func due() throws -> Set<Int64> { try test.catalog.itemIDsWithDueRead(among: [1, 2]) }
    try await test.rate(.rejected, 1)
    try await test.rate(.stars(.five), 1)
    #expect(try due() == [1])
    try await test.rate(.unrated, 1)
    #expect(try due() == [1])
    test.catalog.endDueReads(of: [1])

    // An older rating comes back beside a newer one: then it stands for the photo from before.
    try await test.rate(.stars(.two), 2)
    test.catalog.endDueReads(of: [2])
    let removed = try test.catalog.setMediaItemRatings(test.items(2), rating: .unrated).change
    _ = try test.catalog.setMediaItemColorLabels(test.items(2), label: .red)
    #expect(try due() == [2])
    _ = try test.catalog.undo(.ratings(removed))
    #expect(try due().isEmpty)
}

/// A rated photo is annotated for every query that looks for such photos.
@Test(arguments: CatalogKind.allCases, [Rating.rejected, .stars(.one)])
func theCatalogFindsRatedPhotosAsAnnotated(kind: CatalogKind, rating: Rating) async throws {
    let test = try UndoTest(kind)
    try await test.rate(rating, 1, 2)
    #expect(try test.catalog.annotatedItemIDsWithoutFingerprint(inFolders: [test.root.id]) == [1, 2])
    let hash = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    #expect(try test.catalog.saveFingerprint(hash, of: test.items(1)[0]))
    #expect(try test.catalog.annotatedItemIDsWithFingerprint(inFolders: [test.root.id]) == [1])
    try test.catalog.markMediaItemsMissing(ids: [1])
    #expect(try test.catalog.missingItemIDsToFollow(inFolders: [test.root.id]) == [1])
}

/// Scenario: The ratings of many photos are found at once, in features/labeling/rate-with-one-key.feature.
@Test(arguments: CatalogKind.allCases)
func theDifferentRatingsOfSeveralItemsAreFound(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let store = test.catalog
    try await test.rate(.rejected, 1)
    try await test.rate(.stars(.four), 2)
    #expect(try store.ratings(ofItems: [1, 2]) == [.rejected, .stars(.four)])
    #expect(try store.ratings(ofItems: [1, 3, 99]) == [.rejected, .unrated])
    #expect(try store.ratings(ofItems: []).isEmpty)
    // Only what it has from before counts.
    try test.save(2, as: .unsupported)
    try test.save(3, as: .unsupported)
    #expect(try store.ratings(ofItems: [2, 3]) == [.stars(.four)])
    #expect(try store.ratings(ofItems: [3]).isEmpty)
}
