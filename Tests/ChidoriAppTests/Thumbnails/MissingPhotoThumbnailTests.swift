// Scenarios: features/thumbnails/missing-photos.feature (@ui)
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// MARK: - In a cell

@MainActor
private extension CellOnScreen {
    /// Where a badge is in the cell, in points from its top left corner. Nil without one.
    func frame(of badge: (ThumbnailCollectionItem) -> NSView?) throws -> CGRect? {
        _ = try picture()
        guard let badge = badge(cell) else { return nil }
        let frame = badge.convert(badge.bounds, to: cell.view)
        return CGRect(
            x: frame.minX, y: cell.view.bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }

    var caption: String {
        cell.view.subviews.compactMap { $0 as? NSTextField }.last?.stringValue ?? ""
    }
}

@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func aMissingPhotoIsPalerAndSaysSo(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    for kind in [MediaKind.photo, .video] {
        let photo = try loadedThumbnail(.square, color: .red)
        func middle() throws -> CellPicture.Pixel {
            let picture = try shown.picture()
            return picture[picture.thumbnail.midX, picture.thumbnail.midY]
        }
        shown.show(try cellItem(kind: kind), photo)
        let strong = try middle()
        #expect(shown.cell.missingBadge == nil)
        shown.show(try cellItem(kind: kind, isMissing: true), photo)
        let pale = try middle()
        let background = try shown.picture()[0, 0]
        #expect(pale.saturation > 0.1, "\(kind): its colors can still be told")
        #expect(pale.contrast(to: background) < strong.contrast(to: background) / 1.5, "\(kind): paler")
        #expect(shown.caption.hasSuffix("Missing"))
        #expect(shown.cell.view.accessibilityLabel() == "beach.jpg, Missing")
        #expect(shown.cell.missingBadge != nil)

        // The same cell for the next photos.
        shown.show(try cellItem(kind: kind, rating: .rejected), photo)
        #expect(try middle() == pale, "as pale as a rejected one")
        #expect(shown.cell.missingBadge == nil, "but that has no triangle")
        shown.show(try cellItem(kind: kind, isMissing: true, rating: .rejected), photo)
        #expect(try middle() == pale, "not paler than either")
        #expect(shown.cell.missingBadge != nil)
        shown.show(try cellItem(kind: kind), photo)
        #expect(try middle() == strong)
        #expect(shown.cell.missingBadge == nil)
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func theTriangleSaysInWordsWhatItMeans(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    shown.show(try cellItem(isMissing: true), try loadedThumbnail(.square))
    let badge = try #require(shown.cell.missingBadge)
    #expect(badge.toolTip == nil, "the tooltip of the photo says it (thumbnail-tooltips.feature)")
    #expect(badge.accessibilityLabel() == "Missing")
    #expect(ExposedElement(shown.cell.view).all.map(\.text) == ["beach.jpg, Missing"], "and nothing else")
}

/// While the cache is looked at, and if it has none.
@MainActor
@Test(arguments: CellPlace.allCases)
func aMissingPhotoWithoutAThumbnailHasTheTriangle(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    shown.show(try cellItem(isMissing: true), nil)
    let symbol = try shown.picture()
    for state in [ThumbnailState.loading, .unavailable] {
        shown.show(try cellItem(), try loadedThumbnail(.square))
        shown.show(try cellItem(isMissing: true), try loadedThumbnail(.square))
        shown.show(try cellItem(isMissing: true), state)
        #expect(try shown.picture().showsSameThumbnail(as: symbol), "\(state)")
        #expect(shown.cell.missingBadge == nil, "the symbol says it")
        #expect(shown.caption == "Missing", "\(state)")
        #expect(shown.cell.view.accessibilityLabel() == "beach.jpg, Missing", "\(state)")
    }
    // An unsupported file never has a thumbnail.
    shown.show(try cellItem(kind: .unsupported, isMissing: true), nil)
    #expect(shown.caption == "Missing")
}

@MainActor
@Test(arguments: CellPlace.allCases, PhotoShape.allCases)
func theTriangleIsBesideTheBadgeForKeywords(place: CellPlace, shape: PhotoShape) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let photo = try loadedThumbnail(shape)
    shown.show(try cellItem(isMissing: true), photo)
    let alone = try #require(try shown.frame { $0.missingBadge })
    shown.show(try cellItem(hasKeywords: true), photo)
    let corner = try #require(try shown.frame { $0.keywordBadge })
    #expect(alone == corner)

    shown.show(try cellItem(isMissing: true, label: .red, rating: .stars(.five), hasKeywords: true), photo)
    #expect(try shown.frame { $0.keywordBadge } == corner)
    #expect(try shown.frame { $0.missingBadge } == corner.offsetBy(dx: -18, dy: 0))

    // The triangle goes, and the badge for keywords stays.
    shown.show(try cellItem(hasKeywords: true), photo)
    #expect(try shown.frame { $0.keywordBadge } == corner)
    #expect(try shown.frame { $0.missingBadge } == nil)
}

/// A panorama is narrower than both badges.
@MainActor
@Test(arguments: CellPlace.allCases)
func bothBadgesOfAPanoramaStayWithItsThumbnail(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let size = try #require(PixelSize(width: 20, height: 512))
    let photo = try #require(LargePhoto(
        size: size, fullSize: size, pixels: Data(repeating: 255, count: 20 * 512 * LargePhoto.bytesPerPixel)))
    shown.show(
        try cellItem(isMissing: true, hasKeywords: true), .loaded(try #require(DecodedThumbnail(photo))))
    let keywords = try #require(try shown.frame { $0.keywordBadge })
    let missing = try #require(try shown.frame { $0.missingBadge })
    let row = keywords.union(missing)
    #expect(!keywords.intersects(missing))
    #expect(abs(row.midX - (4 + place.side / 2)) <= 1, "\(row)")
    #expect(CGRect(x: 4, y: 4, width: place.side, height: place.side).contains(row), "\(row)")
}

@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func badgesAndSelectionOfAMissingPhotoAreAsStrongAsOthers(
    place: CellPlace, appearance: NSAppearance.Name
) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    for color in [NSColor.white, .black] {
        let photo = try loadedThumbnail(.square, color: color)
        shown.cell.selectionState = .none
        // First the badge and then the dimming, in the same cell.
        shown.show(try cellItem(hasKeywords: true), photo)
        shown.show(try cellItem(isMissing: true, hasKeywords: true), photo)
        let picture = try shown.picture()
        for badge in [try shown.frame { $0.keywordBadge }, try shown.frame { $0.missingBadge }] {
            let badge = try #require(badge)
            let symbol = try #require(picture.colors(in: badge).max { $0.luminance < $1.luminance })
            #expect(symbol.luminance > 0.99, "white, and not dimmed")
            #expect(symbol.contrast(to: picture[badge.minX + 0.5, badge.minY + 0.5]) >= 3)
        }
        shown.cell.selectionState = .selected
        let missing = try shown.picture()
        shown.show(try cellItem(hasKeywords: true), photo)
        let present = try shown.picture()
        let (x, y) = (missing.thumbnail.minX, missing.thumbnail.midY)
        #expect(missing[x, y] == present[x, y], "the frame")
    }
}

// MARK: - From the cache

/// Makes a different picture each time. A file with another time is another photo.
private final class ReplacedFiles: ThumbnailGenerator, ContentHasher, @unchecked Sendable {
    private let lock = NSLock()
    private var made: [String] = []

