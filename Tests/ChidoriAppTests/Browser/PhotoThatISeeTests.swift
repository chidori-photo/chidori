// Scenarios: features/labeling/photo-i-see.feature
#if DEBUG
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// What is in the files on the NAS: one number for each photo, which its thumbnail and its fingerprint show.
private final class Pictures: ThumbnailGenerator, ContentHasher {
    private let numbers = Mutex<[String: UInt8]>([:])

    func set(_ files: [String: UInt8]) { numbers.withLock { $0 = files } }

    private func number(_ path: String) throws -> UInt8 {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let number = numbers.withLock({ $0[name] }) else { throw ImageDecodingError.unreadable }
        return number
    }

    func thumbnailJPEG(
        atPath path: String, kind: MediaKind, spec: ThumbnailSpec, cancellation: ReadCancellation
    ) throws -> Data {
        Data([0xFF, 0xD8, 0xFF, 0xE0, try number(path), 0xFF, 0xD9])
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
    let checks = AppTestGate()
    private let pictures = Pictures()
    var model: AppModel { folder.model }

    init(loader: NumberedPhotoLoader = NumberedPhotoLoader()) async throws {
        folder = try await LargeFolder(
            names: Self.start.keys.sorted(), hasher: pictures, thumbnailGenerator: pictures,
            largePhotoLoader: loader, clock: clock)
        save(Self.start)
        try await folder.refresh(.manual)
        try await loadDetails()
        try #require(Set(folder.items.map(\.fileSize)) == [1, 2, 3])
    }

    /// Changes the files on the NAS. Nobody tells chidori.
    func save(_ files: [String: UInt8]) {
        pictures.set(files)
        folder.fileSystem.setListing(files.sorted { $0.key < $1.key }.map {
            FileEntry(name: $0.key, kind: .regularFile, fileSize: Int64($0.value), modifiedAt: Int64($0.value) * 10_000)
        }, at: LargeFolder.photosPath)
    }

    /// Photo 9 is saved in the place of photo 1.
    func replaceFirst() { save(Self.start.merging(["1.jpg": 9]) { $1 }) }

    func holdChecks() { folder.fileSystem.setBeforeListing { [checks] _ in checks.blockUntilOpen() } }

    /// Reads the details of all photos, as their cells do.
    func loadDetails() async throws {
        let model = model
        model.loadItemsIfNeeded(ids: try #require(model.folderContents?.snapshot.itemIDs))
        await waitUntil { model.queuedItemLoadIDs.isEmpty && model.pendingItemLoads.isEmpty }
    }

    /// Asks for the thumbnails that aren't there yet, as cells in view do.
    func seeThumbnails() async {
        let (model, ids) = (model, folder.items.map(\.id))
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
        case .label: await model.chooseSelectedItemLabel(.red)
        case .rating:
            model.rateSelectedPhotos(.stars(.three))
            await model.newestChange?.value
        case .keyword: await model.addKeywords("Boats")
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
    let scene = try await SeenFolder()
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

    // The check that began when I saw it goes on. Nothing else starts one here.
    scene.checks.open()
    await waitUntil { (try? scene.catalog().contains { $0.fileSize == 9 }) == true && !model.isRescanning }
    try await scene.loadDetails()
    await scene.seeThumbnails()
    let new = try scene.first
    try #require(new.fileSize == 9 && scene.seen(new.id) == 9)
    #expect(!model.selection.contains(new.id), "I have to select it")
    model.selectItem(new.id)
    await gift.give(in: model)
    #expect(!gift.isRefused(in: model))
    #expect(try scene.gifted() == [9])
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
    let scene = try await SeenFolder()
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
    let scene = try await SeenFolder()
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

@MainActor
@Test func theEarlierPhotoIsShownOnceItIsBack() async throws {
    let scene = try await SeenFolder()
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

// MARK: - In Loupe view

extension WindowTests {
    /// The thumbnail is from before, so only the large photo shows the new one.
    @Test func aNewPhotoThatISeeLargeGetsNoLabelBeforeChidoriKnowsIt() async throws {
        let scene = try await SeenFolder()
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
        await waitUntil { app.sharpNumber == 1 }
        try #require(scene.seen(id) == 1)

        await model.chooseSelectedItemLabel(.red)
        #expect(model.labelError == .itemMoved)
        #expect(try scene.gifted() == [])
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

/// Replaces, deletes and puts back files behind chidori's back, looks at the photos and labels them. Remembers
/// which photos I saw in the place of each selected item, from the pixels of its thumbnail.
@MainActor
private struct Viewer {
    let scene: SeenFolder
    private var random: SplitMix64
    private var files = SeenFolder.start
    private var newest: UInt8 = 9
    /// All that were ever in the folder, by name.
    private var known = SeenFolder.start.mapValues { [$0] }
    /// By the ID of a selected item.
    private var chosen: [Int64: Set<Int64>] = [:]
    /// The photos that I gave a label.
    private var given: Set<Int64> = []
    private(set) var labeled = 0
    private(set) var refused = 0

    private var model: AppModel { scene.model }

    init(seed: UInt64) async throws {
        random = SplitMix64(seed: seed)
        scene = try await SeenFolder()
    }

    mutating func act() async throws {
        switch Int.random(in: 0..<14, using: &random) {
        case 0...1: change()
        case 2...4: await scene.seeThumbnails()
        case 5: model.releaseThumbnails()
        case 6...8: select()
        case 9: try await scene.folder.refresh(.folderOpen)
        case 10: await model.refreshLibrary()
        case 11: scene.clock.advance(by: 61_000)
        default: try await label()
        }
        try await scene.loadDetails()
        look()
        #expect(try scene.gifted().isSubset(of: given), "a photo that I never gave it to has the label")
    }

    private mutating func change() {
        guard let name = known.keys.sorted().randomElement(using: &random) else { return }
        switch Int.random(in: 0..<4, using: &random) {
        case 0: files[name] = nil
        case 1: files[name] = known[name]?.randomElement(using: &random)
        default:
            newest += 1
            files[name] = newest
            known[name, default: []].append(newest)
        }
        scene.save(files)
    }

    private mutating func select() {
        guard let id = model.folderContents?.snapshot.itemIDs.randomElement(using: &random) else { return }
        switch Int.random(in: 0..<4, using: &random) {
        case 0: model.selectAllItems(activating: nil)
        case 1: model.toggleItem(id)
        default: model.selectItem(id)
        }
        look()
    }

    /// Notes what I see of the selected photos. Without a thumbnail, I go by the name and the details.
    private mutating func look() {
        chosen = chosen.filter { model.selection.contains($0.key) }
        for id in model.selection.itemIDs {
            if let number = scene.seen(id) {
                chosen[id, default: []].insert(Int64(number))
            } else if chosen[id] == nil, let item = scene.folder.item(id) {
                chosen[id] = [item.fileSize]
            }
        }
    }

    private mutating func label() async throws {
        look()
        guard !chosen.isEmpty else { return }
        let before = try scene.gifted()
        let meant = chosen
        await model.setSelectedItemLabel(.red)
        let new = try scene.gifted().subtracting(before)
        if model.labelError == nil {
            #expect(meant.values.allSatisfy { $0.count == 1 }, "I saw two photos in one place: \(meant)")
            labeled += 1
        } else {
            #expect(new.isEmpty)
            refused += 1
        }
        let wanted = meant.values.filter { $0.count == 1 }.reduce(into: Set<Int64>()) { $0.formUnion($1) }
        #expect(new.isSubset(of: wanted), "\(new) of \(meant)")
        // Also what was wrong, so that it is reported once.
        given.formUnion(new)
    }
}

/// `CHIDORI_SEEN_PHOTO_SEEDS=500 just test --filter everyLabelIsOnAPhotoThatISaw` tries more.
private let seedCount = ProcessInfo.processInfo.environment["CHIDORI_SEEN_PHOTO_SEEDS"].flatMap(UInt64.init) ?? 12

@MainActor
@Test(arguments: 1...seedCount)
private func everyLabelIsOnAPhotoThatISawInItsPlace(seed: UInt64) async throws {
    var viewer = try await Viewer(seed: seed)
    defer { viewer.scene.remove() }
    for _ in 0..<150 { try await viewer.act() }
    // Otherwise it would prove nothing.
    #expect(viewer.labeled >= 3 && viewer.refused >= 1, "\(viewer.labeled), \(viewer.refused)")
}
#endif
