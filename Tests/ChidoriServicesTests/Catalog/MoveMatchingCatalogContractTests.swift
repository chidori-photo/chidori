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

    func fingerprint(_ photo: Character, fileSize: Int64? = nil) throws -> ContentFingerprint {
        try ContentFingerprint(fileSize: fileSize ?? size(photo), sha256: String(repeating: photo, count: 64))
    }

    private func size(_ photo: Character) -> Int64 { Int64(photo.asciiValue ?? 0) }

    /// Saves a file as the indexer does, and returns its item.
    @discardableResult
    func save(
        _ path: String,
        _ photo: Character,
        isProvisional: Bool = false,
        isReadable: Bool = true,
        hasDate: Bool = true,
        isHashed: Bool = true,
        modifiedAt: Int64? = nil,
        fileSize: Int64? = nil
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
            fileSize: fileSize ?? size(photo),
            modifiedAt: modifiedAt ?? size(photo) * 1_000,
            dateAdded: 5_000 + size(photo),
            contentFingerprint: isHashed ? try fingerprint(photo, fileSize: fileSize) : nil,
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
}

// MARK: - Queries

/// Everything that matching must tell apart, with a size of 500 unless it says otherwise.
/// The first folder has the later fingerprints, so that no order is right by accident.
private struct ItemsToMatch {
    let test: MatchCatalog
    let late, ordinary, first, second, unhashed, gone, larger: MediaItem

    init(_ kind: CatalogKind) throws {
        test = try MatchCatalog(kind)
        late = try test.save("A/late.jpg", "c", isProvisional: true, fileSize: 500)
        ordinary = try test.save("A/ordinary.jpg", "a", fileSize: 500)
        first = try test.save("B/1.jpg", "a", isProvisional: true, fileSize: 500)
        second = try test.save("A/2.jpg", "a", isProvisional: true, fileSize: 500)
        unhashed = try test.save("A/unhashed.jpg", "b", isProvisional: true, isHashed: false, fileSize: 500)
        gone = try test.save("A/gone.jpg", "d", isProvisional: true, fileSize: 500)
        try test.save("A/another size.jpg", "e", isProvisional: true, isHashed: false, fileSize: 600)
        try test.save("A/ordinary size.jpg", "e", fileSize: 650)
        larger = try test.save("A/larger.jpg", "a", isProvisional: true, fileSize: 700)
        try test.catalog.markMediaItemsMissing(ids: [gone.id])
    }
}

@Test(arguments: CatalogKind.allCases)
func itemsOfASizeAreReadInSteps(kind: CatalogKind) throws {
    let items = try ItemsToMatch(kind)
    let catalog = items.test.catalog
    let ids = [items.late, items.ordinary, items.first, items.second, items.unhashed, items.gone].map(\.id)

    #expect(try catalog.mediaItems(fileSize: 500, afterID: 0, limit: 4).map(\.id) == Array(ids[..<4]))
    #expect(try catalog.mediaItems(fileSize: 500, afterID: ids[3], limit: 4).map(\.id) == Array(ids[4...]))
    #expect(try catalog.mediaItems(fileSize: 500, afterID: ids[5], limit: 4).isEmpty)
    #expect(try catalog.mediaItems(fileSize: 501, afterID: 0, limit: 4).isEmpty)
}

@Test(arguments: CatalogKind.allCases)
func presentItemsWithSomeFingerprintsAreReadInSteps(kind: CatalogKind) throws {
    let items = try ItemsToMatch(kind)
    let test = items.test
    // "d" is only on a missing item, and `larger` has "a" with another size.
    let some = try ["a", "d"].map { try test.fingerprint($0, fileSize: 500) }
    let ids = [items.ordinary, items.first, items.second].map(\.id)
    func read(_ fingerprints: [ContentFingerprint], after id: Int64 = 0, limit: Int = 10) throws -> [Int64] {
        try test.catalog.presentItems(fileSize: 500, fingerprints: fingerprints, afterID: id, limit: limit).map(\.id)
    }

    #expect(try read(some) == ids)
    #expect(try read(some, limit: 2) == Array(ids[..<2]))
    #expect(try read(some, after: ids[1], limit: 2) == [ids[2]])
    #expect(try read(some + [test.fingerprint("c", fileSize: 500)]) == [items.late.id] + ids)
    #expect(try read([test.fingerprint("a", fileSize: 700)]).isEmpty)
    #expect(try read([]).isEmpty)
}

