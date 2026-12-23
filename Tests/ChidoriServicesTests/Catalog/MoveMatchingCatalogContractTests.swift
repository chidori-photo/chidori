// Covers whole-library move matching storage in
// features/indexing/folder-rescan.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Two folders, and photos whose size, time and capture date follow from their
/// content: photo "a" is the same file everywhere.
private struct MatchCatalog {
    let catalog: any CatalogStore & CatalogWriter
    let root: RootFolder
    let folders: [String: Folder]

    init(_ kind: CatalogKind) throws {
        catalog = try kind.make()
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
        var folders: [String: Folder] = [:]
        for name in ["A", "B"] {
            folders[name] = try catalog.upsertFolder(
                volumeID: root.volumeID,
                parentID: root.id,
                path: try RelativePath("Library/\(name)"),
                indexState: .indexed
            )
        }
        self.folders = folders
    }

    func fingerprint(_ photo: Character) throws -> ContentFingerprint {
        try ContentFingerprint(fileSize: size(photo), sha256: String(repeating: photo, count: 64))
    }

    private func size(_ photo: Character) -> Int64 { Int64(photo.asciiValue ?? 0) }

    func replacedPhoto(_ photo: Character) throws -> ReplacedPhoto {
        ReplacedPhoto(fingerprint: try fingerprint(photo), modifiedAt: size(photo) * 1_000, captureDate: size(photo))
    }

    /// Saves a file as the indexer does, and returns its item.
    @discardableResult
    func save(
        _ path: String,
        _ photo: Character,
        isProvisional: Bool = false,
        isReadable: Bool = true,
        hasDate: Bool = true,
        isHashed: Bool = true,
        modifiedAt: Int64? = nil
    ) throws -> MediaItem {
        let folder = try #require(folders[String(path.prefix(1))])
        let date = hasDate ? size(photo) : nil
        let isVideo = path.hasSuffix(".mov")
        let metadata: TechnicalMetadata = !isReadable ? .unsupported
            : isVideo ? .video(try VideoMetadata(captureDate: date, width: 10, height: 10))
            : .photo(try PhotoMetadata(captureDate: date, width: 10, height: 10))
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: root.volumeID,
            folderID: folder.id,
            kind: !isReadable ? .unsupported : isVideo ? .video : .photo,
            path: try RelativePath("Library/" + path),
            metadata: metadata,
            fileSize: size(photo),
            modifiedAt: modifiedAt ?? size(photo) * 1_000,
            dateAdded: 5_000 + size(photo),
            contentFingerprint: isHashed ? try fingerprint(photo) : nil,
            isProvisional: isProvisional
        )])
        return try #require(try catalog.mediaItems(inFolder: folder.id).first {
            !$0.isMissing && $0.path.displayPath == "Library/" + path
        })
    }

    func label(_ item: MediaItem, _ label: Label?) throws {
        _ = try catalog.setMediaItemColorLabels(ids: [item.id], label: label)
    }

    func item(_ id: Int64) throws -> MediaItem? {
        try catalog.mediaItems(ids: [id]).first
    }

    func all() throws -> [MediaItem] {
        try folders.values.flatMap { try catalog.mediaItems(inFolder: $0.id) }.sorted { $0.id < $1.id }
    }

    /// A red item at "A/IMG.jpg" whose photo "a" was replaced by "b".
    func replacedItem(_ name: String = "A/IMG.jpg") throws -> MediaItem {
        try label(try save(name, "a"), .red)
        return try save(name, "b")
    }

    /// Lets a missing item take over a new one, as the indexer does with what it
    /// read before.
    func adopt(_ new: MediaItem, by missing: MediaItem) throws -> [MediaItem] {
        try catalog.applyRenameMoveAdoptions(markingMissingIDs: [], adoptions: [RenameMoveAdoption(
            item: try MediaItem(
                id: missing.id, volumeID: missing.volumeID, folderID: new.folderID, kind: new.kind,
                path: new.path, metadata: new.metadata, fileSize: new.fileSize,
                modifiedAt: new.modifiedAt, dateAdded: missing.dateAdded,
                contentFingerprint: new.contentFingerprint
            ),
            removeProvisionalID: new.id
        )])
    }

    func swap(_ old: MediaItem, _ new: MediaItem) throws -> Bool {
        try catalog.swapReplacedMediaItems(oldItemID: old.id, provisionalItemID: new.id)
    }
}