    var paths: [String] { lock.withLock { made } }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        let number = String(modifiedAt) + (path.hasSuffix("a.jpg") ? "1" : "2")
        return try ContentFingerprint(
            fileSize: size, sha256: String(repeating: "0", count: 64 - number.count) + number)
    }

    func thumbnailJPEG(
        atPath path: String, kind: MediaKind, spec: ThumbnailSpec, cancellation: ReadCancellation
    ) throws -> Data {
        let number = lock.withLock {
            made.append(path)
            return UInt8(made.count)
        }
        return Data([0xFF, 0xD8, 0xFF, 0xE0, number, 0xFF, 0xD9])
    }
}

/// Counts how often somebody asks where the volume is, which only a read needs.
private final class CountingMountResolver: VolumeMountResolver, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var lookups: Int { lock.withLock { count } }

    func mountPath(for volume: Volume) -> String? {
        lock.withLock { count += 1 }
        return "/Volumes/Test"
    }
}

@MainActor
private struct FolderWithLabeledPhoto {
    let folder: LargeFolder
    let files = ReplacedFiles()
    let mounts = CountingMountResolver()

    /// - Parameter isSeen: Whether the thumbnails were made while the photos were there.
    init(isSeen: Bool, decoder: any ThumbnailDecoder = FakeThumbnailDecoder()) async throws {
        folder = try await LargeFolder(
            names: ["a.jpg", "b.jpg"], hasher: files, thumbnailGenerator: files, thumbnailDecoder: decoder,
            thumbnailMountResolver: mounts)
        if isSeen {
            try await folder.scrollThroughFolder()
        } else {
            folder.model.loadItemsIfNeeded(ids: try #require(folder.model.folderContents?.snapshot.itemIDs))
            let model = folder.model
            await waitUntil { model.folderContents?.items.count == 2 }
        }
        // With a label, the item stays with its photo.
        let id = try #require(folder.item(named: "a.jpg")).id
        folder.model.selectItem(id)
        await folder.model.setSelectedItemLabel(.red)
        // Its file is read for that, which must be over before it is replaced.
        let store = folder.environment.catalogStore
        await waitUntil { (try? store.mediaItems(ids: [id]).first?.contentFingerprint) != nil }
    }

    /// Changes the files, checks the folder, and shows all photos.
    func change(to entries: [FileEntry]) async throws {
        folder.fileSystem.setListing(entries, at: LargeFolder.photosPath)
        try await folder.refresh(.manual)
        let model = folder.model
        let ids = try #require(model.folderContents?.snapshot.itemIDs)
        model.loadItemsIfNeeded(ids: ids)
        await waitUntil { model.queuedItemLoadIDs.isEmpty && model.pendingItemLoads.isEmpty }
        for id in ids {
            model.requestThumbnail(forItemID: id, priority: .visible, owner: UUID())
        }
        await waitUntil { ids.allSatisfy { ![nil, .loading].contains(model.thumbnailStates[$0]) } }
    }
}

@MainActor
@Test func aMissingPhotoKeepsItsThumbnailWithoutTheNAS() async throws {
    let test = try await FolderWithLabeledPhoto(isSeen: true)
    let folder = test.folder
    defer { folder.remove() }
    let photo = try #require(folder.item(named: "a.jpg"))
    let before = try #require(folder.thumbnail(of: photo.id))
    let (paths, lookups) = (test.files.paths, test.mounts.lookups)

    try await test.change(to: [LargeFolder.file("b.jpg")])
    #expect(folder.item(photo.id)?.isMissing == true)
    #expect(folder.thumbnail(of: photo.id) == before)
    // Another time, as after opening the folder again.
    folder.model.releaseThumbnails()
    folder.model.requestThumbnail(forItemID: photo.id, priority: .visible, owner: UUID())
    await waitUntil { folder.model.thumbnailStates[photo.id] != .loading }
    #expect(folder.thumbnail(of: photo.id) == before)
    #expect(test.files.paths == paths)
    #expect(test.mounts.lookups == lookups)

    // It comes back.
    try await test.change(to: [LargeFolder.file("a.jpg"), LargeFolder.file("b.jpg")])
    #expect(folder.item(photo.id)?.isMissing == false)
    #expect(folder.thumbnail(of: photo.id) == before)
    #expect(test.files.paths == paths)
}

@MainActor
@Test func aMissingPhotoThatWasNeverSeenIsNotAskedFor() async throws {
    let test = try await FolderWithLabeledPhoto(isSeen: false)
    let folder = test.folder
    defer { folder.remove() }
    let photo = try #require(folder.item(named: "a.jpg"))
    try await test.change(to: [LargeFolder.file("b.jpg")])
    #expect(folder.model.thumbnailStates[photo.id] == .unavailable)
    #expect(test.files.paths == [LargeFolder.photosPath + "/b.jpg"])
    // Nothing tries it again as if the NAS had been away.
    #expect(folder.model.outage.isEmpty)
}

/// Can't decode the first thumbnail that was made.
private struct DecoderForDamagedFile: ThumbnailDecoder {
    let isDamaged: @Sendable () -> Bool

