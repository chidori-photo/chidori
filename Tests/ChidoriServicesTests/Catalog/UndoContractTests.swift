// Covers features/labeling/undo.feature.
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Remembers which photos `UndoableChanges` called newly annotated, one list for each call.
final class NewlyAnnotated: Sendable {
    private let calls = Mutex<[[Int64]]>([])

    func add(_ itemIDs: [Int64]) { calls.withLock { $0.append(itemIDs) } }

    /// The calls since the last time this was asked.
    func take() -> [[Int64]] {
        calls.withLock { calls in
            defer { calls = [] }
            return calls
        }
    }
}

/// Four photos in the root folder, `a.jpg` to `d.jpg`, with the IDs 1 to 4.
struct UndoTest {
    let catalog: any CatalogStore & CatalogWriter & KeywordCatalog
    let root: RootFolder
    let keywords: PhotoKeywords
    let changes: UndoableChanges
    let newlyAnnotated = NewlyAnnotated()

    init(_ kind: CatalogKind, eventLog: EventLog? = nil) throws {
        catalog = try #require(try kind.make() as? any CatalogStore & CatalogWriter & KeywordCatalog)
        keywords = PhotoKeywords(catalog: catalog, writer: catalog)
        changes = UndoableChanges(
            keywords: catalog, writer: catalog, eventLog: eventLog, newlyAnnotated: newlyAnnotated.add)
        root = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")
        ))
        for name in ["a", "b", "c", "d"] { try save(name) }
    }

    func save(_ name: String, size: Int64 = 100, modifiedAt: Int64 = 1_000) throws {
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: root.volumeID, folderID: root.id, kind: .photo, path: RelativePath("Library/\(name).jpg"),
            metadata: .photo(PhotoMetadata(width: 10, height: 20)), fileSize: size, modifiedAt: modifiedAt, dateAdded: 1
        )])
    }

    /// Gives an item the same file with another size or time. Only an item without
    /// a label or keywords takes that over in a rescan, so this uses the fingerprint.
    func rewrite(_ id: Int64, size: Int64? = nil, modifiedAt: Int64? = nil) throws {
        let item = try #require(try catalog.mediaItems(ids: [id]).first)
        try catalog.markMediaItemsMissing(ids: [id])
        _ = try catalog.adoptMissingMediaItem(MediaItem(
            id: id, volumeID: item.volumeID, folderID: item.folderID, kind: item.kind, path: item.path,
            metadata: item.metadata, fileSize: size ?? item.fileSize, modifiedAt: modifiedAt ?? item.modifiedAt,
            dateAdded: item.dateAdded, contentFingerprint: nil
        ))
    }

    func items(_ ids: Int64...) throws -> [MediaItem] { try catalog.mediaItems(ids: ids) }

    func label(_ label: Label?, _ ids: Int64...) async throws {
        _ = try await changes.setColorLabels(catalog.mediaItems(ids: ids), label: label)
    }

    @discardableResult
    func add(_ typed: String, to ids: Int64...) async throws -> KeywordChange {
        try await changes.addKeywords(keywords.choices(typed: typed), to: catalog.mediaItems(ids: ids))
    }

    /// The label and the keywords of each photo, and all keywords with their IDs.
    func state() throws -> [String] {
        let tree = try keywords.all()
        return try catalog.mediaItems(inFolder: root.id).sorted { $0.id < $1.id }.map { item in
            let names = try keywords.counts(ofSelection: [item.id]).onAll.keys.map {
                tree.path(of: $0).map(\.name.text).joined(separator: " > ")
            }
            #expect(item.hasKeywords == !names.isEmpty)
            return ([item.colorLabel?.rawValue ?? "none"] + names.sorted()).joined(separator: ", ")
        } + tree.keywords.map { "\($0.id) \($0.name.text) in \($0.parentID ?? 0)" }.sorted()
    }
}

