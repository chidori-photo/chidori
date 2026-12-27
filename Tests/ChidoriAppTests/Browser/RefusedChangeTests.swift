// Scenarios: features/labeling/color-labels.feature (@ui)
#if DEBUG
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// What a key, a menu or a panel can change of the selected photo.
private enum PhotoChange: CaseIterable {
    case rating, label, keyword

    /// Returns at once, as after pressing a key.
    @MainActor
    func make(in model: AppModel) throws {
        switch self {
        case .rating: model.rateSelectedPhotos(.stars(.three))
        case .label: Task.immediate { await model.setSelectedItemLabel(.red) }
        case .keyword:
            let rome = try #require(try KeywordPath.list(in: "Rome").first)
            model.changeSelectedKeyword(.add([.new(rome, inside: nil)]))
        }
    }

    /// Whether I read that the photo has moved or changed.
    @MainActor
    func isRefused(in model: AppModel) -> Bool {
        switch self {
        case .rating: model.ratingError == .itemMoved
        case .label: model.labelError == .itemMoved
        case .keyword: if case .notChanged(_, _, .itemMoved) = model.keywordError { true } else { false }
        }
    }
}

/// A photo that another one replaced, which has moved to a subfolder since. The window shows
/// that one already, under the ID that is still selected. A change that I made before waits in
/// line, and is refused once `line` opens.
@MainActor
private struct ReplacedPhoto {
    let browser: ShuffledBrowser
    let id: Int64
    let line = AppTestGate()
    var model: AppModel { browser.model }

    init(refusing change: PhotoChange) async throws {
        browser = try await ShuffledBrowser(showsSubfolders: true)
        id = try #require(browser.ids(in: browser.trip).first)
        let (model, id, line) = (browser.model, id, line)
        let name = try browser.item(id).displayName
        try browser.save(1, as: name, in: browser.trip)
        try await show { $0.fileSize == 1 }
        model.selectItem(id)
        model.afterEarlierChanges { _ in await line.wait() }
        try change.make(in: model)
        try browser.save(2, as: name, in: browser.trip)
        try await show { $0.fileSize == 2 }
        let day = browser.day.id
        try browser.prepareMatch(of: id, showing: 2).match()
        try await show { $0.folderID == day }
        try #require(model.selection.itemIDs == [id])
    }

    private func show(_ isShown: @escaping (MediaItem) -> Bool) async throws {
        await model.refreshLibrary()
        model.loadItemsIfNeeded(ids: [id])
        await waitUntil { model.folderContents?.loadedItems[id].map(isShown) == true }
    }

    /// Lets the change be refused. The window can't find out what became of the photo before the
    /// catalog is released.
    func refuse() async {
        let failures = model.failedChangeCount
        browser.catalog.hold(refreshes: true)
        line.open()
        await waitUntil { model.failedChangeCount > failures && browser.catalog.isHolding }
    }

    func expectNoChange() throws {
        let item = try browser.item(id)
        #expect(item.rating == .unrated && item.colorLabel == nil)
        #expect(try model.savedKeywords(ofItem: id).isEmpty)
    }

    func remove() {
        line.open()
        browser.remove()
    }
}

/// After a refused change, the window reads the photo again. Until it has found out that this is
/// another photo, that one is in view and still selected.
@MainActor
@Test(arguments: PhotoChange.allCases, PhotoChange.allCases)
private func nothingChangesThePhotoThatTookThePlaceOfARefusedOne(
    refused: PhotoChange, next: PhotoChange
) async throws {
    let photo = try await ReplacedPhoto(refusing: refused)
    defer { photo.remove() }
    let model = photo.model
    await photo.refuse()
    try #require(model.selection.itemIDs == [photo.id])
    try next.make(in: model)
    photo.browser.catalog.release()
    await model.newestChange?.value
    try photo.expectNoChange()
    #expect(refused.isRefused(in: model))
    #expect(!model.selection.contains(photo.id))

    // Selected again, it is the one that I see.
    await waitUntil { model.canChangePhotos }
    model.selectItem(photo.id)
    try next.make(in: model)
    await model.newestChange?.value
    let item = try photo.browser.item(photo.id)
    #expect(try item.rating != .unrated || item.colorLabel != nil || !model.savedKeywords(ofItem: photo.id).isEmpty)
}

