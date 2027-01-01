// Scenarios: features/labeling/photo-i-see.feature
#if DEBUG
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// What is in the files on the NAS: one number for each photo, which its thumbnail, its large photo and its
/// fingerprint show.
private final class Pictures: ThumbnailGenerator, ContentHasher, LargePhotoLoader {
    /// The number is the size of the file, so that both change in the same moment, as on the NAS.
    private let files = Mutex<FakeFileSystem?>(nil)
    /// Small, because thousands are made.
    private let size: PixelSize

    init(size: PixelSize = PixelSize(width: 4, height: 3)!) { self.size = size }

    func show(_ fileSystem: FakeFileSystem) { files.withLock { $0 = fileSystem } }

    private func number(_ path: String) throws -> UInt8 {
        let files = files.withLock { $0 }?.listing(at: LargeFolder.photosPath) ?? []
        guard let size = files.first(where: { path.hasSuffix("/" + $0.name) })?.fileSize else {
            throw ImageDecodingError.unreadable
        }
        return UInt8(size)
    }

    func thumbnailJPEG(
        atPath path: String, kind: MediaKind, spec: ThumbnailSpec, cancellation: ReadCancellation
    ) throws -> ReadPicture {
        ReadPicture(data: Data([0xFF, 0xD8, 0xFF, 0xE0, try number(path), 0xFF, 0xD9]), file: nil)
    }

    func readFile(atPath path: String, isCanceled: () -> Bool) throws -> ReadPicture {
        ReadPicture(data: Data([try number(path)]), file: nil)
    }

    func decode(_ file: Data, at _: LargePhotoSize) throws(LargePhotoError) -> LargePhoto {
        let pixels = Data(repeating: file.first ?? 0, count: size.width * size.height * LargePhoto.bytesPerPixel)
        guard let photo = LargePhoto(size: size, fullSize: size, pixels: pixels) else { throw .damaged }
        return photo
    }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        let hex = String(try number(path), radix: 16)
        return try ContentFingerprint(fileSize: size, sha256: String(repeating: "0", count: 64 - hex.count) + hex)
    }
}

/// An open folder with the photos 1, 2 and 3. The size of a file is the number of its photo.
@MainActor
private struct SeenFolder {
    nonisolated static let start: [String: UInt8] = ["1.jpg": 1, "2.jpg": 2, "3.jpg": 3]

    let folder: LargeFolder
    let clock = FakeClock(1_000_000)
    /// Holds up each listing of the folder, and so the checks of it, from `holdChecks` on.
    private(set) var checks = AppTestGate()
    private let pictures: Pictures
    /// What the grid or the filmstrip has on the screen.
    let inView = InView()
    var model: AppModel { folder.model }

    @MainActor
    final class InView {
        var ids: Set<Int64> = []
    }