@Test(arguments: CatalogKind.allCases)
func undoingALabelRestoresTheOneEachPhotoHad(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.label(.red, 1)
    try await test.label(.green, 2)
    let before = try test.state()
    try await test.label(.green, 1, 2, 3)
    let after = try test.state()
    #expect(await test.changes.state == .init(undo: .setLabel(.green)))

    let undone = try #require(try await test.changes.undo())
    #expect(try test.state() == before)
    #expect(undone.action == .setLabel(.green))
    #expect(undone.undone.leftOutCount == 0)
    // Photo 2 was green all along.
    #expect(undone.undone.change.itemIDs == [1, 3])
    #expect(undone.undone.change.itemIDsWithNewAnnotation == [1])

    let redone = try #require(try await test.changes.redo())
    #expect(try test.state() == after)
    #expect(redone.undone.change.itemIDsWithNewAnnotation == [1, 3])
    try await test.label(nil, 1, 4)
    #expect(await test.changes.state == .init(undo: .removeLabel))
    _ = try await test.changes.undo()
    #expect(try test.state() == after)
}

@Test(arguments: CatalogKind.allCases)
func undoingAKeywordLeavesItWithThePhotosThatHadItBefore(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Rome", to: 1)
    let before = try test.state()
    try await test.add("Rome, Family", to: 1, 2)
    let after = try test.state()
    #expect(await test.changes.state.undo == .addKeywords(count: 2))

    let undone = try #require(try await test.changes.undo())
    #expect(try test.state() == before)
    #expect(undone.undone.change.itemIDs == [1, 2])
    #expect(undone.undone.change.itemIDsWithNewAnnotation.isEmpty)
    let redone = try #require(try await test.changes.redo())
    #expect(try test.state() == after)
    #expect(redone.undone.change.itemIDsWithNewAnnotation == [1, 2])
}

@Test(arguments: CatalogKind.allCases)
func undoingTheRemovalOfAKeywordGivesItBack(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let rome = try #require(try await test.add("Rome", to: 1, 2).newKeywords.first)
    let before = try test.state()
    _ = try await test.changes.removeKeyword(rome.id, from: test.items(1, 3))
    #expect(await test.changes.state.undo == .removeKeyword)
    let undone = try #require(try await test.changes.undo())
    #expect(try test.state() == before)
    #expect(undone.undone.change.itemIDsWithNewAnnotation == [1])
}

@Test(arguments: CatalogKind.allCases)
func newKeywordsAreRemovedAndComeBackWithTheirIDs(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let before = try test.state()
    let new = try await test.add("Italy > Rome > Forum", to: 1).newKeywords
    let after = try test.state()
    try await test.add("Forum", to: 2)

    _ = try await test.changes.undo()
    let undone = try #require(try await test.changes.undo())
    #expect(try test.state() == before)
    #expect(undone.undone.change == .keywords(KeywordChange(.removed, photos: [
        .init(itemID: 1, fileSize: 100, modifiedAt: 1_000, keywordIDs: [new[2].id]),
    ], deletedKeywords: new)))
    _ = try await test.changes.redo()
    #expect(try test.state() == after)
    // This step names a keyword that was gone meanwhile.
    _ = try await test.changes.redo()
    #expect(try test.keywords.counts(ofSelection: [1, 2]).onAll == [new[2].id: 2])
}

/// The photo with the second change can't be undone, so it still uses the keyword.
@Test(arguments: CatalogKind.allCases, ["Italy", "Italy > Rome"])
func aNewKeywordThatIsStillUsedStays(kind: CatalogKind, second: String) async throws {
    let test = try UndoTest(kind)
    let italy = try #require(try await test.add("Italy", to: 1).newKeywords.first)
    try await test.add(second, to: 2)
    try test.rewrite(2, size: 200)
    #expect(try await test.changes.undo()?.undone.leftOutCount == 1)
    let undone = try #require(try await test.changes.undo())
    #expect(undone.undone.change.itemIDs == [1])
    #expect(try test.keywords.all().keyword(id: italy.id) == italy)
    #expect(try test.keywords.counts(ofSelection: [1]).onAll.isEmpty)
    #expect(try test.keywords.counts(ofSelection: [2]).onAll.count == 1)
    _ = try await test.changes.redo()
    #expect(try test.keywords.counts(ofSelection: [1]).onAll == [italy.id: 1])
}