@Test(arguments: CatalogKind.allCases)
func sizesWithItemsToMatchAreFoundOneAfterTheOther(kind: CatalogKind) throws {
    let catalog = try ItemsToMatch(kind).test.catalog
    #expect(try catalog.nextFileSizeToMatch(after: 0) == 500)
    #expect(try catalog.nextFileSizeToMatch(after: 500) == 700)
    #expect(try catalog.nextFileSizeToMatch(after: 700) == nil)
}

@Test(arguments: CatalogKind.allCases, [1, 2, 3, 10])
func itemsToMatchAreReadInStepsByFingerprint(kind: CatalogKind, limit: Int) throws {
    let items = try ItemsToMatch(kind)
    let catalog = items.test.catalog
    var read: [MediaItem] = []
    for _ in 0..<4 {
        let step = try catalog.itemsToMatch(fileSize: 500, after: read.last, limit: limit)
        #expect(step.count == min(limit, 3 - read.count))
        read += step
    }
    #expect(read == [items.first, items.second, items.late])
}

@Test(arguments: CatalogKind.allCases)
func itemsToMatchAreCountedByFingerprint(kind: CatalogKind) throws {
    let items = try ItemsToMatch(kind)
    let test = items.test
    let a = try test.fingerprint("a", fileSize: 500)
    let c = try test.fingerprint("c", fileSize: 500)
    let largerA = try test.fingerprint("a", fileSize: 700)
    let others = try ["b", "d"].map { try test.fingerprint($0, fileSize: 500) }

    #expect(try test.catalog.countsOfItemsToMatch([a, c, largerA] + others) == [a: 2, c: 1, largerA: 1])
    #expect(try test.catalog.countsOfItemsToMatch([]).isEmpty)
}

@Test(arguments: CatalogKind.allCases)
func itemsToMatchAreCountedBySize(kind: CatalogKind) throws {
    let catalog = try ItemsToMatch(kind).test.catalog
    #expect(try [500, 600, 650, 700].map { try catalog.countOfItemsToMatch(fileSize: $0) } == [3, 0, 0, 1])
}

// MARK: - A file that another one replaced

/// Whatever the new file is, unless its fingerprint says that it is the same photo.
@Test(arguments: CatalogKind.allCases, ["hashed", "not hashed", "only another time", "unreadable", "unknown before"])
func labeledItemGoesMissingWhenItsFileIsReplaced(kind: CatalogKind, new: String) throws {
    let test = try MatchCatalog(kind)
    try test.label(try test.save("A/IMG.jpg", "a", isHashed: new != "unknown before"), .red)
    let old = try #require(try test.all().first)
    let saved = switch new {
    case "hashed": try test.save("A/IMG.jpg", "b", isProvisional: true)
    case "not hashed": try test.save("A/IMG.jpg", "b", isProvisional: true, isHashed: false)
    case "unreadable": try test.save("A/IMG.jpg", "b", isProvisional: true, isReadable: false, isHashed: false)
    case "only another time": try test.save("A/IMG.jpg", "a", isProvisional: true, isHashed: false, modifiedAt: 1)
    default: try test.save("A/IMG.jpg", "a", isProvisional: true, modifiedAt: 1)
    }

    let all = try test.all()
    #expect(all.map(\.id) == [old.id, saved.id])
    #expect(all.map(\.colorLabel) == [.red, nil])
    #expect(all.map(\.isMissing) == [true, false])
    // It still says everything about its own file.
    #expect(all[0].fileSize == old.fileSize && all[0].modifiedAt == old.modifiedAt)
    #expect(all[0].contentFingerprint == old.contentFingerprint)
    #expect(all[0].metadata == old.metadata)
    #expect(saved.isProvisional)
}

@Test(arguments: CatalogKind.allCases)
func labeledItemKeepsAFileWithTheSameFingerprint(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let old = try test.save("A/IMG.jpg", "a")
    try test.label(old, .red)
    let after = try test.save("A/IMG.jpg", "a", modifiedAt: 1)
    #expect(after.id == old.id)
    #expect(after.colorLabel == .red)
    #expect(after.modifiedAt == 1)
    #expect(after.contentFingerprint == old.contentFingerprint)
    #expect(try test.all().count == 1)
}