    /// - Parameter loader: What Loupe view reads, or nil for the photos that are in the files.
    init(
        loader: NumberedPhotoLoader? = nil, largeSize: PixelSize? = nil, loadedItemLimit: Int = 5_000,
        labelLimit: Int = AppModel.labelLimit, newPhotoGate: ReadGate? = nil
    ) async throws {
        pictures = largeSize.map(Pictures.init) ?? Pictures()
        folder = try await LargeFolder(
            names: Self.start.keys.sorted(), newPhotoGate: newPhotoGate, hasher: pictures,
            thumbnailGenerator: pictures, largePhotoLoader: loader ?? pictures, clock: clock,
            loadedItemLimit: loadedItemLimit, labelLimit: labelLimit)
        folder.model.visibleItemIDsByView[UUID()] = { [inView] in Array(inView.ids) }
        save(Self.start)
        pictures.show(folder.fileSystem)
        try await folder.refresh(.manual)
        inView.ids = Set(try #require(model.folderContents?.snapshot.itemIDs))
        try await loadDetails()
        try #require(Set(folder.items.map(\.fileSize)) == [1, 2, 3])
    }

    /// Changes the files on the NAS. Nobody tells chidori.
    func save(_ files: [String: UInt8]) {
        folder.fileSystem.setBeforeLookup { _ in }
        Self.save(files, in: folder.fileSystem)
    }

    /// The same, but not before the next picture was read, and before anything looks its file up.
    func saveAfterReading(_ files: [String: UInt8]) {
        let isSaved = Mutex(false)
        folder.fileSystem.setBeforeLookup { [fileSystem = folder.fileSystem] _ in
            if !isSaved.withLock({ isSaved in defer { isSaved = true }; return isSaved }) {
                Self.save(files, in: fileSystem)
            }
        }
    }

    private nonisolated static func save(_ files: [String: UInt8], in fileSystem: FakeFileSystem) {
        fileSystem.setListing(files.sorted { $0.key < $1.key }.map {
            FileEntry(name: $0.key, kind: .regularFile, fileSize: Int64($0.value), modifiedAt: Int64($0.value) * 10_000)
        }, at: LargeFolder.photosPath)
    }

    /// Photo 9 is saved in the place of photo 1.
    func replaceFirst() { save(Self.start.merging(["1.jpg": 9]) { $1 }) }

    mutating func holdChecks() {
        checks.open()
        checks = AppTestGate()
        folder.fileSystem.setBeforeListing { [checks] _ in checks.blockUntilOpen() }
    }

    /// Reads the details of the photos in view, as their cells do.
    func loadDetails() async throws {
        let model = model
        model.loadItemsIfNeeded(ids: inView.ids.sorted())
        await waitUntil { model.queuedItemLoadIDs.isEmpty && model.pendingItemLoads.isEmpty }
    }

    /// Asks for the thumbnails that aren't there yet, as cells in view do.
    func seeThumbnails() async {
        let (model, ids) = (model, folder.items.map(\.id).filter(inView.ids.contains))
        for id in ids { model.requestThumbnail(forItemID: id, priority: .visible, owner: UUID()) }
        await waitUntil { ids.allSatisfy { model.thumbnails[$0] != .loading } }
    }

    /// The number of the photo that a thumbnail shows.
    func seen(_ id: Int64) -> UInt8? { folder.thumbnail(of: id).map { $0[16] } }

    var first: MediaItem { get throws { try #require(folder.item(named: "1.jpg")) } }

    /// All that the catalog has, also of missing photos.
    func catalog() throws -> [MediaItem] {
        let store = folder.environment.catalogStore
        return try store.mediaItems(ids: store.mediaItemIDs(inFolder: folder.photos.id, sortedBy: .filename))
    }

    /// The numbers of the photos that have something.
    func gifted() throws -> Set<Int64> { try Set(catalog().filter(\.isAnnotated).map(\.fileSize)) }

    /// The numbers of the photos that have this gift.
    func having(_ gift: Gift) throws -> Set<Int64> {
        try Set(catalog().filter { Self.has(gift, $0) }.map(\.fileSize))
    }

    /// Whether all of these have it.
    func have(_ gift: Gift, _ ids: Set<Int64>) throws -> Bool {
        let items = try folder.environment.catalogStore.mediaItems(ids: Array(ids))
        return items.count == ids.count && items.allSatisfy { Self.has(gift, $0) }
    }

    private static func has(_ gift: Gift, _ item: MediaItem) -> Bool {
        switch gift {
        case .label: item.colorLabel != nil
        case .rating: item.rating != .unrated
        case .keyword: item.hasKeywords
        }
    }

    func remove() {
        checks.open()
        folder.remove()
    }
}

private enum Gift: CaseIterable {
    case label, rating, keyword

    @MainActor
    func give(in model: AppModel) async {
        switch self {
        // Without the question that comes before a change to several.
        case .label: await model.setSelectedItemLabel(.red)
        case .rating:
            model.rateSelectedPhotos(.stars(.three))
            await model.newestChange?.value
            if let question = model.ratingToConfirm {
                model.ratingToConfirm = nil
                model.confirmRating(question)
                await model.newestChange?.value
            }
        case .keyword: await model.addKeywords("Boats")
        }
    }

    @MainActor
    func hasFailed(in model: AppModel) -> Bool {
        switch self {
        case .label: model.labelError != nil
        case .rating: model.ratingError != nil
        case .keyword: model.keywordError != nil
        }
    }

    /// Whether I read that the photo has moved or changed.
    @MainActor
    func isRefused(in model: AppModel) -> Bool {
        switch self {
        case .label: model.labelError == .itemMoved
        case .rating: model.ratingError == .itemMoved
        case .keyword: if case .notChanged(_, _, .itemMoved) = model.keywordError { true } else { false }
        }
    }
}

@MainActor
@Test(arguments: Gift.allCases)
private func aNewPhotoThatISeeGetsNothingBeforeChidoriKnowsIt(gift: Gift) async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let old = try scene.first
    scene.holdChecks()
    scene.replaceFirst()
    await scene.seeThumbnails()
    try #require(scene.seen(old.id) == 9)
    model.selectItem(old.id)

    await gift.give(in: model)
    try #require(gift.isRefused(in: model))
    #expect(try scene.gifted() == [])

    #expect(model.selectedItemID == old.id && model.isAboutToCheck, "it stays selected meanwhile")
    await gift.give(in: model)
    #expect(gift.isRefused(in: model))

    // The check that began when I saw it goes on. Nothing else starts one here.
    scene.checks.open()
    await waitUntil { (try? scene.catalog().contains { $0.fileSize == 9 }) == true && !model.isRescanning }
    #expect(try model.selection == MediaSelection(scene.first.id))
    await gift.give(in: model)
    #expect(!gift.isRefused(in: model))
    #expect(try scene.gifted() == [9])
}

/// What the photo is before another one is saved in its place.
private enum Before: CaseIterable {
    /// Its item stands for the new one then.
    case plain
    /// It goes missing, and the new one gets an item of its own.
    case labeled
}

private enum Afterwards: CaseIterable {
    /// The check finds the photo that I see.
    case same
    /// Yet another one was saved by then.
    case another
    /// It was deleted.
    case gone
    /// I scrolled on, so it isn't on the screen.
    case outOfView
}

@MainActor
@Test(arguments: Before.allCases, Afterwards.allCases)
private func onlyTheNewPhotoThatIStillSeeStaysSelected(before: Before, afterwards: Afterwards) async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let old = try scene.first.id
    if before == .labeled {
        model.selectItem(old)
        await model.setSelectedItemLabel(.blue)
        let store = scene.folder.environment.catalogStore
        await waitUntil { (try? store.mediaItems(ids: [old]).first?.contentFingerprint) != nil }
    }
    scene.holdChecks()
    scene.replaceFirst()
    await scene.seeThumbnails()
    try #require(scene.seen(old) == 9)
    model.selectAllItems(activating: old)
    let others = model.selection.itemIDs.subtracting([old])
    await model.setSelectedItemLabel(.red)
    try #require(model.labelError == .itemsMoved && model.selection.activeID == old)

    switch afterwards {
    case .same: break
    case .another: scene.save(SeenFolder.start.merging(["1.jpg": 8]) { $1 })
    case .gone: scene.save(SeenFolder.start.filter { $0.key != "1.jpg" })
    case .outOfView: scene.inView.ids = others
    }
    scene.checks.open()
    await waitUntil { !model.isAboutToCheck && !model.seenPhotos.sawOtherFile(old) }
    let new = try scene.catalog().first { $0.displayName == "1.jpg" && !$0.isMissing }
    #expect(new?.fileSize == [.same: 9, .another: 8, .outOfView: 9][afterwards])
    #expect((new?.id == old) == (before == .plain && afterwards != .gone))
    #expect(try model.selection.itemIDs == (afterwards == .same ? others.union([#require(new).id]) : others))
    #expect(try afterwards != .same || model.selection.activeID == #require(new).id)

    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == nil)
    #expect(try Set(scene.catalog().filter { $0.colorLabel == .red }.map(\.fileSize))
        == (afterwards == .same ? [2, 3, 9] : [2, 3]))
}

/// The picture is of a photo that was there for a moment. When its file is looked up, the next one is there.
@MainActor
@Test func aPhotoThatWasOnlyThereForAMomentIsNotTakenForTheNextOne() async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let old = try scene.first.id
    model.selectItem(old)
    scene.holdChecks()
    scene.replaceFirst()
    scene.saveAfterReading(SeenFolder.start.merging(["1.jpg": 8]) { $1 })
    model.requestThumbnail(for: try scene.first)
    await waitUntil { scene.seen(old) != nil }
    let seen = try #require(scene.seen(old))
    scene.checks.open()
    await waitUntil { !model.isAboutToCheck && !model.seenPhotos.sawOtherFile(old) }
    await model.setSelectedItemLabel(.red)
    #expect(try scene.gifted().isSubset(of: [Int64(seen)]))
}

