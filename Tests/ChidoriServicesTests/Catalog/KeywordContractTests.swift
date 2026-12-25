// Covers features/labeling/keywords.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Four photos in the root folder, `a.jpg` to `d.jpg`, with the IDs 1 to 4.
private struct KeywordCatalogTest {
    let catalog: any CatalogStore & CatalogWriter & KeywordCatalog
    let root: RootFolder
    let keywords: PhotoKeywords

    init(_ kind: CatalogKind) throws {
        // Both kinds have the keywords too.
        catalog = try #require(try kind.make() as? any CatalogStore & CatalogWriter & KeywordCatalog)
        keywords = PhotoKeywords(catalog: catalog, writer: catalog)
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

    func items(_ ids: Int64...) throws -> [MediaItem] { try catalog.mediaItems(ids: ids) }

    /// The keywords of an item, each with those it is nested in.
    func names(_ id: Int64) throws -> Set<String> {
        let tree = try keywords.all()
        return Set(try keywords.counts(ofSelection: [id]).onAll.keys.map {
            tree.path(of: $0).map(\.name.text).joined(separator: " > ")
        })
    }

    /// Everything that a refused change must leave as it was.
    func state() throws -> [String] {
        try ["\(keywords.all().keywords)"] + catalog.mediaItems(inFolder: root.id).map { "\($0) \(try names($0.id).sorted())" }
    }
}

@Test(arguments: CatalogKind.allCases)
func typedKeywordsAreCreatedAndGivenToAllPhotos(kind: CatalogKind) throws {
    let test = try KeywordCatalogTest(kind)
    let change = try test.keywords.add(typed: "Italy > Rome, Family", to: test.items(1, 2))

    #expect(change.kind == .added)
    try #require(change.newKeywords.map(\.name.text) == ["Italy", "Rome", "Family"])
    #expect(change.newKeywords.map(\.parentID) == [nil, change.newKeywords[0].id, nil])
    // Italy is only implied.
    let given = [change.newKeywords[1].id, change.newKeywords[2].id]
    #expect(change.photos == [1, 2].map { .init(itemID: $0, fileSize: 100, modifiedAt: 1_000, keywordIDs: given) })
    #expect(try test.names(1) == ["Italy > Rome", "Family"])
    #expect(try test.names(3).isEmpty)
    #expect(try test.keywords.counts(ofSelection: [1, 2, 3, 99]).onAll == [given[0]: 2, given[1]: 2])
    #expect(try test.keywords.counts(ofSelection: []).onAll.isEmpty)
    #expect(try test.items(1, 2, 3).map(\.hasKeywords) == [true, true, false])
}

@Test(arguments: CatalogKind.allCases)
func aChangeReturnsOnlyWhatItReallyChanged(kind: CatalogKind) throws {
    let test = try KeywordCatalogTest(kind)
    let rome = try #require(try test.keywords.add(typed: "Rome", to: test.items(1)).newKeywords.first)

    let second = try test.keywords.add(typed: "rome, Family, ROME", to: test.items(1, 2))
    let family = try #require(second.newKeywords.first)
    #expect(second.newKeywords.map(\.name.text) == ["Family"])
    #expect(second.photos.map(\.itemID) == [1, 2])
    #expect(second.photos.map(\.keywordIDs) == [[family.id], [rome.id, family.id]])
    #expect(try test.keywords.add(typed: "Rome", to: test.items(1, 2))
        == KeywordChange(.added, matchCount: second.matchCount))

    let removed = try test.keywords.remove(rome.id, from: test.items(2, 3))
    #expect(removed == KeywordChange(.removed, photos: [
        .init(itemID: 2, fileSize: 100, modifiedAt: 1_000, keywordIDs: [rome.id]),
    ], matchCount: second.matchCount))
    #expect(try test.names(1) == ["Rome", "Family"])
    #expect(try test.names(2) == ["Family"])
    // Nobody has it, but it stays a keyword.
    _ = try test.keywords.remove(rome.id, from: test.items(1))
    _ = try test.keywords.remove(family.id, from: test.items(1))
    #expect(try test.keywords.all().keyword(id: rome.id) == rome)
    #expect(try test.items(1).map(\.hasKeywords) == [false])
}

@Test(arguments: CatalogKind.allCases)
func removingANestedKeywordLeavesItsParent(kind: CatalogKind) throws {
    let test = try KeywordCatalogTest(kind)
    let rome = try #require(try test.keywords.add(typed: "Italy > Rome", to: test.items(1)).newKeywords.last)
    _ = try test.keywords.add(typed: "Italy", to: test.items(1))
    #expect(try test.names(1) == ["Italy", "Italy > Rome"])
    _ = try test.keywords.remove(rome.id, from: test.items(1))
    #expect(try test.names(1) == ["Italy"])
}