// MARK: - Queries

@Test(arguments: CatalogKind.allCases)
func matchingQueriesFindItsItems(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let later = try test.save("B/IMG.jpg", "a", isProvisional: true)
    let old = try test.replacedItem()
    let earlier = try test.save("A/z.jpg", "c", isProvisional: true)

    #expect(try test.catalog.mediaItems(fileSize: later.fileSize).map(\.id) == [later.id])
    #expect(try test.catalog.provisionalMediaItems().map(\.id) == [later.id, earlier.id])
    #expect(try test.catalog.mediaItems(withReplacedFingerprint: test.fingerprint("a")).map(\.id) == [old.id])
    #expect(try test.catalog.mediaItems(withReplacedFingerprint: test.fingerprint("b")).isEmpty)
}

// MARK: - Remembering a replaced photo

@Test(arguments: CatalogKind.allCases)
func catalogDecidesWhatAnItemRemembers(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let first = try test.replacedPhoto("a")

    // Without a label, there is nothing to follow.
    let item = try test.save("A/IMG.jpg", "a")
    #expect(try test.save("A/IMG.jpg", "b").replacedPhoto == nil)
    _ = try test.save("A/IMG.jpg", "a")
    try test.label(item, .red)

    #expect(try test.save("A/IMG.jpg", "a").replacedPhoto == nil)
    #expect(try test.save("A/IMG.jpg", "b").replacedPhoto == first)
    #expect(try test.save("A/IMG.jpg", "b").replacedPhoto == first)
    #expect(try test.save("A/IMG.jpg", "c").replacedPhoto == first)
    #expect(try test.save("A/IMG.jpg", "d", hasDate: false).replacedPhoto == first)
    // The photo is back, although with another time.
    #expect(try test.save("A/IMG.jpg", "a", modifiedAt: 1).replacedPhoto == nil)

    // Unless both files have a date, it is an edit.
    #expect(try test.save("A/IMG.jpg", "b", hasDate: false).replacedPhoto == nil)
    _ = try test.save("A/IMG.jpg", "a")

    // A draft made before the label changed can't undo the change.
    #expect(try test.save("A/IMG.jpg", "b").replacedPhoto != nil)
    try test.label(item, .blue)
    #expect(try test.item(item.id)?.replacedPhoto == nil)
    #expect(try test.save("A/IMG.jpg", "b").replacedPhoto == nil)
}

@Test(arguments: CatalogKind.allCases)
func unreadableReplacementIsDecidedOnceItCanBeRead(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    try test.label(try test.save("A/IMG.jpg", "a"), .red)
    let unreadable = try test.save("A/IMG.jpg", "b", isReadable: false)
    #expect(unreadable.isReplacementUnreadable)
    #expect(unreadable.replacedPhoto == (try test.replacedPhoto("a")))
    let new = try test.save("B/IMG.jpg", "a", isProvisional: true)
    #expect(try !test.swap(unreadable, new))

    let readable = try test.save("A/IMG.jpg", "b")
    #expect(!readable.isReplacementUnreadable)
    #expect(try test.swap(readable, new))
}