@Test(arguments: CatalogKind.allCases)
func undoRedoAndUndoAgainRestoreEveryStep(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    var states = [try test.state()]
    try await test.label(.red, 1, 2)
    states.append(try test.state())
    try await test.add("Italy > Rome", to: 2, 3)
    states.append(try test.state())
    try await test.label(.blue, 2, 4)
    states.append(try test.state())
    for _ in 1...3 {
        for expected in states.dropLast().reversed() {
            #expect(try await test.changes.undo()?.undone.leftOutCount == 0)
            #expect(try test.state() == expected)
        }
        #expect(try await test.changes.undo() == nil)
        for expected in states.dropFirst() {
            #expect(try await test.changes.redo()?.undone.leftOutCount == 0)
            #expect(try test.state() == expected)
        }
        #expect(try await test.changes.redo() == nil)
    }
}

@Test(arguments: CatalogKind.allCases)
func aNewChangeEndsRedo(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Rome", to: 1)
    try await test.label(.red, 1)
    _ = try await test.changes.undo()
    _ = try await test.changes.undo()
    // Neither of these changes anything, and the last one is refused.
    try await test.label(nil, 1)
    _ = try await test.changes.addKeywords([], to: test.items(1))
    await #expect(throws: CatalogError.keywordNotFound(99)) {
        try await test.changes.removeKeyword(99, from: test.items(1))
    }
    #expect(await test.changes.state == .init(redo: .addKeywords(count: 1), isAfterEmptyChange: true))

    try await test.add("Rome", to: 2)
    let after = try test.state()
    #expect(await test.changes.state == .init(undo: .addKeywords(count: 1)))
    #expect(try await test.changes.redo() == nil)
    #expect(try test.state() == after)
}

/// The older change stays the one that undo takes back, and undo can tell that it is older.
@Test(arguments: CatalogKind.allCases, ["same label", "no label", "add keyword", "remove keyword"])
func aChangeThatChangedNothingLeavesNoStep(kind: CatalogKind, change: String) async throws {
    let test = try UndoTest(kind)
    let rome = try #require(try await test.add("Rome", to: 1, 2).newKeywords.first)
    try await test.label(.red, 1, 2)
    try await test.label(.blue, 4)
    let before = try test.state()
    switch change {
    case "same label": try await test.label(.red, 1, 2)
    case "no label": try await test.label(nil, 3)
    case "add keyword": try await test.add("Rome", to: 1, 2)
    default: _ = try await test.changes.removeKeyword(rome.id, from: test.items(3, 4))
    }
    #expect(try test.state() == before)
    #expect(await test.changes.state == .init(undo: .setLabel(.blue), isAfterEmptyChange: true))
    let undone = try #require(try await test.changes.undo())
    #expect(undone.action == .setLabel(.blue))
    #expect(try test.items(1, 2, 3, 4).map(\.colorLabel) == [.red, .red, nil, nil])
    #expect(await test.changes.state == .init(undo: .setLabel(.red), redo: .setLabel(.blue)))
}

/// The two photos are changed in one step.
@Test(arguments: CatalogKind.allCases, [(Int64(200), Int64(1_000)), (100, 2_000)])
func photosWithAnotherFileAreLeftOutAndCounted(kind: CatalogKind, file: (size: Int64, modifiedAt: Int64)) async throws {
    let test = try UndoTest(kind)
    try await test.label(.red, 1, 2)
    try await test.add("Rome", to: 1, 2)
    try test.rewrite(2, size: file.size, modifiedAt: file.modifiedAt)
    let before = try test.state()

    for _ in 1...2 {
        let undone = try #require(try await test.changes.undo())
        #expect(undone.undone.leftOutCount == 1)
        #expect(undone.undone.change.itemIDs == [1])
    }
    #expect(try Array(test.state().prefix(2)) == ["none", "red, Rome"])
    // Redo doesn't try the one that was left out.
    #expect(try await test.changes.redo()?.undone.leftOutCount == 0)
    #expect(try await test.changes.redo()?.undone.leftOutCount == 0)
    #expect(try test.state() == before)
}

/// The time on a copied-back file can lose what is below a second.
@Test(arguments: CatalogKind.allCases)
func aPhotoWithTheSameSecondIsTheSame(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.label(.red, 1)
    try test.rewrite(1, modifiedAt: 1_999)
    #expect(try await test.changes.undo()?.undone.leftOutCount == 0)
    #expect(try test.items(1).map(\.colorLabel) == [nil])
}