/// I see it in Loupe view, after its large photo was already there. The thumbnail in the filmstrip is of the
/// new one, but that isn't what I look at.
@MainActor
@Test(arguments: [true, false])
func theLargePhotoCountsAndNotItsThumbnail(largeIsNew: Bool) async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let old = try scene.first
    if largeIsNew { await scene.seeThumbnails() }
    scene.holdChecks()
    scene.replaceFirst()
    if !largeIsNew { await scene.seeThumbnails() }
    try #require(scene.seen(old.id) == (largeIsNew ? 1 : 9))
    model.selectItem(old.id)
    model.openLoupe()
    let new = PictureSource.anotherFile(.init(size: 9, modifiedAt: 90_000))
    model.noteLargePicture(.init(item: old, source: largeIsNew ? new : .knownFile, viewID: UUID()))
    scene.checks.open()
    await waitUntil { !model.isAboutToCheck && !model.seenPhotos.sawOtherFile(old.id) }
    try #require(try scene.first.fileSize == 9)
    #expect(model.selection.contains(old.id) == largeIsNew)
}

/// This was right before too.
@MainActor
@Test(arguments: Gift.allCases)
private func theEarlierPhotoGetsItWhileIStillSeeThatOne(gift: Gift) async throws {
    let scene = try await SeenFolder()
    defer { scene.remove() }
    await scene.seeThumbnails()
    let old = try scene.first
    scene.replaceFirst()
    scene.model.selectItem(old.id)
    try #require(scene.seen(old.id) == 1)

    await gift.give(in: scene.model)
    #expect(!gift.isRefused(in: scene.model))
    try await scene.folder.refresh(.manual)
    #expect(try scene.gifted() == [1])
    let items = try scene.catalog()
    #expect(items.first { $0.fileSize == 1 }?.isMissing == true)
    #expect(items.contains { $0.fileSize == 9 && !$0.isMissing })
}

@MainActor
@Test func noneOfSeveralPhotosGetsTheLabelIfISeeANewOneInThePlaceOfOne() async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    scene.holdChecks()
    scene.replaceFirst()
    await scene.seeThumbnails()
    scene.model.selectAllItems(activating: nil)
    await scene.model.setSelectedItemLabel(.red)
    #expect(scene.model.labelError == .itemsMoved)
    #expect(try scene.gifted() == [])
}

/// Its thumbnail is gone, but I remember it.
@MainActor
@Test func aNewPhotoThatIScrolledAwayFromGetsNoLabel() async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    let id = try scene.first.id
    scene.holdChecks()
    scene.replaceFirst()
    await scene.seeThumbnails()
    scene.model.selectItem(id)
    scene.model.releaseThumbnails()
    await scene.model.setSelectedItemLabel(.red)
    #expect(scene.model.labelError == .itemMoved)
    #expect(try scene.gifted() == [])
}

/// I look into another folder and come back.
@MainActor
@Test func aNewPhotoThatISawBeforeILeftTheFolderGetsNoLabel() async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let id = try scene.first.id
    scene.holdChecks()
    scene.replaceFirst()
    await scene.seeThumbnails()
    // Neither waits for the checks that begin then.
    for folder in [scene.folder.travel, scene.folder.photos] {
        let opening = Task { await model.selectFolder(folder.id) }
        await waitUntil { model.folderContents?.source == .folder(folder.id) && !model.isLeavingFolder }
        opening.cancel()
    }
    model.selectItem(id)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .itemMoved)
    #expect(try scene.gifted() == [])
}

@MainActor
@Test func theEarlierPhotoIsShownOnceItIsBack() async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let id = try scene.first.id
    scene.holdChecks()
    scene.replaceFirst()
    await scene.seeThumbnails()
    model.selectItem(id)
    await model.setSelectedItemLabel(.red)
    try #require(model.labelError == .itemMoved)

    model.selectItem(id)
    scene.save(SeenFolder.start)
    scene.checks.open()
    // The check finds nothing new, so only the picture has to go.
    await waitUntil { scene.seen(id) == nil }
    #expect(!model.selection.contains(id), "I selected the other one")
    await scene.seeThumbnails()
    #expect(scene.seen(id) == 1)
    model.selectItem(id)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == nil)
    #expect(try scene.gifted() == [1])
}

@MainActor
@Test func aPhotoThatTheNASSaysNothingAboutGetsNoLabelUntilItDoes() async throws {
    let scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let id = try scene.first.id
    // The fake then finds something without a size and a time.
    let path = LargeFolder.photosPath + "/1.jpg"
    scene.folder.fileSystem.setFailure(.notDirectory, at: path)
    await scene.seeThumbnails()
    try #require(scene.seen(id) == 1)
    #expect(!model.isAboutToCheck, "it can be the start of an outage")

    model.selectItem(id)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .itemMoved)
    #expect(try scene.gifted() == [])
    // Now the folder is checked, and the photo is read again.
    await waitUntil { scene.seen(id) == nil && !model.isRescanning }
    scene.folder.fileSystem.setFailure(nil, at: path)
    await scene.seeThumbnails()
    model.selectItem(id)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == nil)
    #expect(try scene.gifted() == [1])
}

/// The check for one new photo is over, and less than a minute later I see another one.
@MainActor
@Test func aFolderIsCheckedOnceAMinuteForNewPhotos() async throws {
    let scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let second = try #require(scene.folder.item(named: "2.jpg")).id
    scene.replaceFirst()
    model.requestThumbnail(for: try scene.first)
    await waitUntil { (try? scene.catalog().contains { $0.fileSize == 9 }) == true && !model.isRescanning }

    scene.save(["1.jpg": 9, "2.jpg": 8, "3.jpg": 3])
    scene.clock.advance(by: 59_000)
    try await scene.loadDetails()
    await scene.seeThumbnails()
    try #require(scene.seen(second) == 8)
    #expect(!model.isAboutToCheck)
    model.selectItem(second)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .itemMoved)
    #expect(!model.isAboutToCheck)

    scene.clock.advance(by: 1_000)
    model.selectItem(second)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .itemMoved)
    await waitUntil { (try? scene.catalog().contains { $0.fileSize == 8 }) == true }
    #expect(try scene.gifted() == [])
}

