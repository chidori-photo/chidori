// Covers the first label of a twin in features/labeling/labels-and-moves.feature
// (decision 0017, section 8).
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// What the catalog does with an item whose file has to be read once more (`DueReads`).
private struct Shelf {
    let catalog: any CatalogStore & CatalogWriter
    let folder: Folder

    init(_ kind: CatalogKind) throws {
        catalog = try kind.make()
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        let root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
        folder = try #require(try catalog.folder(id: root.id))
        for name in ["a", "b"] { try save(name, name.first!) }
    }

    /// A file was read, with one size and one second for all.
    func save(_ name: String, _ content: Character, at time: Int64 = 1_000, isNew: Bool = false) throws {
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: folder.volumeID, folderID: folder.id, kind: .photo, path: RelativePath("Library/\(name).jpg"),
            metadata: .photo(PhotoMetadata(width: 10, height: 10)), fileSize: 100, modifiedAt: time,
            dateAdded: 1_000, contentFingerprint: fingerprint(content), isProvisional: isNew
        )])
    }

    func item(_ name: String) throws -> MediaItem {
        try #require(try catalog.mediaItems(inFolder: folder.id).last { $0.displayName == "\(name).jpg" && !$0.isMissing })
    }

    func label(_ name: String, _ label: Label?) throws {
        _ = try catalog.setMediaItemColorLabels([item(name)], label: label)
    }

    @discardableResult
    func give(_ keyword: String, _ name: String) throws -> KeywordChange {
        let choice = KeywordChoice.new(KeywordPath(try KeywordName(keyword)), inside: nil)
        return try catalog.addKeywords([choice], to: [item(name)])
    }

    func isDue(_ name: String) throws -> Bool {
        let id = try item(name).id
        return try catalog.itemIDsWithDueRead(among: [id]) == [id]
    }
}

@Test(arguments: CatalogKind.allCases)
func onlyTheFirstLabelOrKeywordMakesAReadDue(kind: CatalogKind) throws {
    let shelf = try Shelf(kind)
    #expect(try !shelf.isDue("a"))
    try shelf.label("a", .red)
    try shelf.give("Rome", "b")
    #expect(try shelf.isDue("a") && shelf.isDue("b"))
    // More of it, or less, changes nothing.
    try shelf.give("Rome", "a")
    try shelf.label("a", .green)
    #expect(try shelf.isDue("a"))
    try shelf.label("a", nil)
    #expect(try shelf.isDue("a"))

    let ids = try Set(["a", "b"].map { try shelf.item($0).id })
    shelf.catalog.endDueReads(of: ids)
    try shelf.label("a", .red)
    #expect(try shelf.catalog.itemIDsWithDueRead(among: Array(ids)).isEmpty)
    // Missing ones have no file.
    let missing = try shelf.item("b")
    try shelf.catalog.markMediaItemsMissing(ids: [missing.id])
    _ = try shelf.catalog.setMediaItemColorLabels([missing], label: .red)
    #expect(try shelf.catalog.itemIDsWithDueRead(among: [missing.id]).isEmpty)
}

/// It was labeled, and its file left before it was read. What it gets then is for the photo that
/// it had, also when that is back.
@Test(arguments: CatalogKind.allCases)
func aLabelForAMissingItemEndsItsDueRead(kind: CatalogKind) throws {
    let shelf = try Shelf(kind)
    try shelf.label("a", .red)
    let item = try shelf.item("a")
    try shelf.catalog.markMediaItemsMissing(ids: [item.id])
    _ = try shelf.catalog.setMediaItemColorLabels([item], label: nil)
    _ = try shelf.catalog.setMediaItemColorLabels([item], label: .green)
    try shelf.save("a", "a")
    #expect(try shelf.item("a").id == item.id)
    #expect(try !shelf.isDue("a"))
}

/// If one of several photos has moved, none of them gets the label.
@Test(arguments: CatalogKind.allCases)
func aLabelThatIsRefusedMakesNoReadDue(kind: CatalogKind) throws {
    let shelf = try Shelf(kind)
    let (a, b) = try (shelf.item("a"), shelf.item("b"))
    try shelf.save("b", "b", at: 9_000)
    #expect(throws: CatalogError.mediaItemMoved(b.id)) {
        _ = try shelf.catalog.setMediaItemColorLabels([a, b], label: .red)
    }
    #expect(try !shelf.isDue("a"))
}

