// Covers "Files that chidori can't show get no keywords" and the scenarios after it in
// features/labeling/keywords.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// The photo `a`, the video `b` and the unsupported file `c`, with the IDs 1 to 3.
private struct UnsupportedKeywordTest {
    let catalog: any CatalogStore & CatalogWriter & KeywordCatalog
    let root: RootFolder
    let keywords: PhotoKeywords
    let changes: UndoableChanges

    init(_ kind: CatalogKind) throws {
        catalog = try #require(try kind.make() as? any CatalogStore & CatalogWriter & KeywordCatalog)
        keywords = PhotoKeywords(catalog: catalog, writer: catalog)
        changes = UndoableChanges(store: catalog, keywords: catalog, writer: catalog, newlyAnnotated: { _ in })
        root = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")
        ))
        try save("a", .photo)
        try save("b", .video)
        try save("c", .unsupported)
    }

    /// Saves the same file as before, as a check of the folder does, or one with another size.
    func save(_ name: String, _ kind: MediaKind, size: Int64 = 100, isProvisional: Bool = false) throws {
        let metadata: TechnicalMetadata = switch kind {
        case .photo: .photo(try PhotoMetadata(width: 10, height: 20))
        case .video: .video(try VideoMetadata(width: 10, height: 20, durationMilliseconds: 1_000, codec: "h264"))
        case .unsupported: .unsupported
        }
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: root.volumeID, folderID: root.id, kind: kind, path: RelativePath("Library/\(name)"),
            metadata: metadata, fileSize: size, modifiedAt: 1_000, dateAdded: 1, isProvisional: isProvisional
        )])
    }

    func items(_ ids: Int64...) throws -> [MediaItem] { try catalog.mediaItems(ids: ids) }

    func names(_ id: Int64) throws -> [String] {
        let tree = try keywords.all()
        return try keywords.counts(ofSelection: [id]).onAll.keys.map {
            tree.path(of: $0).map(\.name.text).joined(separator: " > ")
        }.sorted()
    }
}

@Test(arguments: CatalogKind.allCases)
func onlyThePhotoAndTheVideoGetTheKeyword(kind: CatalogKind) async throws {
    let test = try UnsupportedKeywordTest(kind)
    let change = try await test.changes.addKeywords(
        test.keywords.choices(typed: "Italy > Rome"), to: test.items(1, 2, 3))
    #expect(change.photos.map(\.itemID) == [1, 2])
    #expect(change.leftOutCount == 1)
    #expect(try [1, 2, 3].map(test.names) == [["Italy > Rome"], ["Italy > Rome"], []])
    #expect(try test.items(1, 2, 3).map(\.hasKeywords) == [true, true, false])

    let undone = try #require(try await test.changes.undo())
    #expect(undone.undone.leftOutCount == 0, "undo leaves none out that never got it")
    #expect(try [1, 2, 3].map(test.names) == [[], [], []])

    let labeled = try await test.changes.setColorLabels(test.items(1, 2, 3), label: .red)
    #expect(labeled.map(\.colorLabel) == [.red, .red, .red])
}

/// Nothing at all happens, or the user would find a keyword elsewhere that no photo got.
@Test(arguments: CatalogKind.allCases)
func withoutAPhotoNothingIsMovedOrCreated(kind: CatalogKind) async throws {
    let test = try UnsupportedKeywordTest(kind)
    let rome = try #require(try test.keywords.add(typed: "Italy > Rome", to: test.items(1)).newKeywords.last)
    let before = try test.keywords.all()
    let travel = KeywordChoice.new(KeywordPath(try KeywordName("Travel")), inside: nil)
    await #expect(throws: CatalogError.noItemCanGetKeywords) {
        try await test.changes.addKeywords(
            [.existing(rome.id), .new(KeywordPath(try KeywordName("Boats")), inside: nil)],
            moving: [KeywordMove(rome.id, into: travel)], to: test.items(3))
    }
    #expect(try test.keywords.all() == before)
    #expect(try test.names(3).isEmpty)
    #expect(await test.changes.state == .init())

    // With a photo beside it, the move happens.
    let change = try await test.changes.addKeywords(
        [.existing(rome.id)], moving: [KeywordMove(rome.id, into: travel)], to: test.items(2, 3))
    #expect(change.moves.count == 1 && change.leftOutCount == 1)
    #expect(try [1, 2, 3].map(test.names) == [["Travel > Rome"], ["Travel > Rome"], []])
}