@Test(arguments: CatalogKind.allCases, ["item", "folder", "returning photo"])
func missingItemStandsForThePhotoItRemembers(kind: CatalogKind, reason: String) throws {
    let test = try MatchCatalog(kind)
    if reason == "returning photo" {
        let returning = try test.save("A/IMG.jpg", "d")
        try test.catalog.markMediaItemsMissing(ids: [returning.id])
    }
    let old = try test.replacedItem()
    switch reason {
    case "item": try test.catalog.markMediaItemsMissing(ids: [old.id])
    case "folder": _ = try test.catalog.markFolderMissing(folderID: old.folderID)
    default: _ = try test.save("A/IMG.jpg", "d")
    }

    let missing = try #require(try test.item(old.id))
    #expect(missing.isMissing)
    #expect(missing.colorLabel == .red)
    #expect(missing.replacedPhoto == nil)
    #expect(missing.contentFingerprint == (try test.fingerprint("a")))
    #expect(missing.modifiedAt == (try test.replacedPhoto("a")).modifiedAt)
    #expect(missing.captureDate == (try test.replacedPhoto("a")).captureDate)
    // The pixel size known here is that of the replacement.
    #expect(missing.metadata == .photo(try PhotoMetadata(captureDate: missing.captureDate)))
}

/// Only the replacement couldn't be read. The earlier photo or video could.
@Test(arguments: CatalogKind.allCases, ["item", "folder"])
func missingItemIsAPhotoAgainAfterAnUnreadableReplacement(kind: CatalogKind, reason: String) throws {
    let test = try MatchCatalog(kind)
    let names = ["A/IMG.jpg", "A/clip.mov"]
    for name in names { try test.label(try test.save(name, "a"), .red) }
    // Nothing is known about this one that was never readable.
    let damaged = try test.save("A/damaged.jpg", "c", isReadable: false)
    let items = try names.map { try test.save($0, "b", isReadable: false) } + [damaged]
    if reason == "item" {
        try test.catalog.markMediaItemsMissing(ids: items.map(\.id))
    } else {
        _ = try test.catalog.markFolderMissing(folderID: damaged.folderID)
    }

    let missing = try items.map { try #require(try test.item($0.id)) }
    let date = try test.replacedPhoto("a").captureDate
    #expect(missing.map(\.isMissing) == [true, true, true])
    #expect(missing.map(\.metadata) == [
        .photo(try PhotoMetadata(captureDate: date)),
        .video(try VideoMetadata(captureDate: date)),
        .unsupported,
    ])
}

@Test(arguments: CatalogKind.allCases)
func missingItemThatRemembersNothingKeepsItsDetails(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let item = try test.save("A/IMG.jpg", "a")
    try test.catalog.markMediaItemsMissing(ids: [item.id])
    #expect(try test.item(item.id)?.metadata == item.metadata)
}

// MARK: - Adoption

/// The user changes one of the labels after the indexer has read both items.
@Test(arguments: CatalogKind.allCases)
func adoptionUsesTheLabelsOfNow(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let missing = try test.save("A/IMG.jpg", "a")
    try test.catalog.markMediaItemsMissing(ids: [missing.id])
    let new = try test.save("B/IMG.jpg", "a", isProvisional: true)

    try test.label(missing, .red)
    try test.label(new, .blue)
    let before = try test.all()
    #expect(try test.adopt(new, by: missing).isEmpty)
    #expect(try test.all() == before)

    try test.label(missing, nil)
    let adopted = try test.adopt(new, by: missing)
    #expect(adopted.map(\.id) == [missing.id])
    #expect(adopted.map(\.colorLabel) == [.blue])
    #expect(try test.all() == adopted)
}

@Test(arguments: CatalogKind.allCases)
func adoptionNeedsTheFileThatWasMatched(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let missing = try test.save("A/IMG.jpg", "a")
    try test.catalog.markMediaItemsMissing(ids: [missing.id])
    let new = try test.save("B/IMG.jpg", "a", isProvisional: true)
    for (photo, time) in [("b", nil), ("a", 1)] as [(Character, Int64?)] {
        try test.save("B/IMG.jpg", photo, isProvisional: true, modifiedAt: time)
        let before = try test.all()
        #expect(try test.adopt(new, by: missing).isEmpty)
        #expect(try test.all() == before)
    }
}