@Test(arguments: CatalogKind.allCases)
func missingAndMovedPhotosGetBackWhatTheyHad(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let before = try test.state()
    try await test.label(.red, 1, 2)
    try await test.add("Rome", to: 1, 2)
    let moved = try #require(try test.items(2).first).copy(path: RelativePath("Library/z.jpg"))
    try test.catalog.markMediaItemsMissing(ids: [1, 2])
    _ = try test.catalog.adoptMissingMediaItem(moved)
    for _ in 1...2 {
        #expect(try await test.changes.undo()?.undone.leftOutCount == 0)
    }
    #expect(try test.state() == before)
    #expect(try test.items(1, 2).map(\.isMissing) == [true, false])
}

@Test func aFailedUndoChangesNothingAndCanBeTriedAgain() async throws {
    let test = try UndoTest(.grdb)
    let database = try #require(test.catalog as? CatalogDatabase)
    let before = try test.state()
    try await test.label(.red, 1, 2)
    try await test.add("Italy > Rome", to: 1, 2)
    let after = try test.state()
    // Fails in the middle, after the first photo was written.
    func breakWrites(_ isBroken: Bool) throws {
        try database.write { db in
            try db.execute(sql: isBroken ? """
                CREATE TRIGGER broken_keywords BEFORE DELETE ON media_item_keywords WHEN OLD.item_id = 2
                BEGIN SELECT RAISE(ABORT, 'broken'); END;
                CREATE TRIGGER broken_labels BEFORE UPDATE ON media_items WHEN OLD.id = 2
                BEGIN SELECT RAISE(ABORT, 'broken'); END;
                """ : "DROP TRIGGER broken_keywords; DROP TRIGGER broken_labels;")
        }
    }
    #expect(test.newlyAnnotated.take() == [[1, 2], [1, 2]])
    try breakWrites(true)
    await #expect(throws: CatalogError.storageFailure) { try await test.changes.undo() }
    #expect(test.newlyAnnotated.take().isEmpty)
    #expect(try test.state() == after)
    #expect(await test.changes.state == .init(undo: .addKeywords(count: 1)))
    try breakWrites(false)
    _ = try await test.changes.undo()
    try breakWrites(true)
    await #expect(throws: CatalogError.storageFailure) { try await test.changes.undo() }
    #expect(await test.changes.state == .init(undo: .setLabel(.red), redo: .addKeywords(count: 1)))
    try breakWrites(false)
    _ = try await test.changes.undo()
    #expect(try test.state() == before)
}

/// Photo 1 is missing, and the new item 5 at another place turns out to be the same one.
@Test(arguments: CatalogKind.allCases)
func whatAMatchBroughtStays(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try test.catalog.upsertMediaItems([MediaItemDraft(
        volumeID: test.root.volumeID, folderID: test.root.id, kind: .photo, path: RelativePath("Library/new.jpg"),
        metadata: .photo(PhotoMetadata(width: 10, height: 20)), fileSize: 100, modifiedAt: 1_000, dateAdded: 1,
        isProvisional: true
    )])
    let moved = try #require(try test.items(1).first).copy(path: RelativePath("Library/new.jpg"))
    try await test.label(.red, 5)
    try await test.add("Rome", to: 5)
    try await test.label(.red, 1, 2)
    try await test.add("Rome, Family", to: 1, 2)
    try test.catalog.markMediaItemsMissing(ids: [1])
    let adopted = try test.catalog.applyRenameMoveAdoptions(
        markingMissingIDs: [], adoptions: [RenameMoveAdoption(item: moved, removeProvisionalID: 5)])
    #expect(adopted.map(\.id) == [1])

    let keywords = try #require(try await test.changes.undo())
    #expect(keywords.undone.leftOutCount == 1)
    #expect(keywords.undone.change.itemIDs == [1, 2])
    let labels = try #require(try await test.changes.undo())
    #expect(labels.undone.leftOutCount == 1)
    #expect(labels.undone.change.itemIDs == [2])
    #expect(try Array(test.state().prefix(2)) == ["red, Rome", "none"])
}