/// The window can be behind the catalog in both directions.
@Test(arguments: CatalogKind.allCases)
func whatTheCatalogHasDecidesWhoGetsAKeyword(kind: CatalogKind) throws {
    let test = try UnsupportedKeywordTest(kind)
    let shown = try test.items(1, 3)
    try test.save("a", .unsupported)
    try test.save("c", .photo)
    try #require(try test.items(1, 3).map(\.kind) == [.unsupported, .photo])
    #expect(throws: CatalogError.noItemCanGetKeywords) {
        try test.keywords.add(typed: "Rome", to: [shown[0]])
    }
    let change = try test.keywords.add(typed: "Rome", to: shown)
    #expect(change.photos.map(\.itemID) == [3])
    #expect(change.leftOutCount == 1)
}

/// A photo that has changed is the more important news.
@Test(arguments: CatalogKind.allCases)
func aMovedPhotoIsReportedBeforeUnsupportedFiles(kind: CatalogKind) throws {
    let test = try UnsupportedKeywordTest(kind)
    let shown = try test.items(3)
    try test.catalog.markMediaItemsMissing(ids: [3])
    _ = try test.catalog.adoptMissingMediaItem(shown[0].copy(path: RelativePath("Library/z")))
    #expect(throws: CatalogError.mediaItemMoved(3)) { try test.keywords.add(typed: "Rome", to: shown) }
}