@Test(arguments: CatalogKind.allCases, [true, false])
func unlabeledItemTakesOverTheNewFile(kind: CatalogKind, isHashed: Bool) throws {
    let test = try MatchCatalog(kind)
    let old = try test.save("A/IMG.jpg", "a")
    let after = try test.save("A/IMG.jpg", "b", isProvisional: true, isHashed: isHashed)
    #expect(after.id == old.id)
    #expect(after.dateAdded == old.dateAdded)
    #expect(after.isProvisional)
    #expect(after.contentFingerprint == (isHashed ? try test.fingerprint("b") : nil))
    #expect(try test.all().count == 1)
}

/// The missing item fits, so it takes its place back.
@Test(arguments: CatalogKind.allCases, [nil, .blue] as [Label?])
func returningPhotoTakesItsPlaceBack(kind: CatalogKind, label: Label?) throws {
    let test = try MatchCatalog(kind)
    let first = try test.save("A/IMG.jpg", "a")
    try test.label(first, .red)
    let second = try test.save("A/IMG.jpg", "b", isProvisional: true)
    try test.label(second, label)
    #expect(try test.save("A/IMG.jpg", "a").id == first.id)

    let all = try test.all()
    #expect(all.map(\.id) == (label == nil ? [first.id] : [first.id, second.id]))
    #expect(all.map(\.colorLabel) == (label == nil ? [.red] : [.red, label]))
    #expect(all.map(\.isMissing) == (label == nil ? [false] : [false, true]))
}

@Test(arguments: CatalogKind.allCases)
func missingItemKeepsItsDetails(kind: CatalogKind) throws {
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

// MARK: - Labels for selected items that the window hasn't loaded

/// The matched item is still the same photo. So it gets the label, unless it left
/// the view. The new item is gone, and the user may have meant that one.
@Test(arguments: CatalogKind.allCases)
func unseenItemsAreLabeledUnlessAMatchTookThemOutOfTheView(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let shown = try test.save("A/other.jpg", "c")
    let old = try test.save("A/IMG.jpg", "a")
    try test.catalog.markMediaItemsMissing(ids: [old.id])
    let new = try test.save("B/IMG.jpg", "a", isProvisional: true)
    let root = try #require(try test.catalog.folders().first { $0.parentID == nil })
    let folderA = try #require(test.folders["A"])
    let label = SetMediaItemColorLabels(store: test.catalog, writer: test.catalog)
    func unseen(_ id: Int64, in folder: Folder) throws -> UnseenMediaItems {
        let population = Population(folderID: folder.id, includesSubfolders: folder.parentID == nil)
        return UnseenMediaItems(ids: [id], in: FolderContents(
            folder: folder, snapshot: try MediaIDSnapshot(population: population, itemIDs: [shown.id, id]), items: []))
    }
    #expect(try test.adopt(new, by: old).count == 1)

    let before = try test.all()
    #expect(throws: CatalogError.mediaItemMoved(old.id)) {
        try label.execute([shown], unseen: unseen(old.id, in: folderA), label: .blue)
    }
    #expect(throws: CatalogError.mediaItemNotFound(new.id)) {
        try label.execute([shown], unseen: unseen(new.id, in: root), label: .blue)
    }
    #expect(try test.all() == before)
    let labeled = try label.execute([shown], unseen: unseen(old.id, in: root), label: .blue)
    #expect(Set(labeled.map(\.id)) == [shown.id, old.id])
    #expect(try test.all().allSatisfy { $0.colorLabel == .blue })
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
@Test(arguments: CatalogKind.allCases, ["moved", "renamed", "replaced"])
func labelsAreRefusedForItemsThatChangedSinceTheyWereShown(kind: CatalogKind, change: String) throws {
    let test = try MatchCatalog(kind)
    var shown = try test.save("A/IMG.jpg", "a")
    let other = try test.save("A/other.jpg", "c")
    switch change {
    case "moved", "renamed":
        try test.catalog.markMediaItemsMissing(ids: [shown.id])
        shown = try #require(try test.item(shown.id))
        let new = try test.save(change == "moved" ? "B/IMG.jpg" : "A/new.jpg", "a", isProvisional: true)
        #expect(try test.adopt(new, by: shown).count == 1)
    default: try test.save("A/IMG.jpg", "d")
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
    let labeled = try test.catalog.setMediaItemColorLabels([shown], label: .blue).items
    #expect(labeled.map(\.colorLabel) == [.blue])
    #expect(labeled.map(\.displayName) == ["img.JPG"])
}