/// Another check than the one for the picture finds the new photo. The labeled one is missing then, and
/// neither has the picture of the new one nor stays selected.
@MainActor
@Test func aLabeledPhotoLosesThePictureOfTheNewOneWhicheverCheckFindsIt() async throws {
    let scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let old = try scene.first.id
    model.selectItem(old)
    await model.setSelectedItemLabel(.red)
    let store = scene.folder.environment.catalogStore
    await waitUntil { (try? store.mediaItems(ids: [old]).first?.contentFingerprint) != nil }
    // Uses up the check of this minute.
    scene.save(["1.jpg": 1, "2.jpg": 8, "3.jpg": 3])
    model.requestThumbnail(for: try #require(scene.folder.item(named: "2.jpg")))
    await waitUntil { (try? scene.catalog().contains { $0.fileSize == 8 }) == true && !model.isRescanning }
    scene.save(["1.jpg": 9, "2.jpg": 8, "3.jpg": 3])
    model.requestThumbnail(for: try #require(scene.folder.item(old)))
    await waitUntil { scene.seen(old) != nil }
    try #require(scene.seen(old) == 9 && model.selection.contains(old) && !model.isAboutToCheck)

    try await scene.folder.refresh(.manual)
    try await scene.loadDetails()
    #expect(scene.folder.item(old)?.isMissing == true)
    await waitUntil { !model.seenPhotos.sawOtherFile(old) }
    #expect(scene.seen(old) == nil)
    let new = try #require(try scene.catalog().first { $0.fileSize == 9 }).id
    #expect(new != old && model.selection == MediaSelection(new), "that is the one that I see")
    // From now on it is a missing photo like any other.
    model.selectItem(old)
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == nil)
    #expect(try scene.gifted() == [1])
}

/// A check recognizes the earlier photo in another place. It isn't selected there, because I saw the new one.
@MainActor
@Test(arguments: [true, false])
func theEarlierPhotoIsNotSelectedElsewhereIfISawTheNewOne(sawNewOne: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let (old, new) = (browser.shown[0], browser.shown[5])
    model.selectItem(old)
    if sawNewOne {
        model.seenPhotos.noteOtherFile(inPlaceOf: try browser.item(old))
    }
    try browser.report(new, for: old)
    try browser.writer.markMediaItemsMissing(ids: [old])
    try browser.move(old, to: browser.other)
    await model.refreshLibrary()
    #expect(model.selection.itemIDs == (sawNewOne ? [] : [new]))
}

/// The first photo has a label, so another item was selected for the new one that I see in Loupe view. Then yet
/// another one is saved. Its thumbnail is there before its large photo, so I still see the one before.
@MainActor
@Test func theLargePhotoStillCountsAfterAnotherItemWasSelectedForIt() async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let old = try scene.first.id
    model.selectItem(old)
    await model.setSelectedItemLabel(.blue)
    scene.replaceFirst()
    model.openLoupe()
    let seen = PictureSource.anotherFile(.init(size: 9, modifiedAt: 90_000))
    model.noteLargePicture(.init(item: try #require(model.selectedItem), source: seen, viewID: UUID()))
    await waitUntil { !model.isAboutToCheck && !model.seenPhotos.sawOtherFile(old) }
    let new = try #require(model.selectedItem)
    try #require(new.id != old && new.fileSize == 9)

    scene.clock.advance(by: 61_000)
    scene.holdChecks()
    scene.save(SeenFolder.start.merging(["1.jpg": 8]) { $1 })
    scene.inView.ids = [new.id]
    await scene.seeThumbnails()
    try #require(scene.seen(new.id) == 8 && model.seenPhotos.showsLargePhoto(of: new))
    scene.checks.open()
    await waitUntil { !model.isAboutToCheck && !model.seenPhotos.sawOtherFile(new.id) }
    #expect(model.selection.isEmpty)
}

/// In Loupe view, I look at one of two selected photos. The other one is a new one by now, which only its
/// thumbnail in the filmstrip shows. Both get what I give, but not before chidori knows the new one.
@MainActor
@Test(arguments: Gift.allCases)
private func aNewPhotoInTheFilmstripStaysSelectedWhileILookAtAnotherOne(gift: Gift) async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let old = try scene.first.id
    let shown = try #require(scene.folder.item(named: "2.jpg")).id
    model.selection = MediaSelection([old, shown], activeID: shown)
    model.openLoupe()
    scene.holdChecks()
    scene.replaceFirst()
    await scene.seeThumbnails()
    try #require(scene.seen(old) == 9 && model.seenPhotos.sawOtherFile(old))
    await gift.give(in: model)
    #expect(gift.hasFailed(in: model))
    #expect(try scene.gifted() == [])

    scene.checks.open()
    await waitUntil { !model.isAboutToCheck && !model.seenPhotos.sawOtherFile(old) }
    #expect(model.selection == MediaSelection([old, shown], activeID: shown))
    await gift.give(in: model)
    #expect(!gift.hasFailed(in: model))
    #expect(try scene.gifted() == [2, 9])
}

/// I looked at the earlier photo in Loupe view and went on to another selected one, whose large photo isn't
/// there yet. By then, the thumbnail of the first one is that of a new one, and that is what I see of it.
@MainActor
@Test(arguments: [false, true])
func theLargePhotoThatILookedAtBeforeDoesNotCount(isLabeled: Bool) async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let earlier = try scene.first
    let next = try #require(scene.folder.item(named: "2.jpg")).id
    model.selectItem(earlier.id)
    if isLabeled {
        await model.setSelectedItemLabel(.blue)
        let store = scene.folder.environment.catalogStore
        await waitUntil { (try? store.mediaItems(ids: [earlier.id]).first?.contentFingerprint) != nil }
    }
    model.toggleItem(next)
    model.openLoupe()
    model.noteLargePicture(.init(item: earlier, source: .knownFile, viewID: UUID()))
    model.chooseItem(next)
    scene.holdChecks()
    scene.replaceFirst()
    await scene.seeThumbnails()
    try #require(scene.seen(earlier.id) == 9 && model.seenPhotos.large?.item.id == earlier.id)
    scene.checks.open()
    await waitUntil { !model.isAboutToCheck && !model.seenPhotos.sawOtherFile(earlier.id) }

    let new = try #require(try scene.catalog().first { $0.fileSize == 9 })
    #expect((new.id == earlier.id) == !isLabeled)
    #expect(model.selection == MediaSelection([new.id, next], activeID: next))
    #expect(!model.seenPhotos.showsLargePhoto(of: new), "that was the earlier one")
}

/// I selected it with ⌘A before I scrolled to it, so the window read what it was then. That doesn't matter
/// anymore once I have seen the new one, and the check has found it.
@MainActor
@Test func aNewPhotoGetsTheLabelAlthoughISelectedItBeforeISawIt() async throws {
    var scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let old = try scene.first.id
    model.folderContents?.loadedItems.remove(old)
    model.selectItem(old)
    try await scene.loadDetails()
    try #require(model.photosToChange.hasUnseen)
    scene.holdChecks()
    scene.replaceFirst()
    await scene.seeThumbnails()
    scene.checks.open()
    await waitUntil { !model.isAboutToCheck && !model.seenPhotos.sawOtherFile(old) }
    #expect(model.selection == MediaSelection(old))
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == nil)
    #expect(try scene.gifted() == [9])
}

