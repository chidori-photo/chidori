// Covers what I give to photos before chidori has read them again, in
// features/labeling/labels-and-moves.feature (decision 0017, section 8).
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// A photo with the fingerprint a in the only folder.
private struct OnePhoto {
    let catalog: any CatalogStore & CatalogWriter
    let folder: Folder
    let id: Int64

    init(_ kind: CatalogKind) throws {
        catalog = try kind.make()
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        let root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
        folder = try catalog.upsertFolder(
            volumeID: root.volumeID, parentID: root.id, path: try RelativePath("Library/A"), indexState: .indexing
        )
        try catalog.upsertMediaItems([Self.draft("a", in: folder)])
        id = try #require(try catalog.mediaItems(inFolder: folder.id).first).id
    }

    static func draft(
        _ content: Character, _ name: String = "a.jpg", in folder: Folder, unreadChange: Int64? = nil
    ) throws -> MediaItemDraft {
        try MediaItemDraft(
            volumeID: folder.volumeID, folderID: folder.id, kind: .photo,
            path: try RelativePath("Library/A/\(name)"),
            // Each photo has a width of its own.
            metadata: .photo(try PhotoMetadata(width: Int(content.asciiValue ?? 0), height: 10)),
            fileSize: 100, modifiedAt: 1_000, dateAdded: 2_000,
            contentFingerprint: try fingerprint(content), unreadChange: unreadChange
        )
    }

    /// The file as it was read after `item` was looked up.
    func draft(_ content: Character, seen item: MediaItem) throws -> MediaItemDraft {
        try Self.draft(content, in: folder, unreadChange: item.unreadChange)
    }