/// Without fingerprints, only the size tells these two files apart.
@Test(arguments: CatalogKind.allCases)
func adoptionNeedsTheSameSize(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let missing = try test.save("A/IMG.jpg", "a", isHashed: false)
    try test.catalog.markMediaItemsMissing(ids: [missing.id])
    let new = try test.save("B/IMG.jpg", "a", isProvisional: true, isHashed: false, modifiedAt: 1)
    try test.save("B/IMG.jpg", "b", isProvisional: true, isHashed: false, modifiedAt: 1)
    #expect(try test.adopt(new, by: missing).isEmpty)
}

/// The new item's label can belong to a photo that its file replaced.
@Test(arguments: CatalogKind.allCases)
func adoptionKeepsTheLabelOfAPhotoThatTheNewFileReplaced(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let missing = try test.save("A/IMG.jpg", "b")
    try test.catalog.markMediaItemsMissing(ids: [missing.id])
    try test.label(try test.save("B/IMG.jpg", "a", isProvisional: true), .red)
    let new = try test.save("B/IMG.jpg", "b", isProvisional: true)

    // Both are red, but one label is for photo a and the other for photo b.
    try test.label(missing, .red)
    #expect(try test.adopt(new, by: missing).isEmpty)

    try test.label(missing, nil)
    let adopted = try #require(try test.adopt(new, by: missing).first)
    #expect(adopted.colorLabel == .red)
    #expect(adopted.replacedPhoto == (try test.replacedPhoto("a")))
}

// MARK: - Labels for selected items that the window hasn't loaded

@Test func aSwapCountsOnceItIsSavedButIsKnownBefore() {
    var swaps = MediaItemSwaps()
    swaps.begin(oldItemID: 1, provisionalItemID: 2)
    swaps.end(isSaved: true)
    swaps.begin(oldItemID: 3, provisionalItemID: 4)
    #expect(swaps.number == 1)
    #expect(swaps.partners(after: 0) == [1: 2, 2: 1, 3: 4, 4: 3])
    #expect(swaps.partners(after: 1) == [3: 4, 4: 3])
    swaps.end(isSaved: false)
    #expect(swaps.number == 1)
    #expect(swaps.partners(after: 1).isEmpty)
}

@Test(arguments: CatalogKind.allCases)
func unseenItemsAreLabeledUnlessTheyWereSwappedSinceTheViewWasRead(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let shown = try test.save("A/other.jpg", "c")
    let old = try test.replacedItem()
    let root = try #require(try test.catalog.folders().first { $0.parentID == nil })
    let new = try test.save("B/IMG.jpg", "a", isProvisional: true)
    let label = SetMediaItemColorLabels(store: test.catalog, writer: test.catalog)
    func view(_ folder: Folder, swapNumber: Int) throws -> UnseenMediaItems {
        let population = Population(folderID: folder.id, includesSubfolders: folder.parentID == nil)
        return UnseenMediaItems(ids: [old.id], in: FolderContents(
            folder: folder, snapshot: try MediaIDSnapshot(population: population, itemIDs: [shown.id, old.id]),
            items: [], swapNumber: swapNumber))
    }
    let folderA = try #require(test.folders["A"])
    #expect(test.catalog.mediaItemSwaps().number == 0)
    #expect(try test.swap(old, new))
    #expect(test.catalog.mediaItemSwaps().number == 1)
    // This one is refused, so it doesn't count.
    #expect(try !test.swap(old, new))
    #expect(test.catalog.mediaItemSwaps().number == 1)

    let before = try test.all()
    for unseen in [try view(root, swapNumber: 0), try view(folderA, swapNumber: 1)] {
        #expect(throws: CatalogError.mediaItemMoved(old.id)) {
            try label.execute([shown], unseen: unseen, label: .blue)
        }
    }
    #expect(try test.all() == before)
    let labeled = try label.execute([shown], unseen: try view(root, swapNumber: 1), label: .blue)
    #expect(Set(labeled.map(\.id)) == [shown.id, old.id])
    #expect(try test.all().filter { $0.colorLabel == .blue }.count == 2)
}