/// Too many are selected, so the window has released what the photo was when I looked at it. By the time a check
/// recognizes it elsewhere, its item stands for another one.
@MainActor
@Test func noPhotoIsSelectedElsewhereForOneThatILookedAtBefore() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let (old, next, new) = (browser.shown[0], browser.shown[1], browser.shown[5])
    let tooMany = (0...Int64(AppModel.labelLimit)).map { $0 + 1_000_000 }
    model.selection = MediaSelection(Set([old, next] + tooMany), activeID: old)
    try #require(model.selectedItem != nil)
    model.chooseItem(next)
    model.folderContents?.loadedItems.remove(old)
    try browser.saveAnotherFile(2, inPlaceOf: old)
    try browser.report(new, for: old)
    try browser.writer.markMediaItemsMissing(ids: [old])
    try browser.move(old, to: browser.other)
    await model.refreshLibrary()
    #expect(model.selection == MediaSelection(next))
}

// MARK: - While the window reads the details

@MainActor
private extension SeenFolder {
    /// Several photos are selected. Of the last one, which isn't the active one and isn't on the first page,
    /// I see the new photo 9. The catalog already has photo 8, which was there for a moment, and the window
    /// knows neither. No check begins by itself.
    func seeNewLastPhoto() async throws -> MediaItem {
        let last = try #require(folder.item(named: "3.jpg"))
        let now = clock.nowMilliseconds()
        _ = model.waitingFolderChecks.addFolderOfPicture(folder.photos.id, at: now)
        let check = model.waitingFolderChecks.takeNext()
        model.waitingFolderChecks.begin(try #require(check), at: now)
        model.selectAllItems(activating: try first.id)
        try await saveLast(8)
        save(Self.start.merging(["3.jpg": 9]) { $1 })
        await seeThumbnails()
        try #require(seen(last.id) == 9 && model.seenPhotos.sawOtherFile(last.id) && !model.isAboutToCheck)
        return last
    }

    /// Saves it, and the catalog learns of it, but not the window.
    func saveLast(_ number: UInt8) async throws {
        save(Self.start.merging(["3.jpg": number]) { $1 })
        _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    }

    /// Runs `read`, and refreshes the folder with photo 9 after its details were read and before it has them.
    func refresh(during read: @escaping @MainActor () async -> Void) async throws {
        let gate = ReadGate()
        defer { gate.release() }
        folder.probe.afterNextItemsRead { gate.pass() }
        let reading = Task { await read() }
        await waitUntil { gate.didEnter }
        try await saveLast(9)
        await model.refreshLibrary()
        gate.release()
        await reading.value
    }

    /// The last photo is still selected, and gets the label.
    func expectLastPhotoGetsTheLabel(_ last: MediaItem) async throws {
        try await loadDetails()
        #expect(model.selection.contains(last.id))
        #expect(!model.seenPhotos.sawOtherFile(last.id))
        await model.setSelectedItemLabel(.red)
        #expect(model.labelError == nil)
        #expect(try gifted() == [1, 2, 9])
    }
}

/// I changed photos, and the window reads them again. Meanwhile a refresh brings the photo that I see. What
/// was read before that still has photo 8, and must not decide.
@MainActor
@Test func detailsFromBeforeARefreshDoNotDeselectThePhotoThatISee() async throws {
    let scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let last = try await scene.seeNewLastPhoto()
    try await scene.refresh {
        await model.showChanged([last], since: model.itemLoadGeneration - 1, using: scene.folder.environment)
    }
    #expect(model.selection.contains(last.id))
    try await scene.expectLastPhotoGetsTheLabel(last)
}

/// The same while the window decides what becomes of the photo.
@MainActor
@Test func aRefreshDuringTheDecisionDoesNotDeselectThePhotoThatISee() async throws {
    let scene = try await SeenFolder()
    defer { scene.remove() }
    let last = try await scene.seeNewLastPhoto()
    try await scene.refresh {
        await scene.model.decideAboutOtherFiles([last], using: scene.folder.environment)
    }
    try await scene.expectLastPhotoGetsTheLabel(last)
}

/// The photo with a label is missing, and another item stands for the one that I see. The window still has
/// what that one was before, and knows whether that can be out of date.
@MainActor
@Test(arguments: [true, false])
func thePhotoThatISeeIsSelectedAlsoIfItsDetailsWereOutOfDate(isOutdated: Bool) async throws {
    let scene = try await SeenFolder()
    defer { scene.remove() }
    let model = scene.model
    let old = try #require(scene.folder.item(named: "3.jpg"))
    model.selectItem(old.id)
    await model.setSelectedItemLabel(.blue)
    try await scene.saveLast(8)
    let store = scene.folder.environment.catalogStore
    let before = try #require(try scene.catalog().first { $0.fileSize == 8 })
    try await scene.saveLast(9)
    await model.refreshLibrary()
    model.openLoupe()
    model.noteLargePicture(.init(
        item: old, source: .anotherFile(.init(size: 9, modifiedAt: 90_000)), viewID: UUID()))
    let loadedItems = try #require(model.folderContents?.loadedItems)
    loadedItems.insert(before)
    if isOutdated { loadedItems.markOutdated([before.id]) }

    await model.decideAboutOtherFiles([old], using: scene.folder.environment)
    #expect(try store.mediaItems(ids: [before.id]).first?.fileSize == 9)
    #expect(model.selection == (isOutdated ? MediaSelection(before.id) : MediaSelection()))
    await model.setSelectedItemLabel(.red)
    #expect(try Set(scene.catalog().filter { $0.colorLabel == .red }.map(\.fileSize)) == (isOutdated ? [9] : []))
}

/// A check recognizes my photo in another item. Yet another photo was saved there since. The window has read
/// it, but may think that this is out of date. Then the item is selected, but still gets nothing.
@MainActor
@Test(arguments: [true, false])
func aPhotoSavedWhereMineWasRecognizedGetsNoLabel(isOutdated: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let (old, new) = (browser.shown[0], browser.shown[5])
    model.selectItem(old)
    let mine = try browser.item(old)
    try browser.move(new, to: browser.trip, as: try browser.item(new).displayName, withFileOf: mine)
    let found = try browser.item(new)
    try browser.saveAnotherFile(77, inPlaceOf: new)
    let loadedItems = try #require(model.folderContents?.loadedItems)
    loadedItems.insert(try browser.item(new))
    if isOutdated { loadedItems.markOutdated([new]) }

    let others = model.withoutOtherPhotos([old: found])
    #expect(others.keys.contains(old) == isOutdated)
    model.selectInstead(others) { model.selection = MediaSelection(others[old]?.id ?? old) }
    await model.setSelectedItemLabel(.red)
    #expect(try browser.item(new).fileSize == 77 && browser.item(new).colorLabel == nil)
    #expect((model.labelError == .itemMoved) == isOutdated)
}

/// A check has listed the folder with photo 9. Before it is done, photo 8 is saved, and I see it. The check
/// then only knows photo 9, so a label must wait for the next one.
@MainActor
@Test(arguments: [true, false])
func aPhotoThatISawDuringTheCheckIsNotForgotten(sawTheOneBefore: Bool) async throws {
    let gate = ReadGate()
    defer { gate.release() }
    let scene = try await SeenFolder(newPhotoGate: gate)
    defer { scene.remove() }
    let model = scene.model
    let id = try scene.first.id
    let files = SeenFolder.start.merging(["1.jpg": 9, "new.jpg": 4]) { $1 }
    scene.save(files)
    if sawTheOneBefore {
        model.requestThumbnail(for: try scene.first)
    } else {
        model.checkFolderOfPhoto(scene.folder.photos.id)
    }
    await waitUntil { gate.didEnter }
    scene.save(files.merging(["1.jpg": 8]) { $1 })
    model.thumbnails.remove(id)
    model.requestThumbnail(for: try scene.first)
    await waitUntil { scene.seen(id) == 8 }
    gate.release()
    await waitUntil { !model.isAboutToCheck }
    try #require(try scene.first.fileSize == 9)

    // Before its next thumbnail is there.
    model.selectItem(id)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .itemMoved)
    #expect(try scene.gifted() == [])
    // The next check finds it.
    scene.clock.advance(by: 61_000)
    await model.setSelectedItemLabel(.red)
    await waitUntil { !model.isAboutToCheck && !model.seenPhotos.sawOtherFile(id) }
    try #require(try scene.first.fileSize == 8)
    model.selectItem(id)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == nil)
    #expect(try scene.gifted() == [8])
}

