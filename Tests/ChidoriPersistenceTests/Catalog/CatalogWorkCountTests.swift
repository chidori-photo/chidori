// Covers "What counts as a change" in features/catalog/catalog-backup.feature.
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Three photos in the library's folder, with the IDs 1 to 3.
private final class CountedCatalog {
    let catalog: CatalogDatabase
    private let counts: CountsOfWork

    /// What the catalog has told.
    private final class CountsOfWork: Sendable {
        let list = Mutex<[Int]>([])
    }

    init() throws {
        let counts = CountsOfWork()
        self.counts = counts
        catalog = try CatalogDatabase(path: ":memory:", noteWork: { count in counts.list.withLock { $0.append(count) } })
        try catalog.write { db in
            try insertVolume(db)
            try insertRootFolder(db)
            for name in ["a.jpg", "b.jpg", "c.jpg"] {
                try insertMediaItem(
                    db, displayName: name, canonicalName: name, quickHash: Data(repeating: 0, count: 32)
                )
            }
        }
    }

    func photos() throws -> [MediaItem] { try catalog.mediaItems(ids: [1, 2, 3]) }

    /// What was counted since this was last asked.
    func take() -> [Int] {
        counts.list.withLock { counts in
            defer { counts = [] }
            return counts
        }
    }
}

@Test func everyChangeToPhotosCountsThosePhotosThatReallyChanged() throws {
    let counted = try CountedCatalog()
    let catalog = counted.catalog

    let first = Array(try counted.photos().prefix(1))
    _ = try catalog.setMediaItemColorLabels(first, label: .red)
    #expect(counted.take() == [1])
    let labels = try catalog.setMediaItemColorLabels(counted.photos(), label: .red).change
    #expect(counted.take() == [2], "the first one had it")
    let undone = try catalog.undo(.colorLabels(labels)).change
    #expect(counted.take() == [2])
    _ = try catalog.undo(undone)
    #expect(counted.take() == [2], "that is done again")
    _ = try catalog.setMediaItemColorLabels(counted.photos(), label: .red)
    #expect(counted.take() == [])
    // As many labels as before.
    _ = try catalog.setMediaItemColorLabels(counted.photos(), label: .green)
    #expect(counted.take() == [3])
    _ = try catalog.setMediaItemColorLabels(counted.photos(), label: nil)
    #expect(counted.take() == [3])

    let ratings = try catalog.setMediaItemRatings(counted.photos(), rating: .rejected).change
    #expect(counted.take() == [3])
    _ = try catalog.undo(.ratings(ratings))
    #expect(counted.take() == [3])

    let rome = KeywordChoice.new(KeywordPath(try KeywordName("Rome")), inside: nil)
    let added = try catalog.addKeywords([rome], moving: [], to: counted.photos())
    #expect(counted.take() == [3])
    let id = try #require(added.newKeywords.first?.id)
    _ = try catalog.removeKeyword(id, from: first)
    #expect(counted.take() == [1])
    let deleted = try catalog.deleteKeyword(id)
    #expect(counted.take() == [2])
    _ = try catalog.undo(.keywords(deleted))
    #expect(counted.take() == [2])
}

@Test func everyOtherChangeByTheUserCountsOnce() throws {
    let counted = try CountedCatalog()
    let catalog = counted.catalog
    func expectOne(_ change: () throws -> Void, _ comment: Comment) throws {
        try change()
        #expect(counted.take() == [1], comment)
    }
    let photo = Array(try counted.photos().prefix(1))
    let names = try ["Rome", "Italy"].map { KeywordChoice.new(KeywordPath(try KeywordName($0)), inside: nil) }
    let ids = try names.map { try #require(try catalog.addKeywords([$0], moving: [], to: photo).newKeywords.first?.id) }
    _ = counted.take()

    try expectOne({ _ = try catalog.renameKeyword(ids[0], to: KeywordName("Roma")) }, "keyword renamed")
    try expectOne({ _ = try catalog.moveKeyword(ids[0], into: ids[1]) }, "keyword moved")
    _ = try catalog.moveKeyword(ids[0], into: ids[1])
    #expect(counted.take() == [], "it is there already")
    try expectOne({ _ = try catalog.setFolderColorLabel(folderID: 1, label: .red) }, "folder labeled")
    let labeled = UndoableChange.folderLabels(FolderLabelChange(folders: [.init(folderID: 1, before: nil, after: .red)]))
    try expectOne({ _ = try catalog.undo(labeled) }, "that undone")
    try expectOne({ _ = try catalog.setLabelName(LabelName("Print"), for: .red) }, "label named")

    let red = try RuleTree(.label(.red))
    try expectOne({ _ = try catalog.createSmartCollection(named: CollectionName("Red"), rules: red) }, "created")
    try expectOne({ try catalog.renameSmartCollection(1, to: CollectionName("Best")) }, "renamed")
    try expectOne({ try catalog.setRules(RuleTree(.label(.blue)), ofSmartCollection: 1) }, "rules")
    try expectOne({ _ = try catalog.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil) }, "folder")
    try expectOne({ try catalog.moveSmartCollection(1, toFolder: 1) }, "moved")
    try expectOne({ try catalog.renameCollectionFolder(1, to: CollectionName("Travel")) }, "folder renamed")
    try expectOne({ try catalog.deleteSmartCollection(1) }, "deleted")
    try expectOne({
        try catalog.deleteCollectionFolder(1, expecting: CollectionFolderContents(folderIDs: [1], collectionIDs: []))
    }, "folder deleted")
}

/// Otherwise a first index or a renamed folder would lead to backups all day.
@Test func whatChidoriChangesItselfAndWhatFailsDoesNotCount() throws {
    let counted = try CountedCatalog()
    let catalog = counted.catalog
    let photos = try counted.photos()
    try catalog.upsertMediaItems([MediaItemDraft(
        volumeID: 1, folderID: 1, kind: .photo, path: RelativePath("Library/new.jpg"),
        metadata: .photo(PhotoMetadata(width: 10, height: 20)), fileSize: 1, modifiedAt: 1, dateAdded: 1)])
    try catalog.markMediaItemsMissing(ids: [1])
    let adopted = try catalog.applyRenameMoveAdoptions(
        markingMissingIDs: [],
        adoptions: [RenameMoveAdoption(item: photos[0])]
    )
    #expect(adopted.map(\.id) == [photos[0].id])

    #expect(throws: CatalogError.self) { try catalog.setFolderColorLabel(folderID: 99, label: .red) }
    #expect(throws: CatalogError.self) { try catalog.deleteSmartCollection(99) }
    #expect(throws: CatalogError.self) { try catalog.deleteKeyword(99) }
    // Nothing of the failed ones is left for the next change either.
    _ = try catalog.setMediaItemRatings(Array(photos.suffix(2)), rating: .stars(.five))
    #expect(counted.take() == [2])
}