/// The label it has is for the earlier photo, which may still turn up elsewhere.
@Test(arguments: CatalogKind.allCases)
func anUnseenItemThatReplacedALabeledPhotoKeepsItsLabel(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let shown = try test.save("A/other.jpg", "c")
    let old = try test.replacedItem()
    let folder = try #require(test.folders["A"])
    let unseen = UnseenMediaItems(ids: [old.id], in: FolderContents(
        folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: [shown.id, old.id]), items: []))
    #expect(throws: UnseenItemsReplacedLabeledPhotos(itemIDs: [old.id])) {
        try SetMediaItemColorLabels(store: test.catalog, writer: test.catalog)
            .execute([shown], unseen: unseen, label: .blue)
    }
    #expect(try test.item(shown.id)?.colorLabel == nil)
    let new = try test.save("B/IMG.jpg", "a", isProvisional: true)
    #expect(try test.swap(old, new))
    #expect(try test.item(old.id)?.colorLabel == .red)
}

@Test(arguments: CatalogKind.allCases)
func anUnseenItemThatIsGoneRefusesTheLabel(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let shown = try test.save("A/other.jpg", "c")
    let folder = try #require(test.folders["A"])
    let unseen = UnseenMediaItems(ids: [999], in: FolderContents(
        folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: [shown.id, 999]), items: []))
    #expect(throws: CatalogError.mediaItemNotFound(999)) {
        try SetMediaItemColorLabels(store: test.catalog, writer: test.catalog)
            .execute([shown], unseen: unseen, label: .blue)
    }
    #expect(try test.item(shown.id)?.colorLabel == nil)
}

// MARK: - Labels for what the window shows

/// One item of a selection has another place or file by now, so none is labeled.
@Test(arguments: CatalogKind.allCases, ["swapped", "moved", "renamed", "replaced", "missing"])
func labelsAreRefusedForItemsThatChangedSinceTheyWereShown(kind: CatalogKind, change: String) throws {
    let test = try MatchCatalog(kind)
    var shown = try test.replacedItem()
    let other = try test.save("A/other.jpg", "c")
    switch change {
    case "swapped":
        let new = try test.save("B/IMG.jpg", "a", isProvisional: true)
        #expect(try test.swap(shown, new))
    case "moved", "renamed":
        try test.catalog.markMediaItemsMissing(ids: [shown.id])
        shown = try #require(try test.item(shown.id))
        let new = try test.save(change == "moved" ? "B/IMG.jpg" : "A/new.jpg", "a", isProvisional: true)
        #expect(try test.adopt(new, by: shown).count == 1)
    case "replaced": try test.save("A/IMG.jpg", "d")
    default: try test.catalog.markMediaItemsMissing(ids: [shown.id])
    }

    let before = try test.all()
    for label in [Label.blue, nil] {
        #expect(throws: CatalogError.mediaItemMoved(shown.id)) {
            try test.catalog.setMediaItemColorLabels([other, shown], label: label)
        }
    }
    #expect(try test.all() == before)
}

@Test(arguments: CatalogKind.allCases)
func labelsAreSetWhenOnlyTheSpellingOrFingerprintChanged(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let shown = try test.save("A/IMG.jpg", "a", isHashed: false)
    try test.save("A/img.JPG", "a")
    let labeled = try test.catalog.setMediaItemColorLabels([shown], label: .blue)
    #expect(labeled.map(\.colorLabel) == [.blue])
    #expect(labeled.map(\.displayName) == ["img.JPG"])
}

// MARK: - Swap