// MARK: - In Loupe view

extension WindowTests {
    /// The thumbnail is from before, so only the large photo shows the new one.
    @Test func aNewPhotoThatISeeLargeGetsNoLabelBeforeChidoriKnowsIt() async throws {
        var scene = try await SeenFolder(largeSize: NumberedPhotoLoader.fullSize)
        defer { scene.remove() }
        let model = scene.model
        await scene.seeThumbnails()
        let id = try scene.first.id
        scene.holdChecks()
        scene.replaceFirst()
        model.selectItem(id)
        model.openLoupe()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        await waitUntil { app.sharpNumber == 9 }
        try #require(scene.seen(id) == 1)

        await model.chooseSelectedItemLabel(.red)
        #expect(model.labelError == .itemMoved)
        #expect(try scene.gifted() == [])
    }

    /// Loupe view goes on showing the new photo while its folder is checked and afterwards. Then I can
    /// label it.
    @Test(arguments: [true, false])
    func aNewPhotoStaysInLoupeViewUntilICanLabelIt(isLabeled: Bool) async throws {
        var scene = try await SeenFolder(largeSize: NumberedPhotoLoader.fullSize)
        defer { scene.remove() }
        let model = scene.model
        await scene.seeThumbnails()
        let old = try scene.first.id
        model.selectItem(old)
        if isLabeled { await model.setSelectedItemLabel(.blue) }
        scene.holdChecks()
        scene.replaceFirst()
        model.openLoupe()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        await waitUntil { app.sharpNumber == 9 }
        await model.chooseSelectedItemLabel(.red)
        #expect(model.labelError == .itemMoved)
        await app.settle()
        #expect(model.selectedItemID == old && app.sharpNumber == 9)

        var selections: [MediaSelection] = []
        scene.checks.open()
        await waitUntil {
            if selections.last != model.selection { selections.append(model.selection) }
            return !model.isAboutToCheck && !model.seenPhotos.sawOtherFile(old)
        }
        let new = try #require(try scene.catalog().first { $0.fileSize == 9 }).id
        #expect((new == old) == !isLabeled)
        #expect(model.selection == MediaSelection(new))
        #expect(selections.allSatisfy { !$0.isEmpty })
        // If chidori has selected another item for it, a label counts only once the window shows that one (S9).
        // The wait above ends in the moment of the selection, before the window can draw it.
        await waitUntil { app.photosSeenSelected == [new] }
        await model.chooseSelectedItemLabel(.red)
        #expect(model.labelError == nil)
        #expect(try scene.catalog().first { $0.colorLabel == .red }?.fileSize == 9)
        await app.settle()
        await waitUntil { app.sharpNumber == 9 && model.seenPhotos.large?.source == .knownFile }
    }

    /// SwiftUI can close the Loupe view from before late. What it showed isn't what I see in the new one.
    @Test func theLargePhotoOfAnEarlierLoupeViewDoesNotCount() async throws {
        let loader = NumberedPhotoLoader()
        var scene = try await SeenFolder(loader: loader)
        defer { scene.remove() }
        let model = scene.model
        await scene.seeThumbnails()
        let old = try scene.first
        let gate = AppTestGate()
        defer { gate.open() }
        loader.block(with: gate)
        scene.holdChecks()
        scene.replaceFirst()
        model.noteLargePicture(.init(
            item: old, source: .anotherFile(.init(size: 9, modifiedAt: 90_000)), viewID: UUID()))
        model.selectItem(old.id)
        model.openLoupe()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        try #require(app.largePhoto != nil && app.sharpNumber == nil && scene.seen(old.id) == 1)
        scene.checks.open()
        await waitUntil { !model.isAboutToCheck && !model.seenPhotos.sawOtherFile(old.id) }
        try #require(try scene.first.fileSize == 9)
        #expect(!model.selection.contains(old.id))
    }

    /// The large photo of the new file must not come back with the earlier one.
    @Test func theLargePhotoIsReadAgainOnceTheEarlierPhotoIsBack() async throws {
        let loader = NumberedPhotoLoader()
        var scene = try await SeenFolder(loader: loader)
        defer { scene.remove() }
        let model = scene.model
        let id = try scene.first.id
        scene.holdChecks()
        scene.replaceFirst()
        model.selectItem(id)
        model.openLoupe()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        await waitUntil { app.sharpNumber == 1 }
        scene.save(SeenFolder.start)
        scene.checks.open()
        // Until the window shows it too. Selected again right before that, nothing would change for the view.
        await waitUntil { !model.selection.contains(id) && app.drawnImage == nil }

        let gate = AppTestGate()
        defer { gate.open() }
        loader.block(with: gate)
        let reads = loader.reads.count
        model.selectItem(id)
        await waitUntil { loader.reads.count > reads }
        await app.settle()
        #expect(app.sharpNumber == nil, "that was the other photo")
        gate.open()
        await waitUntil { app.sharpNumber == 1 }
        await model.chooseSelectedItemLabel(.red)
        #expect(model.labelError == nil)
        #expect(try scene.gifted() == [1])
    }