/// The item keeps its ID and what it was given, and counts as new. Where the catalog had that
/// photo until now, another one is as well.
@Test(arguments: CatalogKind.allCases, [true, false])
func anItemWithADueReadTakesTheOtherPhoto(kind: CatalogKind, isOtherLabeled: Bool) throws {
    let shelf = try Shelf(kind)
    try shelf.save("later", "b", at: 2_000)
    if isOtherLabeled {
        try shelf.label("b", .blue)
        shelf.catalog.endDueReads(of: [try shelf.item("b").id])
    }
    let id = try shelf.item("a").id
    try shelf.label("a", .red)
    try shelf.save("a", "b", at: 1_500, isNew: true)

    let item = try shelf.item("a")
    #expect(item.id == id && item.colorLabel == .red && item.isProvisional)
    #expect(try item.contentFingerprint == fingerprint("b"))
    // One with a label needs its fingerprint to follow its photo.
    let other = try shelf.item("b")
    #expect(try other.contentFingerprint == (isOtherLabeled ? fingerprint("b") : nil))
    #expect(other.isProvisional)
    let later = try shelf.item("later")
    #expect(try later.contentFingerprint == fingerprint("b") && !later.isProvisional)
    #expect(try shelf.catalog.mediaItems(inFolder: shelf.folder.id).count == 3)
}

private enum WhyNot: CaseIterable {
    case itWasRead, itGotSomethingOlderBack, theFileIsFromAnotherTime
}

@Test(arguments: CatalogKind.allCases, WhyNot.allCases)
private func anyOtherLabeledItemLeavesItsPlaceToAnotherPhoto(kind: CatalogKind, why: WhyNot) throws {
    let shelf = try Shelf(kind)
    let id = try shelf.item("a").id
    if why == .itGotSomethingOlderBack {
        try shelf.label("a", .red)
        shelf.catalog.endDueReads(of: [id])
        let change = try shelf.catalog.setMediaItemColorLabels([shelf.item("a")], label: nil).change
        try shelf.label("a", .green)
        try shelf.label("a", nil)
        _ = try shelf.catalog.undo(.colorLabels(change))
    } else {
        try shelf.label("a", .red)
    }
    if why == .itWasRead { shelf.catalog.endDueReads(of: [id]) }
    try shelf.save("a", "b", at: why == .theFileIsFromAnotherTime ? 5_000 : 1_000, isNew: true)

    #expect(try shelf.item("a").id != id)
    #expect(try shelf.item("a").colorLabel == nil)
    let old = try #require(try shelf.catalog.mediaItems(ids: [id]).first)
    #expect(try old.isMissing && old.colorLabel == .red && old.contentFingerprint == fingerprint("a"))
}

/// The keyword is from before, although the user adds it once more. So it may not go to another
/// photo that is in the item's place by now.
@Test(arguments: CatalogKind.allCases)
func addingAKeywordThatAnItemHadDoesNotMakeItNew(kind: CatalogKind) throws {
    let shelf = try Shelf(kind)
    let id = try shelf.item("a").id
    let keyword = try #require(try shelf.give("Rome", "a").newKeywords.first)
    shelf.catalog.endDueReads(of: [id])
    let change = try shelf.catalog.removeKeyword(keyword.id, from: [shelf.item("a")])
    try shelf.label("a", .green)
    #expect(try shelf.isDue("a"))
    _ = try shelf.catalog.undo(.keywords(change))
    #expect(try !shelf.isDue("a"))

    try shelf.give("Rome", "a")
    #expect(try !shelf.isDue("a"))
    try shelf.save("a", "b", isNew: true)
    #expect(try shelf.item("a").id != id)
    #expect(try !shelf.item("a").isAnnotated)
}

/// Nothing about it is stored.
@Test func quittingForgetsThatAReadIsDue() async throws {
    let library = try MoveLibrary()
    library.nas.addFile("Library/a.jpg", size: 200)
    try await library.indexEverything()
    try library.label("Library/a.jpg")
    let id = try library.item("Library/a.jpg").id
    #expect(try library.catalog.database.itemIDsWithDueRead(among: [id]) == [id])
    #expect(try library.reopened().catalog.database.itemIDsWithDueRead(among: [id]).isEmpty)
}