/// chidori stays open because of the refused change, and doesn't wait until the photo is read.
@MainActor
@Test(arguments: PhotoChange.allCases, PhotoChange.allCases)
private func norAfterChidoriStayedOpenBecauseOfIt(refused: PhotoChange, next: PhotoChange) async throws {
    let photo = try await ReplacedPhoto(refusing: refused)
    defer { photo.remove() }
    let model = photo.model
    var answer: Bool?
    #expect(!model.canQuit { answer = $0 })
    await photo.refuse()
    await waitUntil { answer != nil }
    #expect(answer == false)
    #expect(refused.isRefused(in: model))
    try #require(model.selection.itemIDs == [photo.id])
    try next.make(in: model)
    photo.browser.catalog.release()
    await waitUntil { !model.selection.contains(photo.id) }
    await model.newestChange?.value
    try photo.expectNoChange()
    await waitUntil { model.canChangePhotos }
}

/// Another change is still being saved, so chidori hasn't said yet that it stays open.
@MainActor
@Test(arguments: PhotoChange.allCases)
private func aKeyPressedWhileQuittingDoesNotHideTheRefusal(change: PhotoChange) async throws {
    let photo = try await ReplacedPhoto(refusing: change)
    defer { photo.remove() }
    let model = photo.model
    let gate = AppTestGate()
    defer { gate.open() }
    model.afterEarlierChanges { _ in await gate.wait() }
    var answer: Bool?
    #expect(!model.canQuit { answer = $0 })
    await photo.refuse()
    await waitUntil { change.isRefused(in: model) }
    // It says something else for the moment.
    try change.make(in: model)
    gate.open()
    await waitUntil { answer != nil }
    #expect(answer == false)
    #expect(change.isRefused(in: model))
    photo.browser.catalog.release()
    await waitUntil { !model.selection.contains(photo.id) }
    try photo.expectNoChange()
}

@MainActor
@Test func aKeyBetweenTwoRefusedKeywordsLeavesBothInTheMessage() throws {
    let (model, _) = try makeKeywordModel()
    model.quitting = .init(failuresBefore: 0)
    model.sayNotChanged(added: "Rome", .itemMoved)
    model.setKeywordError(.stillChanging)
    model.sayNotChanged(added: "Paris", .itemMoved)
    #expect(model.keywordError == .notChanged(added: ["Rome", "Paris"], removed: [], .itemMoved))
}

/// While chidori wants to quit, one refused change doesn't wait for what the window reads after
/// the one before.
@MainActor
@Test func photosStayAsTheyAreUntilTheLastRefusedOneIsRead() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    model.environment?.getLibraryFolders = GetLibraryFolders(store: browser.store)
    let environment = try #require(model.environment)
    let ids = Array(browser.shown.prefix(2))
    let (first, second) = (
        model.photosToChange(MediaSelection(ids[0])), model.photosToChange(MediaSelection(ids[1])))
    browser.catalog.hold(refreshes: true)
    let earlier = Task.immediate { await model.readRefusedItems(first, known: [], using: environment) }
    await waitUntil { browser.catalog.isHolding }
    let gate = ReadGate()
    defer { gate.release() }
    browser.store.afterNextFolderListRead { gate.pass() }
    let last = Task.immediate { await model.readRefusedItems(second, known: [], using: environment) }
    await waitUntil { gate.didEnter }
    browser.catalog.release()
    await earlier.value
    #expect(!model.canChangePhotos)
    gate.release()
    await last.value
    #expect(model.canChangePhotos)
}
#endif