    @Test func aDeletedPhotoThatIShowLargeIsMissingSoonAfter() async throws {
        let loader = NumberedPhotoLoader()
        let scene = try await SeenFolder(loader: loader)
        defer { scene.remove() }
        let model = scene.model
        let id = try scene.first.id
        scene.save(["2.jpg": 2, "3.jpg": 3])
        loader.fail("1.jpg", with: .missing)
        model.selectItem(id)
        model.openLoupe()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        await waitUntil { model.selectedItem?.isMissing == true }
        #expect(model.selectedItemID == id)
    }
}

// MARK: - At random

/// Replaces, deletes and puts back files behind chidori's back, looks at the photos in the grid and in Loupe
/// view, scrolls, and gives them labels, ratings and keywords. Remembers which photo I saw last in the place
/// of each selected item, from the pixels on the screen.
@MainActor
private final class Viewer {
    struct Counts {
        var given = 0, givenInLoupe = 0, givenAfterTooMany = 0
        var refused = 0, refusedInLoupe = 0, refusedAfterTooMany = 0
        /// To several at once in Loupe view, where I see most of them only in the filmstrip.
        var givenToSeveralInLoupe = 0, refusedForSeveralInLoupe = 0
        /// How often another item was selected for me, because it stands for the photo that I saw.
        var followed = 0

        static func += (one: inout Counts, other: Counts) {
            one.given += other.given
            one.givenInLoupe += other.givenInLoupe
            one.givenAfterTooMany += other.givenAfterTooMany
            one.refused += other.refused
            one.refusedInLoupe += other.refusedInLoupe
            one.refusedAfterTooMany += other.refusedAfterTooMany
            one.givenToSeveralInLoupe += other.givenToSeveralInLoupe
            one.refusedForSeveralInLoupe += other.refusedForSeveralInLoupe
            one.followed += other.followed
        }
    }

    private(set) var scene: SeenFolder
    private(set) var counts = Counts()
    private let seed: UInt64
    private var random: SplitMix64
    private var files = SeenFolder.start
    private var newest: UInt8 = 9
    /// All that were ever in the folder, by name.
    private var known = SeenFolder.start.mapValues { [$0] }
    /// Those in view, or nil for all.
    private var scrolledTo: Set<Int64>?
    /// Loupe view, as far as it matters here, with the number of the large photo that it has.
    private let loupeID = UUID()
    private var largeNumber: UInt8?
    private var chosen: Set<Int64> = []
    /// The photo that I saw last, by the ID of a selected item. Before I saw a picture, I go by the details.
    private var seen: [Int64: Int64] = [:]
    /// The selected ones that were the active one since then.
    private var lookedAt: Set<Int64> = []
    /// The same as `seen` by the name of the file, also of those that aren't selected.
    private var seenInPlace: [String: Int64] = [:]
    private var given: [Gift: Set<Int64>] = [:]

    private var model: AppModel { scene.model }
    private var itemIDs: [Int64] { model.folderContents?.snapshot.itemIDs ?? [] }
    /// The window doesn't keep the details of so many. Then only those that I looked at one by one count.
    private var hasTooMany: Bool { model.selection.count > model.labelLimit }

    init(seed: UInt64) async throws {
        self.seed = seed
        random = SplitMix64(seed: seed)
        // For every other one, two photos are too many already, and are released as soon as they are out of view.
        scene = try await seed.isMultiple(of: 2) ? SeenFolder(loadedItemLimit: 1, labelLimit: 1) : SeenFolder()
        // Also what I see for a moment only: a check can go on right after that.
        let thumbnails = scene.model.thumbnails
        thumbnails.onEnd = { [weak self, onEnd = thumbnails.onEnd] id, error in
            onEnd(id, error)
            self?.see(id)
        }
    }

