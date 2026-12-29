// Covers whole-library move matching storage in
// features/indexing/folder-rescan.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Two folders and a third one that was never read to its end, and photos whose size, time and
/// capture date follow from their content: photo "a" is the same file everywhere.
private struct MatchCatalog {
    let catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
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
            folders[name] = try catalog.seedFolder(parentID: root.id, path: "Library/\(name)", indexState: .indexed)
        }
        folders["N"] = try catalog.seedFolder(parentID: root.id, path: "Library/N", indexState: .indexing)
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

/// More items have the same size than are read at once, and one in the same place is missing.
@Test(arguments: CatalogKind.allCases)
func theItemInThePlaceOfAnotherOneIsFoundByItsSize(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let gone = try test.save("A/1.jpg", "a", fileSize: 500)
    try test.catalog.markMediaItemsMissing(ids: [gone.id])
    for number in 0..<501 { try test.save("B/\(number).jpg", "z", isHashed: false, fileSize: 500) }
    #expect(try test.catalog.presentItem(inPlaceOf: gone, fileSize: 500) == nil)
    let new = try test.save("A/1.jpg", "b", fileSize: 600)
    #expect(new.id != gone.id)
    #expect(try test.catalog.presentItem(inPlaceOf: gone, fileSize: 600)?.id == new.id)
    #expect(try test.catalog.presentItem(inPlaceOf: gone, fileSize: 500) == nil)
    let last = try #require(try test.catalog.mediaItems(fileSize: 500, afterID: 0, limit: 1_000).last)
    #expect(try test.catalog.presentItem(inPlaceOf: last, fileSize: 500)?.id == last.id)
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

/// What else has the size of a new photo with a fingerprint and an unread new photo.
private enum OfTheSameSize: CaseIterable {
    case nothing, ordinaryPhoto, ordinaryCopies, newCopy, missingCopy
    case unreadInFolderThatFailedLater, unreadInFolderWithoutFailure, asManyPhotosAsAllowed
    // From here on, the size has something to look up, or the unread photo holds up nothing.
    case ordinaryCopy, newLabeledCopy, newRatedCopy, tooManyPhotos
    case unreadIsMissing, unreadIsOrdinary, unreadInFolderThatFailedFirst

    var hasToWait: Bool {
        switch self {
        case .nothing, .ordinaryPhoto, .ordinaryCopies, .newCopy, .missingCopy,
             .unreadInFolderThatFailedLater, .unreadInFolderWithoutFailure, .asManyPhotosAsAllowed: true
        case .ordinaryCopy, .newLabeledCopy, .newRatedCopy, .tooManyPhotos,
             .unreadIsMissing, .unreadIsOrdinary, .unreadInFolderThatFailedFirst: false
        }
    }
}

@Test(arguments: CatalogKind.allCases, OfTheSameSize.allCases)
private func aSizeWithNothingToDecideOrLookUpHasToWait(kind: CatalogKind, others: OfTheSameSize) throws {
    let test = try MatchCatalog(kind)
    func save(
        _ path: String, _ photo: Character, isProvisional: Bool = false, isHashed: Bool = true
    ) throws -> MediaItem {
        try test.save(path, photo, isProvisional: isProvisional, isHashed: isHashed, fileSize: 500)
    }
    func fail(_ name: String) throws {
        _ = try test.catalog.recordFolderFailure(folderID: #require(test.folders[name]).id, failure: .unreadable)
    }
    _ = try save("A/new.jpg", "a", isProvisional: true)
    let folder = switch others {
    case .unreadInFolderThatFailedLater: "B"
    case .unreadInFolderWithoutFailure, .unreadInFolderThatFailedFirst: "N"
    default: "A"
    }
    let unread = try save(
        "\(folder)/unread.jpg", "b", isProvisional: others != .unreadIsOrdinary, isHashed: false)
    switch others {
    case .nothing, .unreadInFolderWithoutFailure, .unreadIsOrdinary: break
    case .ordinaryPhoto: _ = try save("B/1.jpg", "c")
    case .ordinaryCopies: for number in 1...2 { _ = try save("B/\(number).jpg", "c") }
    case .newCopy: _ = try save("B/1.jpg", "a", isProvisional: true)
    case .missingCopy: try test.catalog.markMediaItemsMissing(ids: [save("B/1.jpg", "a").id])
    case .ordinaryCopy: _ = try save("B/1.jpg", "a")
    case .newLabeledCopy: try test.label(save("B/1.jpg", "a", isProvisional: true), .red)
    case .newRatedCopy:
        _ = try test.catalog.setMediaItemRatings([save("B/1.jpg", "a", isProvisional: true)], rating: .rejected)
    case .asManyPhotosAsAllowed: for number in 3...SizeToMatch.mostItems { _ = try save("B/\(number).jpg", "c") }
    case .tooManyPhotos: for number in 3...SizeToMatch.mostItems + 1 { _ = try save("B/\(number).jpg", "c") }
    case .unreadIsMissing: try test.catalog.markMediaItemsMissing(ids: [unread.id])
    case .unreadInFolderThatFailedLater: try fail("B")
    case .unreadInFolderThatFailedFirst: try fail("N")
    }
    #expect(try test.catalog.nextFileSizesToMatch(after: 0, through: .max, limit: 5, itemLimit: 1_000)
        == [SizeToMatch(fileSize: 500, hasToWait: others.hasToWait)])
}

@Test(arguments: CatalogKind.allCases)
func sizesThatHaveToWaitAreFoundUpToTheFirstOther(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    for size: Int64 in 1...6 {
        try test.save("A/new \(size).jpg", "a", isProvisional: true, fileSize: size)
        guard size != 4 else { continue }
        try test.save("B/unread \(size).jpg", "b", isProvisional: true, isHashed: false, fileSize: size)
    }
    // Nothing of this size has a fingerprint.
    try test.save("B/unread.jpg", "b", isProvisional: true, isHashed: false, fileSize: 7)
    func read(after size: Int64, through end: Int64 = .max, limit: Int = 10, itemLimit: Int = 100) throws -> [Int64] {
        let sizes = try test.catalog.nextFileSizesToMatch(
            after: size, through: end, limit: limit, itemLimit: itemLimit)
        #expect(sizes.allSatisfy { $0.hasToWait == ($0.fileSize != 4) })
        return sizes.map(\.fileSize)
    }
    #expect(try read(after: 0, limit: 2) == [1, 2])
    #expect(try read(after: 2) == [3, 4])
    #expect(try read(after: 4) == [5, 6])
    #expect(try read(after: 6).isEmpty)

    #expect(try read(after: 0, through: 2) == [1, 2])
    #expect(try read(after: 2, through: 2).isEmpty)
    // Two photos have each of these sizes.
    #expect(try [1, 2, 3, 4, 5].map { try read(after: 0, itemLimit: $0) } == [[1], [1], [1, 2], [1, 2], [1, 2, 3]])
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

// MARK: - Compared items

@Test(arguments: CatalogKind.allCases)
func comparedItemsBecomeOrdinaryAndNothingElseChanges(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let first = try test.save("A/1.jpg", "a", isProvisional: true)
    let copy = try test.save("B/2.jpg", "a", isProvisional: true)
    let other = try test.save("A/3.jpg", "b", isProvisional: true)
    // The user gives it a label meanwhile, and its name has another spelling by now.
    try test.label(first, .red)
    try test.save("A/1.JPG", "a", isProvisional: true)
    let before = try #require(try test.item(first.id))

    try test.catalog.markCompared([])
    #expect(try test.all().allSatisfy(\.isProvisional))
    try test.catalog.markCompared([first, copy])

    let after = try #require(try test.item(first.id))
    #expect(after == (try before.withFingerprint(before.contentFingerprint, isProvisional: false)))
    #expect(after.colorLabel == .red && after.displayName == "1.JPG")
    #expect(try test.item(copy.id)?.isProvisional == false)
    #expect(try test.item(other.id) == other)
}

enum SinceCompared: CaseIterable {
    case otherSize, otherTime, otherFingerprint, noFingerprint, otherName, otherFolder, missing, gone
}

/// What is there now wasn't compared, so it stays as it is. The others of the same call were.
@Test(arguments: CatalogKind.allCases, SinceCompared.allCases)
func whatChangedSinceItWasComparedStaysNew(kind: CatalogKind, change: SinceCompared) throws {
    let test = try MatchCatalog(kind)
    // The names order the folders and items, so that neither ends up first by accident.
    let isHashed = change != .noFingerprint
    var compared = try test.save("A/IMG.jpg", "a", isProvisional: true, isHashed: isHashed)
    let others = try ["A/first.jpg", "B/last.jpg"].map { try test.save($0, "b", isProvisional: true) }
    switch change {
    case .otherSize: try test.save("A/IMG.jpg", "a", isProvisional: true, fileSize: 500)
    case .otherTime: try test.save("A/IMG.jpg", "a", isProvisional: true, modifiedAt: 1)
    case .otherFingerprint:
        compared = try compared.withFingerprint(
            ContentFingerprint(fileSize: compared.fileSize, sha256: String(repeating: "c", count: 64)))
    case .noFingerprint: break
    case .otherName: compared = try compared.copy(path: RelativePath("Library/A/other.jpg"))
    case .otherFolder:
        compared = try MediaItem(
            id: compared.id, volumeID: compared.volumeID, folderID: #require(test.folders["B"]).id,
            kind: compared.kind, path: RelativePath("Library/B/IMG.jpg"), metadata: compared.metadata,
            fileSize: compared.fileSize, modifiedAt: compared.modifiedAt, dateAdded: compared.dateAdded,
            contentFingerprint: compared.contentFingerprint, isProvisional: true)
    case .missing: try test.catalog.markMediaItemsMissing(ids: [compared.id])
    case .gone:
        // Another photo with the same size and time gets an item of its own.
        try test.save("A/IMG.jpg", "c", isProvisional: true, modifiedAt: compared.modifiedAt, fileSize: compared.fileSize)
        #expect(try test.item(compared.id) == nil)
    }
    let ids = Set(others.map(\.id))
    let before = try test.all().filter { !ids.contains($0.id) }

    try test.catalog.markCompared([others[0], compared, others[1]])

    #expect(try test.all().filter { !ids.contains($0.id) } == before)
    #expect(before.count == 1 && before[0].isProvisional)
    #expect(try others.allSatisfy { try test.item($0.id)?.isProvisional == false })
}

/// An index job has read the item before it became new again.
@Test(arguments: CatalogKind.allCases)
func savingAFileNeverMakesItsItemOrdinary(kind: CatalogKind) throws {
    let test = try MatchCatalog(kind)
    let item = try test.save("A/IMG.jpg", "a", isProvisional: true)
    #expect(try test.save("A/IMG.jpg", "a") == item)
    try test.catalog.markCompared([item])
    #expect(try test.save("A/IMG.jpg", "a").isProvisional == false)
    // An empty file is never compared.
    try test.save("A/new.jpg", "b", isProvisional: true, isHashed: false)
    #expect(try test.save("A/new.jpg", "b", isHashed: false, fileSize: 0).isProvisional == false)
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
