// Scenarios: features/browsing/folder-refresh.feature (@ui)
#if DEBUG
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// Trip in the order of its names, with the details of its first photos.
@MainActor
private func openTrip() async throws -> (browser: ShuffledBrowser, photos: [Int64]) {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    let photos = Array(try browser.ids(in: browser.trip).prefix(6))
    try await browser.show(photos)
    return (browser, photos)
}

@MainActor
private extension ShuffledBrowser {
    /// Reads the photos as they are now, as their cells do after a check of the folder.
    func show(_ photos: [Int64]) async throws {
        await model.refreshLibrary()
        model.loadItemsIfNeeded(ids: photos)
        let model = model
        await waitUntil { model.queuedItemLoadIDs.isEmpty && model.pendingItemLoads.isEmpty }
        for photo in photos {
            try #require(try model.folderContents?.loadedItems[photo]?.fileSize == item(photo).fileSize)
        }
    }

    /// Another file takes the name of each of these photos.
    func replace(_ photos: [Int64]) throws {
        for (number, photo) in photos.enumerated() {
            try save(Int64(number) + 1, as: item(photo).displayName, in: trip)
        }
    }
}

@MainActor
@Test func onlyTheReplacedOnesOfSeveralPhotosAreDeselected() async throws {
    let (browser, photos) = try await openTrip()
    defer { browser.remove() }
    let model = browser.model
    model.selection = MediaSelection(Set(photos), activeID: photos[1])
    let revision = model.selectionRevision
    try browser.replace([photos[1], photos[2], photos[4]])
    await model.readSelectedItems(using: try #require(model.environment))
    #expect(model.selection == MediaSelection([photos[0], photos[3], photos[5]], activeID: photos[3]))
    #expect(model.selectionRevision == revision + 1, "each change goes through the whole selection")
}

/// The next selected photo is active then, and the next range starts there.
@MainActor
@Test func aRangeBeginsAnewIfThePhotoItStartsAtIsReplaced() async throws {
    let (browser, photos) = try await openTrip()
    defer { browser.remove() }
    let model = browser.model
    model.selectItem(photos[0])
    model.extendSelection(to: photos[3])
    try browser.replace([photos[0]])
    try await browser.show(photos)
    #expect(model.selection == MediaSelection(Set(photos[1...3]), activeID: photos[1]))
    model.extendSelection(to: photos[5])
    #expect(model.selection.itemIDs == Set(photos[1...5]))
    #expect(model.selectedItemID == photos[1])
}

/// Loupe view stays open. It goes on to the next selected photo, or says that none is selected.
@MainActor
@Test(arguments: [false, true])
func aReplacedPhotoLeavesLoupeView(othersAreSelected: Bool) async throws {
    let (browser, photos) = try await openTrip()
    defer { browser.remove() }
    let model = browser.model
    model.selectItem(photos[0])
    if othersAreSelected { model.toggleItem(photos[2]) }
    model.openLoupe()
    try browser.replace([photos[0]])
    try await browser.show(photos)
    #expect(model.loupe != nil)
    #expect(model.selectedItemID == (othersAreSelected ? photos[2] : nil))
    await model.setSelectedItemLabel(.red)
    #expect(try browser.item(photos[0]).colorLabel == nil)
    #expect(try browser.item(photos[2]).colorLabel == (othersAreSelected ? .red : nil))
    #expect(model.labelError == (othersAreSelected ? nil : .nothingSelected))
}

@MainActor
@Test func aPhotoThatWasOnlyMovedStaysSelected() async throws {
    let (browser, photos) = try await openTrip()
    defer { browser.remove() }
    let model = browser.model
    model.selection = MediaSelection([photos[0], photos[2]], activeID: photos[0])
    try browser.move(photos[0], to: browser.day)
    try browser.move(photos[2], to: browser.day)
    try await browser.show(photos)
    #expect(model.folderContents?.loadedItems[photos[0]]?.folderID == browser.day.id)
    #expect(model.selection == MediaSelection([photos[0], photos[2]], activeID: photos[0]))
}

/// The details of a photo as the window had them, and as they are now.
private struct Details: Sendable {
    var name = "a.jpg"
    var size: Int64 = 100
    var modifiedAt: Int64 = 5_000
    /// The content, or nil if nobody has read it yet.
    var content: Character?
    var isMissing = false

    func item() throws -> MediaItem {
        try MediaItem(
            id: 1, volumeID: 1, folderID: 1, kind: .photo, path: RelativePath("Library/\(name)"),
            metadata: .photo(PhotoMetadata()), fileSize: size, modifiedAt: modifiedAt, dateAdded: 1,
            contentFingerprint: content.map {
                try ContentFingerprint(fileSize: size, sha256: String(repeating: $0, count: 64))
            },
            isMissing: isMissing)
    }
}

/// The same rule as for what the user gave to a photo (decision 0017, section 8).
@Test(arguments: [
    (Details(), Details(name: "b.jpg"), false),
    (Details(), Details(isMissing: true), false),
    (Details(), Details(content: "a"), false),
    (Details(), Details(modifiedAt: 5_999), false),
    (Details(content: "a"), Details(modifiedAt: 9_000, content: "a"), false),
    (Details(), Details(size: 200), true),
    (Details(), Details(modifiedAt: 6_000), true),
    (Details(content: "a"), Details(modifiedAt: 6_000), true),
    (Details(name: "b.jpg"), Details(size: 200), true),
    (Details(content: "a"), Details(modifiedAt: 6_000, content: "b"), true),
    // A twin that was there unnoticed when I labeled it.
    (Details(content: "a"), Details(content: "b"), false),
] as [(Details, Details, Bool)])
private func onlyAnotherFileIsAnotherPhoto(before: Details, now: Details, isAnother: Bool) throws {
    #expect(try now.item().isAnotherPhoto(than: before.item()) == isAnother)
}
#endif