/// The caller saw neither with a label, rating or keyword, and didn't look for what matters then.
@Test(arguments: CatalogKind.allCases, ["label", "rating", "keyword", "nothing"])
func aMatchThatMayMoveNothingIsRefusedOnceThereIsSomething(kind: CatalogKind, gift: String) async throws {
    for receiver: Int64 in [1, 5] {
        let test = try UndoTest(kind)
        try test.catalog.upsertMediaItems([MediaItemDraft(
            volumeID: test.root.volumeID, folderID: test.root.id, kind: .photo, path: RelativePath("Library/new.jpg"),
            metadata: .photo(PhotoMetadata(width: 10, height: 20)), fileSize: 100, modifiedAt: 1_000, dateAdded: 1,
            isProvisional: true
        )])
        let moved = try #require(try test.items(1).first).copy(path: RelativePath("Library/new.jpg"))
        try test.catalog.markMediaItemsMissing(ids: [1])
        switch gift {
        case "label": try await test.label(.red, receiver)
        case "rating": _ = try test.catalog.setMediaItemRatings(test.items(receiver), rating: .rejected)
        case "keyword": try await test.add("Rome", to: receiver)
        default: break
        }
        let before = try test.items(1, 5)
        let adopted = try test.catalog.applyRenameMoveAdoptions(markingMissingIDs: [], adoptions: [
            RenameMoveAdoption(item: moved, removeProvisionalID: 5, mayMoveAnnotations: false),
        ])
        #expect(adopted.map(\.id) == (gift == "nothing" ? [1] : []))
        if gift != "nothing" { #expect(try test.items(1, 5) == before) }
    }
}

/// The match of photo 1 is saved together with another one, which fails.
@Test(arguments: CatalogKind.allCases)
func aMatchThatWasNotSavedBroughtNothing(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try test.catalog.upsertMediaItems([MediaItemDraft(
        volumeID: test.root.volumeID, folderID: test.root.id, kind: .photo, path: RelativePath("Library/new.jpg"),
        metadata: .photo(PhotoMetadata(width: 10, height: 20)), fileSize: 100, modifiedAt: 1_000, dateAdded: 1,
        isProvisional: true
    )])
    let before = try test.state()
    try await test.add("Rome", to: 5)
    try await test.add("Rome", to: 1)
    try test.catalog.markMediaItemsMissing(ids: [1])
    let old = try #require(try test.items(1).first)
    let moved = try MediaItem(
        id: 1, volumeID: old.volumeID, folderID: old.folderID, kind: old.kind, path: RelativePath("Library/new.jpg"),
        metadata: old.metadata, fileSize: old.fileSize, modifiedAt: old.modifiedAt, dateAdded: old.dateAdded,
        contentFingerprint: nil)
    let unknown = try MediaItem(
        id: 99, volumeID: old.volumeID, folderID: old.folderID, kind: old.kind, path: RelativePath("Library/z.jpg"),
        metadata: old.metadata, fileSize: 1, modifiedAt: 1, dateAdded: 1, contentFingerprint: nil)
    #expect(throws: CatalogError.mediaItemNotFound(99)) {
        try test.catalog.applyRenameMoveAdoptions(markingMissingIDs: [], adoptions: [
            RenameMoveAdoption(item: moved, removeProvisionalID: 5), RenameMoveAdoption(item: unknown),
        ])
    }
    #expect(try await test.changes.undo()?.undone.leftOutCount == 0)
    #expect(try await test.changes.undo()?.undone.leftOutCount == 0)
    #expect(try test.state() == before)
}

/// Something else than `UndoableChanges` gave the photo this label.
@Test(arguments: CatalogKind.allCases)
func aLabelThatTheStepDidNotSetStays(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.label(.red, 1, 2, 3)
    _ = try test.catalog.setMediaItemColorLabels(test.items(1), label: .green)
    _ = try test.catalog.setMediaItemColorLabels(test.items(2), label: nil)
    let undone = try #require(try await test.changes.undo())
    // Photo 2 has what it had before anyway, so it counts neither way.
    #expect(undone.undone.leftOutCount == 1)
    #expect(undone.undone.change.itemIDs == [3])
    #expect(try test.items(1, 2, 3).map(\.colorLabel) == [.green, nil, nil])
}