    func decodeThumbnail(_ jpeg: Data) throws(LargePhotoError) -> LargePhoto {
        guard jpeg[4] != 1 || !isDamaged() else {
            throw .damaged
        }
        return try FakeThumbnailDecoder().decodeThumbnail(jpeg)
    }
}

@MainActor
@Test func aDamagedThumbnailOfAMissingPhotoIsNotMadeAgain() async throws {
    let isDamaged = AppTestFlag()
    let test = try await FolderWithLabeledPhoto(
        isSeen: true, decoder: DecoderForDamagedFile { isDamaged.isSet })
    let folder = test.folder
    defer { folder.remove() }
    let photo = try #require(folder.items.first { folder.thumbnail(of: $0.id).map { $0[16] == 1 } == true })
    let (paths, lookups) = (test.files.paths, test.mounts.lookups)
    isDamaged.set()
    try await test.change(to: ["a.jpg", "b.jpg"].filter { $0 != photo.displayName }.map { LargeFolder.file($0) })
    #expect(folder.item(photo.id)?.isMissing == true)
    #expect(folder.model.thumbnailStates[photo.id] == .unavailable)
    #expect(test.files.paths == paths)
    #expect(test.mounts.lookups == lookups)
}

private final class AppTestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

@MainActor
@Test func aReplacedPhotoAndTheNewOneHaveTheirOwnThumbnails() async throws {
    let test = try await FolderWithLabeledPhoto(isSeen: true)
    let folder = test.folder
    defer { folder.remove() }
    let old = try #require(folder.item(named: "a.jpg"))
    let before = try #require(folder.thumbnail(of: old.id))
    try await test.change(to: [LargeFolder.file("a.jpg", modifiedAt: 90_000), LargeFolder.file("b.jpg")])
    let new = try #require(folder.items.first { $0.displayName == "a.jpg" && $0.id != old.id })
    #expect(folder.item(old.id)?.isMissing == true && !new.isMissing)
    #expect(folder.thumbnail(of: old.id) == before)
    let after = try #require(folder.thumbnail(of: new.id))
    #expect(after != before)
}

/// The folder isn't checked before the cell asks, as when I have just opened it.
@MainActor
@Test func aMissingPhotoNeverShowsTheOneThatTookItsNameBeforeTheCheck() async throws {
    let test = try await FolderWithLabeledPhoto(isSeen: false)
    let folder = test.folder
    defer { folder.remove() }
    let old = try #require(folder.item(named: "a.jpg"))
    let files = [LargeFolder.file("a.jpg", modifiedAt: 90_000), LargeFolder.file("b.jpg")]
    folder.fileSystem.setListing(files, at: LargeFolder.photosPath)
    folder.model.requestThumbnail(for: old)
    await waitUntil { folder.thumbnail(of: old.id) != nil }

    try await test.change(to: files)
    #expect(folder.item(old.id)?.isMissing == true)
    #expect(folder.model.thumbnailStates[old.id] == .unavailable)
    let new = try #require(folder.items.first { $0.displayName == "a.jpg" && $0.id != old.id })
    #expect(folder.thumbnail(of: new.id) != nil)
}

// MARK: - Loupe view

extension WindowTests {
    @Test func loupeViewSaysThatAPhotoWithAThumbnailIsMissing() async throws {
        let model = PreviewFixtures.makeModel()
        let missing = try model.itemID("missing.jpg")
        model.thumbnailStates[missing] = PreviewFixtures.loadedThumbnail(seed: missing)
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        model.selectItem(missing)
        model.openLoupe()
        await waitUntil { (try? app.texts().contains("The file is missing.")) == true }
        #expect(app.drawnImage?.width == 320)
        #expect(!model.canZoomLoupe)
    }
}
#endif