    func act() async throws {
        switch Int.random(in: 0..<32, using: &random) {
        case 0...1: change(Int.random(in: 0..<4, using: &random)) { $0.save($1) }
        // Not the photo of the catalog, put back in this very moment. `PictureSource.reading` can't notice that.
        case 2: change(2) { $0.saveAfterReading($1) }
        case 3...5: await scene.seeThumbnails()
        case 6:
            // So that the next ones are made from the files, as when I see a photo for the first time.
            model.releaseThumbnails()
            try await scene.folder.environment.thumbnailService.emptyCache()
        case 7...9: select()
        case 10:
            scene.checks.open()
            try await scene.folder.refresh(.folderOpen)
        case 11: await model.refreshLibrary()
        case 12: scene.clock.advance(by: 61_000)
        case 13...14: scene.holdChecks()
        case 15: scene.checks.open()
        case 16...17: model.loupe == nil ? openLoupe() : model.closeLoupe()
        case 18...20: await loadLargePhoto()
        case 21...22:
            if model.loupe != nil {
                model.stepToPhoto(forward: Bool.random(using: &random))
                noteChoice()
            }
        case 23: scrolledTo = Bool.random(using: &random) ? nil : Set(itemIDs.filter { _ in Bool.random(using: &random) })
        case 24: model.loadItemsIfNeeded(ids: itemIDs)
        default: try await give(Gift.allCases.randomElement(using: &random) ?? .label)
        }
        if model.loupe == nil {
            model.visibleItemIDsByView[loupeID] = nil
            model.seenPhotos.large = nil
            largeNumber = nil
        }
        scene.inView.ids = scrolledTo ?? Set(itemIDs)
        try await scene.loadDetails()
        try look()
        for gift in Gift.allCases {
            #expect(try scene.having(gift).isSubset(of: given[gift, default: []]),
                    "seed \(seed): a photo has a \(gift) that I never gave it")
        }
    }

    /// - Parameter kind: 0 deletes a file, and 1 puts back one that was there before. Others save a new one.
    private func change(_ kind: Int, _ save: (SeenFolder, [String: UInt8]) -> Void) {
        guard let name = known.keys.sorted().randomElement(using: &random) else { return }
        switch kind {
        case 0: files[name] = nil
        case 1: files[name] = known[name]?.randomElement(using: &random)
        default:
            newest += 1
            files[name] = newest
            known[name, default: []].append(newest)
        }
        save(scene, files)
    }

    // MARK: Loupe view

    private func openLoupe() {
        model.openLoupe()
        // Without a selection, it begins with the first photo.
        noteChoice()
        if model.loupe != nil {
            model.visibleItemIDsByView[loupeID] = { [weak model] in [model?.selectedItemID].compactMap(\.self) }
        }
    }

    /// As `LoupeView` does.
    private func loadLargePhoto() async {
        guard model.loupe != nil, let item = model.selectedItem, let box = PixelSize(width: 100, height: 100),
              let photo = try? await scene.folder.environment.largePhotos.show(item, fitting: box),
              model.loupe != nil, let now = model.selectedItem, now.id == item.id, now.isSameFile(as: item) else {
            return
        }
        model.noteLargePicture(.init(item: item, source: photo.source, viewID: loupeID))
        largeNumber = photo.pixels.first
        see(item.id)
    }

    // MARK: What I see

    private func onScreen(_ id: Int64) -> Int64? {
        if model.loupe != nil, let item = model.selectedItem, item.id == id, model.seenPhotos.showsLargePhoto(of: item) {
            return largeNumber.map(Int64.init)
        }
        return model.visibleItemIDs.contains(id) ? scene.seen(id).map(Int64.init) : nil
    }

    private func select() {
        guard let id = itemIDs.randomElement(using: &random) else { return }
        switch Int.random(in: 0..<4, using: &random) {
        case 0...1: model.selectAllItems(activating: nil)
        case 2: model.toggleItem(id)
        default: model.selectItem(id)
        }
        noteChoice()
    }

    /// Without a picture, I choose a photo by its name and its details.
    private func noteChoice() {
        for id in model.selection.itemIDs.subtracting(chosen) {
            seen[id] = scene.folder.item(id)?.fileSize
        }
        chosen = model.selection.itemIDs
        forgetWhatIDidNotLookAt()
    }

    /// With too many selected, the window only remembers those that I looked at one by one.
    private func forgetWhatIDidNotLookAt() {
        lookedAt.formIntersection(chosen)
        if let active = model.selectedItem { lookedAt.insert(active.id) }
        seen = seen.filter { chosen.contains($0.key) && (!hasTooMany || lookedAt.contains($0.key)) }
    }

    private func look() throws {
        let selected = model.selection.itemIDs
        for id in selected.subtracting(chosen) {
            // I didn't select this one.
            let item = try #require(scene.folder.item(id))
            #expect(seenInPlace[item.displayName] == item.fileSize, "seed \(seed): it isn't the one that I saw")
            seen[id] = item.fileSize
            counts.followed += 1
        }
        chosen = selected
        forgetWhatIDidNotLookAt()
        for id in itemIDs { see(id) }
    }

    private func see(_ id: Int64) {
        guard let number = onScreen(id) else { return }
        // A missing photo keeps its thumbnail beside that of the one in its place.
        if let item = scene.folder.item(id), !item.isMissing { seenInPlace[item.displayName] = number }
        if chosen.contains(id), !hasTooMany || id == model.selectedItemID { seen[id] = number }
    }

    // MARK: What I give

    private func give(_ gift: Gift) async throws {
        // Often one that chidori doesn't know yet. By chance alone, that would be rare.
        if let new = scene.folder.items.first(where: { item in
            onScreen(item.id).map { $0 != item.fileSize } == true
        }), model.loupe == nil, Bool.random(using: &random) {
            model.selectItem(new.id)
            noteChoice()
        }
        try look()
        let wasTooMany = hasTooMany
        if wasTooMany {
            await gift.give(in: model)
            #expect(gift.hasFailed(in: model), "seed \(seed): so many can't be changed, in Loupe view either")
            // Then I keep only the active one, whose details the window may have released since I saw it.
            model.selectItem(model.selectedItemID)
            noteChoice()
        }
        let isLoupe = model.loupe != nil
        let ids = model.selection.itemIDs
        guard !ids.isEmpty else { return }
        // With too many, a photo that I go to for the first time counts as it is then, as with one selected
        // photo. For the others, the last picture in their place counts too: one can have become the active
        // photo a moment ago, while I saw its thumbnail.
        let meant = ids.map { id -> Set<Int64> in
            guard let last = seen[id] else { return [] }
            let inPlace = model.labelLimit == 1 ? scene.folder.item(id).flatMap { seenInPlace[$0.displayName] } : nil
            return [last, inPlace ?? last]
        }
        let before = try scene.having(gift)
        await gift.give(in: model)
        let new = try scene.having(gift).subtracting(before)
        if gift.hasFailed(in: model) {
            #expect(new.isEmpty, "seed \(seed)")
            counts.refused += 1
            counts.refusedInLoupe += isLoupe ? 1 : 0
            counts.refusedForSeveralInLoupe += isLoupe && ids.count > 1 ? 1 : 0
            counts.refusedAfterTooMany += wasTooMany ? 1 : 0
        } else {
            #expect(try scene.have(gift, ids), "seed \(seed): a selected photo was left out, and nothing says so")
            counts.given += 1
            counts.givenInLoupe += isLoupe ? 1 : 0
            counts.givenToSeveralInLoupe += isLoupe && ids.count > 1 ? 1 : 0
            counts.givenAfterTooMany += wasTooMany ? 1 : 0
        }
        let others = new.subtracting(meant.joined())
        #expect(others.count <= meant.count(where: \.isEmpty), "seed \(seed): \(gift) for \(new) instead of \(meant)")
        // Also what was wrong, so that it is reported once.
        given[gift, default: []].formUnion(new)
    }
}

/// `CHIDORI_SEEN_PHOTO_SEEDS=500 just test --filter everyLabelIsOnAPhotoThatISaw` tries more, and
/// `CHIDORI_SEEN_PHOTO_FIRST_SEED=501` begins with another one.
private let seedCount = ProcessInfo.processInfo.environment["CHIDORI_SEEN_PHOTO_SEEDS"].flatMap(UInt64.init) ?? 12
private let firstSeed = ProcessInfo.processInfo.environment["CHIDORI_SEEN_PHOTO_FIRST_SEED"].flatMap(UInt64.init) ?? 1

@MainActor
@Test func everyLabelIsOnAPhotoThatISawInItsPlace() async throws {
    var counts = Viewer.Counts()
    for seed in firstSeed..<firstSeed + seedCount {
        let viewer = try await Viewer(seed: seed)
        defer { viewer.scene.remove() }
        for _ in 0..<250 { try await viewer.act() }
        counts += viewer.counts
    }
    // Otherwise it would prove nothing. By chance, a few seeds have none of some.
    let seeds = Int(seedCount)
    #expect(counts.given >= seeds * 5 && counts.givenInLoupe >= seeds && counts.givenAfterTooMany >= seeds / 2, "\(counts)")
    #expect(counts.refused >= seeds && counts.refusedInLoupe >= seeds / 4 && counts.refusedAfterTooMany >= seeds / 12, "\(counts)")
    #expect(counts.givenToSeveralInLoupe >= seeds / 2 && counts.refusedForSeveralInLoupe >= seeds / 4, "\(counts)")
    #expect(counts.followed >= seeds / 50, "\(counts)")
}
#endif