@Test(arguments: CatalogKind.allCases, [nil, .red] as [Label?])
func swapLetsTheLabelFollowItsPhoto(kind: CatalogKind, newLabel: Label?) throws {
    let test = try MatchCatalog(kind)
    let old = try test.replacedItem()
    // The same name in another case.
    let new = try test.save("B/img.JPG", "a", isProvisional: true)
    if let newLabel { try test.label(new, newLabel) }

    #expect(try test.swap(old, new))
    let moved = try #require(try test.item(old.id))
    #expect(moved.path.displayPath == "Library/B/img.JPG")
    #expect(moved.folderID == new.folderID)
    #expect(moved.colorLabel == .red)
    #expect(moved.dateAdded == old.dateAdded)
    #expect(moved.contentFingerprint == new.contentFingerprint)
    #expect(moved.fileSize == new.fileSize && moved.modifiedAt == new.modifiedAt)
    #expect(moved.metadata == new.metadata)
    #expect(!moved.isProvisional && !moved.isMissing && moved.replacedPhoto == nil)
    let replacement = try #require(try test.item(new.id))
    #expect(replacement.path.displayPath == "Library/A/IMG.jpg")
    #expect(replacement.folderID == old.folderID)
    #expect(replacement.colorLabel == nil)
    #expect(replacement.dateAdded == new.dateAdded)
    #expect(replacement.contentFingerprint == old.contentFingerprint)
    #expect(replacement.fileSize == old.fileSize && replacement.modifiedAt == old.modifiedAt)
    #expect(replacement.metadata == old.metadata)
    #expect(replacement.isProvisional && !replacement.isMissing)
}

@Test(arguments: CatalogKind.allCases)
func swapKeepsTheLabelOfAnotherPhotoThatTheNewItemRemembers(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let old = try test.replacedItem()
    try test.label(try test.save("B/IMG.jpg", "c", isProvisional: true), .red)
    let new = try test.save("B/IMG.jpg", "a", isProvisional: true)
    #expect(try test.swap(old, new))
    #expect(try test.item(new.id)?.colorLabel == .red)
    #expect(try test.item(new.id)?.replacedPhoto == (try test.replacedPhoto("c")))
}

/// Without its own fingerprint, the file there may be the first photo again.
@Test(arguments: CatalogKind.allCases)
func swapNeedsTheFingerprintOfTheReplacement(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    try test.label(try test.save("A/IMG.jpg", "a"), .red)
    let old = try test.save("A/IMG.jpg", "b", isHashed: false)
    #expect(old.replacedPhoto != nil)
    let new = try test.save("B/IMG.jpg", "a", isProvisional: true)
    let before = try test.all()
    #expect(try !test.swap(old, new))
    #expect(try test.all() == before)
}

@Test(arguments: CatalogKind.allCases)
func swapChangesNothingUnlessBothItemsFit(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let old = try test.replacedItem()
    func expectRefused(_ old: MediaItem, _ new: MediaItem) throws {
        let before = try test.all()
        #expect(try !test.swap(old, new))
        #expect(try test.all() == before)
    }
    try expectRefused(old, try test.save("B/IMG.jpg_original", "a", isProvisional: true))
    try expectRefused(old, try test.save("B/IMG.jpg", "c", isProvisional: true))
    let new = try test.save("B/IMG.jpg", "a", isProvisional: true)
    try test.label(new, .blue)
    try expectRefused(old, new)
    try test.label(new, nil)
    // Relabeled meanwhile, so the label belongs to the replacement now.
    try test.label(old, .red)
    try expectRefused(old, new)
    try test.label(old, nil)
    try expectRefused(old, new)

    let ordinary = try test.save("B/IMG.jpg", "a")
    #expect(throws: CatalogError.invalidMediaItem) { try test.swap(old, ordinary) }
    _ = try test.save("B/IMG.jpg", "a", isProvisional: true)
    try test.catalog.markMediaItemsMissing(ids: [new.id])
    #expect(throws: CatalogError.invalidMediaItem) { try test.swap(old, new) }
    #expect(throws: CatalogError.mediaItemNotFound(999)) {
        try test.catalog.swapReplacedMediaItems(oldItemID: old.id, provisionalItemID: 999)
    }
}