@Test(arguments: CatalogKind.allCases)
func aTypedNameFindsTheKeywordWhereverItIs(kind: CatalogKind) throws {
    let test = try KeywordCatalogTest(kind)
    _ = try test.keywords.add(typed: "Italy > Food", to: test.items(1))
    #expect(try test.keywords.add(typed: "food", to: test.items(2)).newKeywords.isEmpty)
    #expect(try test.names(2) == ["Italy > Food"])

    // The user picks a new one from the list although the name exists elsewhere.
    let food = KeywordPath(try KeywordName("Food"))
    let new = try #require(try test.keywords.add([.new(food, inside: nil)], to: test.items(3)).newKeywords.first)
    #expect(try test.names(3) == ["Food"])

    // One name that is new and two to pick, all at once.
    let before = try test.state()
    let choices = [try #require(try test.keywords.all().keywords.first { $0 != new && $0.name == new.name }).id, new.id]
    let read = try test.keywords.all().read(KeywordPath.list(in: "Family, food > Pizza, FOOD"))
    let several = choices.map(KeywordChoice.existing)
    let family = KeywordChoice.new(KeywordPath(try KeywordName("Family")), inside: nil)
    let pizza = [try KeywordName("Pizza")]
    #expect(read.parts == [family, nil, nil])
    #expect(read.questions.map(\.answers) == Array(repeating: several.map(KeywordAnswer.use), count: 2))
    #expect(try test.state() == before)
    let change = try test.keywords.add([family, several[0].followed(by: pizza), several[1]], to: test.items(4))
    #expect(change.newKeywords.map(\.name.text) == ["Family", "Pizza"])
    #expect(try test.names(4) == ["Family", "Italy > Food > Pizza", "Food"])
}

@Test(arguments: CatalogKind.allCases)
func aNameCreatedEarlierInTheSameTextIsUsed(kind: CatalogKind) throws {
    let test = try KeywordCatalogTest(kind)
    let change = try test.keywords.add(typed: "Italy > Rome, rome, Rome > Forum", to: test.items(1))
    #expect(change.newKeywords.map(\.name.text) == ["Italy", "Rome", "Forum"])
    #expect(try test.names(1) == ["Italy > Rome", "Italy > Rome > Forum"])
}

/// Both lists were made before either keyword existed.
@Test(arguments: CatalogKind.allCases)
func aNewKeywordThatExistsByNowIsUsed(kind: CatalogKind) throws {
    let test = try KeywordCatalogTest(kind)
    let change = try test.keywords.add(typed: "Italy > Rome, ITALY > Pisa", to: test.items(1))
    #expect(change.newKeywords.map(\.name.text) == ["Italy", "Rome", "Pisa"])
    #expect(try test.names(1) == ["Italy > Rome", "Italy > Pisa"])
    let rome = KeywordPath(try KeywordName("italy"), [try KeywordName("rome")])
    #expect(try test.keywords.add([.new(rome, inside: nil)], to: test.items(2)).newKeywords.isEmpty)
    #expect(try test.names(2) == ["Italy > Rome"])
}

@Test(arguments: CatalogKind.allCases)
func nothingIsCreatedWithoutPhotosOrFromInvalidText(kind: CatalogKind) throws {
    let test = try KeywordCatalogTest(kind)
    let before = try test.state()
    #expect(try test.keywords.add(typed: "Rome", to: []) == KeywordChange(.added))
    #expect(try test.keywords.add(typed: " , ", to: test.items(1)) == KeywordChange(.added))
    #expect(throws: KeywordTextError.incompletePath) { try test.keywords.add(typed: "Rome, Italy >", to: test.items(1)) }
    for choice in [KeywordChoice.existing(99), .new(KeywordPath(try KeywordName("Rome")), inside: 99)] {
        #expect(throws: CatalogError.keywordNotFound(99)) {
            let paris = KeywordChoice.new(KeywordPath(try KeywordName("Paris")), inside: nil)
            _ = try test.keywords.add([paris, choice], to: test.items(1))
        }
    }
    #expect(throws: CatalogError.keywordNotFound(99)) { try test.keywords.remove(99, from: test.items(1)) }
    #expect(try test.state() == before)
}

/// One photo of a selection isn't the one that the window showed.
@Test(arguments: CatalogKind.allCases, ["other size", "other time", "renamed", "gone"])
func aChangeIsRefusedForAllPhotosIfOneIsNotTheSame(kind: CatalogKind, change: String) throws {
    let test = try KeywordCatalogTest(kind)
    let rome = try #require(try test.keywords.add(typed: "Rome", to: test.items(1)).newKeywords.first)
    var shown = try test.items(1, 2)
    var expected = CatalogError.mediaItemMoved(2)
    switch change {
    case "other size": try test.save("b", size: 200)
    case "other time": try test.save("b", modifiedAt: 9_000)
    case "renamed":
        try test.catalog.markMediaItemsMissing(ids: [2])
        _ = try test.catalog.adoptMissingMediaItem(shown[1].copy(path: RelativePath("Library/z.jpg")))
    default:
        shown[1] = try MediaItem(
            id: 77, volumeID: 1, folderID: 1, kind: .unsupported, path: RelativePath("Library/b.jpg"),
            metadata: .unsupported, fileSize: 1, modifiedAt: 1, dateAdded: 1, contentFingerprint: nil
        )
        expected = .mediaItemNotFound(77)
    }
    let before = try test.state()
    #expect(throws: expected) { try test.keywords.add(typed: "Paris > Louvre", to: shown) }
    #expect(throws: expected) { try test.keywords.remove(rome.id, from: shown) }
    // No keyword is left over either.
    #expect(try test.state() == before)
}

/// It still stands for its photo.
@Test(arguments: CatalogKind.allCases)
func aMissingPhotoCanGetAndLoseKeywords(kind: CatalogKind) throws {
    let test = try KeywordCatalogTest(kind)
    let shown = try test.items(1)
    try test.catalog.markMediaItemsMissing(ids: [1])
    let rome = try #require(try test.keywords.add(typed: "Rome", to: shown).newKeywords.first)
    #expect(try test.items(1).map { [$0.isMissing, $0.hasKeywords] } == [[true, true]])
    #expect(try test.keywords.remove(rome.id, from: shown).photos.map(\.itemID) == [1])
}