    func items() throws -> [MediaItem] { try catalog.mediaItems(inFolder: folder.id) }
    func item() throws -> MediaItem { try #require(try catalog.mediaItems(ids: [id]).first) }

    @discardableResult
    func label(_ label: Label?) throws -> ColorLabelChange {
        try catalog.setMediaItemColorLabels([item()], label: label).change
    }

    @discardableResult
    func give(_ keyword: String) throws -> KeywordChange {
        try catalog.addKeywords([.new(KeywordPath(try KeywordName(keyword)), inside: nil)], to: [item()])
    }
}

private func width(_ item: MediaItem?) -> Int? {
    if case .photo(let photo)? = item?.metadata { photo.width } else { nil }
}

@Test(arguments: CatalogKind.allCases)
func onlyGivingSomethingMakesAPhotoUnread(kind: CatalogKind) throws {
    let photo = try OnePhoto(kind)
    #expect(try photo.item().unreadChange == nil)
    let returned = try photo.catalog.setMediaItemColorLabels([photo.item()], label: .red).items
    let first = try #require(try photo.item().unreadChange)
    #expect(returned == [try photo.item()])
    // The same label once more changes nothing.
    try photo.label(.red)
    #expect(try photo.item().unreadChange == first)
    let rome = try photo.give("Rome")
    let second = try #require(try photo.item().unreadChange)
    #expect(second > first)
    #expect(try photo.catalog.annotatedItemIDsToRead(inFolders: [photo.folder.id]) == [photo.id])

    try photo.catalog.confirmFingerprints(of: [photo.item()])
    #expect(try photo.item().unreadChange == nil)
    #expect(try photo.catalog.annotatedItemIDsToRead(inFolders: [photo.folder.id]).isEmpty)
    // Neither taking away nor undo reads anything.
    let removal = try photo.label(nil)
    _ = try photo.catalog.undo(.colorLabels(removal))
    _ = try photo.catalog.undo(.keywords(rome))
    #expect(try photo.item().colorLabel == .red)
    #expect(try photo.item().unreadChange == nil)
}

@Test(arguments: CatalogKind.allCases)
func aReadFromBeforeTheLastChangeEndsNothing(kind: CatalogKind) throws {
    let photo = try OnePhoto(kind)
    let before = try photo.item()
    try photo.label(.red)
    let seen = try photo.item()
    try photo.give("Rome")
    for old in [before, seen] {
        #expect(try !photo.catalog.saveFingerprint(fingerprint("a"), of: old))
        try photo.catalog.confirmFingerprints(of: [old])
        #expect(try photo.catalog.replacePhoto(of: old, with: photo.draft("b", seen: old)) == nil)
        try photo.catalog.upsertMediaItems([photo.draft("a", seen: old)])
        #expect(try photo.item().unreadChange != nil)
        // It says nothing about the change, so nothing happens at all.
        let now = try photo.items()
        try photo.catalog.upsertMediaItems([photo.draft("b", seen: old)])
        #expect(try photo.items() == now)
    }
    #expect(try photo.catalog.saveFingerprint(fingerprint("a"), of: photo.item()))
    #expect(try photo.item().unreadChange == nil)
    #expect(try !photo.catalog.saveFingerprint(fingerprint("b"), of: photo.item()))
}

/// Both ways to save what was read: of one photo, and of a folder.
private enum Way: CaseIterable { case replacePhoto, upsert }

private func save(_ content: Character, _ way: Way, in photo: OnePhoto) throws {
    let item = try photo.item()
    switch way {
    case .replacePhoto: _ = try photo.catalog.replacePhoto(of: item, with: photo.draft(content, seen: item))
    case .upsert: try photo.catalog.upsertMediaItems([photo.draft(content, seen: item)])
    }
}

@Test(arguments: CatalogKind.allCases, Way.allCases)
private func anItemThatHadNothingTakesThePhotoInTheFile(kind: CatalogKind, way: Way) throws {
    let photo = try OnePhoto(kind)
    let change = try photo.label(.red)
    try save("b", way, in: photo)
    let item = try photo.item()
    #expect(try photo.items() == [item])
    #expect(item.contentFingerprint == (try fingerprint("b")))
    #expect(width(item) == 98)
    #expect(item.colorLabel == .red && item.unreadChange == nil)
    #expect(item.isProvisional, "It may be a photo that is missing elsewhere.")
    #expect(item.dateAdded == 2_000)
    #expect(try photo.catalog.undo(.colorLabels(change)).leftOutCount == 0)
    #expect(try photo.item().colorLabel == nil)
}

@Test(arguments: CatalogKind.allCases, Way.allCases)
private func anItemThatHadSomethingLeavesThePlaceToANewOne(kind: CatalogKind, way: Way) throws {
    let photo = try OnePhoto(kind)
    try photo.label(.red)
    try photo.give("Italy")
    let removal = try photo.label(nil)
    try photo.label(.red)
    try photo.catalog.confirmFingerprints(of: [photo.item()])
    let green = try photo.label(.green)
    let rome = try photo.give("Rome")
    try save("b", way, in: photo)

    let first = try photo.item()
    #expect(first.isMissing && first.colorLabel == .red && first.hasKeywords)
    #expect(first.contentFingerprint == (try fingerprint("a")) && width(first) == 97)
    let new = try #require(try photo.items().first { $0.id != photo.id })
    #expect(try photo.items().count == 2)
    #expect(!new.isMissing && new.colorLabel == .green && new.hasKeywords && new.isProvisional)
    #expect(new.contentFingerprint == (try fingerprint("b")) && width(new) == 98)
    #expect(first.unreadChange == nil && new.unreadChange == nil)

    // What was for the photo in the file is left out, and what was for the first one isn't.
    for change in [AnnotationChange.keywords(rome), .colorLabels(green)] {
        #expect(try photo.catalog.undo(change).leftOutCount == 1)
    }
    #expect(try photo.catalog.undo(.colorLabels(removal)).leftOutCount == 0)
    #expect(try photo.item() == first)
    #expect(try photo.items().contains(new))
}

@Test(arguments: CatalogKind.allCases, Way.allCases)
private func whatIsLeftOfAChangeThatWasTakenBackStaysWithTheFirstPhoto(kind: CatalogKind, way: Way) throws {
    let photo = try OnePhoto(kind)
    try photo.label(.red)
    try photo.catalog.confirmFingerprints(of: [photo.item()])
    let rome = try photo.give("Rome")
    _ = try photo.catalog.undo(.keywords(rome))
    try save("b", way, in: photo)
    #expect(try photo.item().isMissing && photo.item().colorLabel == .red)
    #expect(try photo.items().filter { !$0.isMissing }.map(\.isAnnotated) == [false])
}

/// Nobody can find out anymore which photo I saw. So the item keeps what it has, and doesn't come
/// back for a twin.
@Test(arguments: CatalogKind.allCases)
func anItemThatGoesMissingIsNotUnreadAnymore(kind: CatalogKind) throws {
    let photo = try OnePhoto(kind)
    try photo.label(.red)
    let seen = try photo.item()
    try photo.catalog.markMediaItemsMissing(ids: [photo.id])
    #expect(try photo.item().unreadChange == nil)
    #expect(try photo.catalog.replacePhoto(of: seen, with: photo.draft("b", seen: seen)) == nil)
    try photo.label(.blue)
    #expect(try photo.item().unreadChange == nil)

    try photo.catalog.upsertMediaItems([photo.draft("b", seen: photo.item())])
    #expect(try photo.items().map(\.colorLabel) == [.blue, nil])
    #expect(try photo.item().isMissing)
    try photo.catalog.upsertMediaItems([photo.draft("a", seen: photo.item())])
    #expect(try !photo.item().isMissing && photo.item().colorLabel == .blue)
}

/// I took away the label that the first photo had, so nothing is left of that item. If it took
/// the file, undo could give the other photo the label.
@Test(arguments: CatalogKind.allCases, Way.allCases)
private func anItemWhoseLabelIsGoneNeverTakesTheFile(kind: CatalogKind, way: Way) throws {
    let photo = try OnePhoto(kind)
    try photo.label(.red)
    try photo.catalog.confirmFingerprints(of: [photo.item()])
    let green = try photo.label(.green)
    try photo.give("Rome")
    try photo.label(nil)
    try save("b", way, in: photo)
    let items = try photo.items()
    #expect(items.map(\.isMissing) == [false] && items.map(\.colorLabel) == [nil])
    #expect(items.map(\.hasKeywords) == [true] && items.map(\.id) != [photo.id])
    #expect(try photo.catalog.undo(.colorLabels(green)).leftOutCount == 1)
    #expect(try photo.items() == items)
}

/// A photo that got nothing since it was read, but another one is there.
@Test(arguments: CatalogKind.allCases, [nil, Label.red])
func anotherPhotoGetsANewItem(kind: CatalogKind, label: Label?) throws {
    let photo = try OnePhoto(kind)
    if let label {
        try photo.label(label)
        try photo.catalog.confirmFingerprints(of: [photo.item()])
    }
    let old = try photo.item()
    #expect(try photo.catalog.replacePhoto(of: old, with: photo.draft("a", seen: old)) == nil)
    let id = try #require(try photo.catalog.replacePhoto(of: old, with: photo.draft("b", seen: old)))
    let new = try #require(try photo.catalog.mediaItems(ids: [id]).first)
    #expect(!new.isMissing && !new.isAnnotated && new.isProvisional && width(new) == 98)
    #expect(try photo.items().filter { $0.id != id }.map(\.colorLabel) == (label == nil ? [] : [.red]))
    #expect(try photo.catalog.replacePhoto(of: old, with: photo.draft("b", seen: old)) == nil)
}

/// The missing item would give its label to whatever is in the place of the new one now.
@Test(arguments: CatalogKind.allCases, [true, false])
func anUnreadPhotoWithATwinIsNotMatchedYet(kind: CatalogKind, hasTwin: Bool) throws {
    let photo = try OnePhoto(kind)
    try photo.label(.red)
    try photo.catalog.markMediaItemsMissing(ids: [photo.id])
    try photo.catalog.upsertMediaItems([MediaItemDraft(
        volumeID: photo.folder.volumeID, folderID: photo.folder.id, kind: .photo, path: try RelativePath("Library/A/n.jpg"),
        metadata: .photo(try PhotoMetadata(width: 97, height: 10)), fileSize: 100, modifiedAt: 1_000,
        dateAdded: 2_000, contentFingerprint: try fingerprint("a"), isProvisional: true
    )])
    if hasTwin { try photo.catalog.upsertMediaItems([OnePhoto.draft("b", "b.jpg", in: photo.folder)]) }
    let new = try #require(try photo.items().first { $0.displayName == "n.jpg" })
    _ = try photo.catalog.addKeywords([.new(KeywordPath(try KeywordName("Rome")), inside: nil)], to: [new])

    func match() throws -> [MediaItem] {
        let adopted = try #require(try photo.item().withAnnotations(of: nil).takingOver(new))
        return try photo.catalog.applyRenameMoveAdoptions(
            markingMissingIDs: [], adoptions: [RenameMoveAdoption(item: adopted, removeProvisionalID: new.id)]
        )
    }
    if hasTwin {
        #expect(try match().isEmpty)
        // It isn't compared with others either, so it stays new.
        let now = try #require(try photo.catalog.mediaItems(ids: [new.id]).first)
        try photo.catalog.upsertMediaItems([MediaItemDraft(
            unchanged: now, path: now.path, otherName: nil, contentFingerprint: now.contentFingerprint
        )])
        #expect(try photo.catalog.mediaItems(ids: [new.id]).first?.isProvisional == true)
        try photo.catalog.confirmFingerprints(of: [now])
    }
    #expect(try match().map(\.unreadChange) == [nil])
    #expect(try photo.item().hasKeywords && photo.item().colorLabel == .red)
}