@Test(arguments: CatalogKind.allCases)
func aPhotoThatIsUnsupportedForAWhileKeepsItsKeywords(kind: CatalogKind) async throws {
    let test = try UnsupportedKeywordTest(kind)
    let rome = try #require(try test.keywords.add(typed: "Rome", to: test.items(1)).newKeywords.first)
    try test.save("a", .unsupported)
    try #require(try test.items(1).map(\.kind) == [.unsupported])
    #expect(try test.names(1) == ["Rome"])

    let removed = try await test.changes.removeKeyword(rome.id, from: test.items(1))
    #expect(removed.photos.map(\.itemID) == [1])
    for step in 1...2 {
        #expect(try test.names(1).isEmpty, "\(step)")
        #expect(try await test.changes.undo()?.undone.leftOutCount == 0, "\(step)")
        #expect(try test.names(1) == ["Rome"], "\(step)")
        if step == 1 { #expect(try await test.changes.redo()?.undone.leftOutCount == 0) }
    }
    try test.save("a", .photo)
    #expect(try test.items(1).map(\.kind) == [.photo])
    #expect(try test.names(1) == ["Rome"])
}

/// The user gave it the keyword while it was a photo, and undoes and redoes that later.
@Test(arguments: CatalogKind.allCases)
func addingAKeywordIsUndoneAndRedoneOnAFileThatIsUnsupportedByNow(kind: CatalogKind) async throws {
    let test = try UnsupportedKeywordTest(kind)
    _ = try await test.changes.addKeywords(test.keywords.choices(typed: "Rome"), to: test.items(1))
    try test.save("a", .unsupported)
    _ = try await test.changes.undo()
    #expect(try test.names(1).isEmpty)
    #expect(try await test.changes.redo()?.undone.leftOutCount == 0)
    #expect(try test.names(1) == ["Rome"])
}

/// The messages call them files and not photos.
@Test(arguments: CatalogKind.allCases)
func aChangeCountsTheUnsupportedFilesThatItReached(kind: CatalogKind) async throws {
    let test = try UnsupportedKeywordTest(kind)
    let rome = try #require(try test.keywords.add(typed: "Rome", to: test.items(1, 2)).newKeywords.first)
    try test.save("a", .unsupported)
    let removed = try await test.changes.removeKeyword(rome.id, from: test.items(1, 2, 3))
    #expect(removed.photos.count == 2 && removed.otherCount == 1)
    for isUndo in [true, false] {
        let undone = try #require(try await isUndo ? test.changes.undo() : test.changes.redo()).undone
        #expect(undone.change.photoCount == 2 && undone.change.otherCount == 1, "\(isUndo)")
        #expect(undone.leftOutCount == 0 && undone.leftOutOtherCount == 0, "\(isUndo)")
    }
    // Another file by now.
    try test.save("a", .unsupported, size: 200)
    let undone = try #require(try await test.changes.undo()).undone
    #expect(undone.change.itemIDs == [2] && undone.change.otherCount == 0)
    #expect(undone.leftOutCount == 1 && undone.leftOutOtherCount == 1)
}

/// The file is the same, but what it lost is gone.
@Test(arguments: CatalogKind.allCases)
func anUnsupportedFileWhoseKeywordIsGoneIsCountedAsLeftOut(kind: CatalogKind) async throws {
    let test = try UnsupportedKeywordTest(kind)
    let rome = try #require(try test.keywords.add(typed: "Rome", to: test.items(1, 2)).newKeywords.first)
    try test.save("a", .unsupported)
    _ = try await test.changes.removeKeyword(rome.id, from: test.items(1, 2))
    _ = try test.catalog.deleteKeyword(rome.id)
    let undone = try #require(try await test.changes.undo()).undone
    #expect(undone.leftOutCount == 2 && undone.leftOutOtherCount == 1)
}

@Test(arguments: CatalogKind.allCases)
func aMovedUnsupportedFileTakesItsKeywordsAlong(kind: CatalogKind) throws {
    let test = try UnsupportedKeywordTest(kind)
    _ = try test.keywords.add(typed: "Rome", to: test.items(1))
    try test.save("a", .unsupported)
    // Found in its new place before chidori recognized it, and given another keyword there.
    try test.save("z", .photo, isProvisional: true)
    let new = try #require(try test.catalog.mediaItems(inFolder: test.root.id).first { $0.displayName == "z" })
    _ = try test.keywords.add(typed: "Family", to: [new])
    try test.save("z", .unsupported, isProvisional: true)
    let old = try #require(try test.items(1).first)
    let provisional = try #require(try test.catalog.mediaItems(ids: [new.id]).first)
    let moved = try #require(old.takingOver(provisional))
    let adopted = try test.catalog.applyRenameMoveAdoptions(
        markingMissingIDs: [1], adoptions: [RenameMoveAdoption(item: moved, removeProvisionalID: new.id)])
    #expect(adopted.map(\.kind) == [.unsupported])
    #expect(try test.names(1) == ["Family", "Rome"])
}

@Test(arguments: CatalogKind.allCases)
func unsupportedFilesAreCountedApart(kind: CatalogKind) throws {
    let test = try UnsupportedKeywordTest(kind)
    let rome = try #require(try test.keywords.add(typed: "Rome", to: test.items(1)).newKeywords.first)
    try test.save("c", .photo)
    let family = try #require(try test.keywords.add(typed: "Rome, Family", to: test.items(3)).newKeywords.first)
    try test.save("c", .unsupported)
    #expect(try test.keywords.counts(ofSelection: [1, 2, 3, 99]) == KeywordCounts(
        photoCount: 2, otherCount: 1, onPhotos: [rome.id: 1], onOthers: [rome.id: 1, family.id: 1]))
    #expect(try test.keywords.counts(ofSelection: [1, 2, 3]).onAll == [rome.id: 2, family.id: 1])
    #expect(try test.keywords.counts(ofSelection: [3]) == KeywordCounts(
        otherCount: 1, onOthers: [rome.id: 1, family.id: 1]))
    #expect(try test.keywords.counts(ofSelection: []) == KeywordCounts())
}
