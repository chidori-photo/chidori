// Scenarios: features/labeling/color-labels.feature, features/browsing/filtered-photos-stay.feature (@ui)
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

/// Whether the photo that took the place of another one is still there.
private enum Place: CaseIterable {
    case sameName, movedToSubfolder
}

/// What the window shows when I press the next key. It is still reading, because of the refused
/// change.
private enum Shown: CaseIterable {
    case myPhoto, theOtherOne
}

/// A selected photo that another one replaced, which has its ID now. The window doesn't show that
/// yet. A change that I made before waits in line, and is refused once `line` opens.
@MainActor
private struct ReplacedPhoto {
    let browser: ShuffledBrowser
    let id: Int64
    let line = AppTestGate()
    var model: AppModel { browser.model }

    init(refusing change: PhotoChange, _ place: Place, isFiltered: Bool = false) async throws {
        browser = try await ShuffledBrowser(showsSubfolders: true)
        id = try #require(browser.ids(in: browser.trip).first)
        let (model, id, line) = (browser.model, id, line)
        let name = try browser.item(id).displayName
        try browser.save(1, as: name, in: browser.trip)
        try await show { $0.fileSize == 1 }
        if isFiltered { await model.filter(labels: [nil], rating: .unrated) }
        model.selectItem(id)
        model.afterEarlierChanges { _ in await line.wait() }
        try change.make(in: model)
        try browser.save(2, as: name, in: browser.trip)
        if place == .movedToSubfolder {
            try browser.prepareMatch(of: id, showing: 2).match()
        }
        try #require(model.selection.itemIDs == [id])
        try #require(try browser.item(id).fileSize == 2)
    }

    func show(_ isShown: @escaping (MediaItem) -> Bool) async throws {
        await model.refreshLibrary()
        model.loadItemsIfNeeded(ids: [id])
        // Also until nothing is left to read: a late answer would already know the next file.
        await waitUntil {
            model.folderContents?.loadedItems[id].map(isShown) == true
                && reads == nil
        }
    }

    /// What the window is still reading, for the message of a failure.
    var reads: String? {
        let isLoading = model.endedLoadGeneration != model.loadGeneration
        let items = model.queuedItemLoadIDs.union(model.pendingItemLoads)
        return isLoading || !items.isEmpty ? "library: \(isLoading), photos: \(items)" : nil
    }

    /// Lets the change be refused, and goes on when the window shows this. It can't finish reading
    /// before `browser.releaseReads`.
    func refuse(showing shown: Shown = .myPhoto) async throws {
        let failures = model.failedChangeCount
        let details = await browser.holdReadsOfSelectedPhoto()
        line.open()
        await waitUntil {
            model.failedChangeCount > failures && browser.catalog.isHolding && details.didEnter
        }
        try #require(model.selection.itemIDs == [id], "reading \(reads ?? "nothing"), item \(shownSize)")
        if shown == .theOtherOne {
            details.release()
            await waitUntil { model.folderContents?.loadedItems[id]?.fileSize == 2 }
        }
    }

    var shownSize: String { model.folderContents?.loadedItems[id].map { "of size \($0.fileSize)" } ?? "not loaded" }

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

/// All pairs of changes, for each place and moment.
private let pairs = Shown.allCases.flatMap { shown in
    Place.allCases.flatMap { place in
        PhotoChange.allCases.flatMap { refused in PhotoChange.allCases.map { (shown, place, refused, $0) } }
    }
}

/// After a refused change, the window reads the photo again. Until it has found out that this is
/// another photo, its ID is still selected. Then it shows that one, and reads on for a moment.
@MainActor
@Test(arguments: pairs)
private func nothingChangesThePhotoThatTookThePlaceOfARefusedOne(
    shown: Shown, place: Place, refused: PhotoChange, next: PhotoChange
) async throws {
    let photo = try await ReplacedPhoto(refusing: refused, place)
    defer { photo.remove() }
    let model = photo.model
    try await photo.refuse(showing: shown)
    try next.make(in: model)
    photo.browser.releaseReads()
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

/// There, a change waits for nothing but this: neither for the filter nor for changes before it. The
/// window reads the photo only once the filter has answered, so it can't show the other one before.
@MainActor
@Test(arguments: pairs.filter { $0.0 == .myPhoto }.map { ($0.1, $0.2, $0.3) })
private func norInAFilteredFolder(place: Place, refused: PhotoChange, next: PhotoChange) async throws {
    let photo = try await ReplacedPhoto(refusing: refused, place, isFiltered: true)
    defer { photo.remove() }
    let model = photo.model
    let probe = try #require(model.probeFilter())
    let answer = AppTestGate()
    defer { answer.open() }
    probe.holdNextSearch(with: answer)
    #expect(model.canChangePhotos && model.canLabelSelectedItem, "it isn't refused yet")
    let failures = model.failedChangeCount
    photo.browser.catalog.hold(refreshes: true)
    photo.line.open()
    await waitUntil { model.failedChangeCount > failures && photo.browser.catalog.isHolding }
    try #require(model.selection.itemIDs == [photo.id], "reading \(photo.reads ?? "nothing"), item \(photo.shownSize)")
    #expect(!model.canChangePhotos && !model.enablesPhotoChanges && !model.canLabelSelectedItem)
    try next.make(in: model)
    // The photos that were read are in view only once the filter has answered.
    photo.browser.releaseReads()
    await waitUntil { probe.searches.count == 1 && photo.reads == nil }
    await model.leaveTurns()
    #expect(!model.canChangePhotos)
    try next.make(in: model)
    answer.open()
    await model.newestChange?.value
    try photo.expectNoChange()
    #expect(refused.isRefused(in: model))
    #expect(!model.selection.contains(photo.id))

    await waitUntil { model.canChangePhotos }
    model.selectItem(photo.id)
    try next.make(in: model)
    await model.newestChange?.value
    let item = try photo.browser.item(photo.id)
    #expect(try item.rating != .unrated || item.colorLabel != nil || !model.savedKeywords(ofItem: photo.id).isEmpty)
}

/// chidori stays open because of the refused change, and doesn't wait until the photo is read.
@MainActor
@Test(arguments: pairs)
private func norAfterChidoriStayedOpenBecauseOfIt(
    shown: Shown, place: Place, refused: PhotoChange, next: PhotoChange
) async throws {
    let photo = try await ReplacedPhoto(refusing: refused, place)
    defer { photo.remove() }
    let model = photo.model
    var answer: Bool?
    #expect(!model.canQuit { answer = $0 })
    try await photo.refuse(showing: shown)
    await waitUntil { answer != nil }
    #expect(answer == false)
    #expect(refused.isRefused(in: model))
    try next.make(in: model)
    photo.browser.releaseReads()
    await waitUntil { model.canChangePhotos }
    #expect(!model.selection.contains(photo.id))
    await model.newestChange?.value
    try photo.expectNoChange()
}

/// The window finds the new file without a refused change, as after a check of the folder.
@MainActor
@Test(arguments: PhotoChange.allCases)
private func aKeyReachesNoPhotoOnceTheWindowShowsTheOneThatReplacedMine(change: PhotoChange) async throws {
    let photo = try await ReplacedPhoto(refusing: change, .sameName)
    defer { photo.remove() }
    let model = photo.model
    try await photo.show { $0.fileSize == 2 }
    #expect(model.selection.isEmpty)
    photo.line.open()
    await model.newestChange?.value
    #expect(change.isRefused(in: model))
    try change.make(in: model)
    await model.newestChange?.value
    try photo.expectNoChange()
}

/// Another change is still being saved, so chidori hasn't said yet that it stays open.
@MainActor
@Test(arguments: Place.allCases, PhotoChange.allCases)
private func aKeyPressedWhileQuittingDoesNotHideTheRefusal(place: Place, change: PhotoChange) async throws {
    let photo = try await ReplacedPhoto(refusing: change, place)
    defer { photo.remove() }
    let model = photo.model
    let gate = AppTestGate()
    defer { gate.open() }
    model.afterEarlierChanges { _ in await gate.wait() }
    var answer: Bool?
    #expect(!model.canQuit { answer = $0 })
    try await photo.refuse()
    await waitUntil { change.isRefused(in: model) }
    // It says something else for the moment.
    try change.make(in: model)
    gate.open()
    await waitUntil { answer != nil }
    #expect(answer == false)
    #expect(change.isRefused(in: model))
    photo.browser.releaseReads()
    await waitUntil { model.canChangePhotos }
    #expect(!model.selection.contains(photo.id))
    try photo.expectNoChange()
}

/// By then the window has read the photo again and deselected it, so the next key does nothing, or I
/// selected too many. chidori still stays open because of the refused change.
@MainActor
@Test(arguments: PhotoChange.allCases, [false, true])
private func aKeyThatDoesNothingWhileQuittingDoesNotHideTheRefusal(
    change: PhotoChange, tooManyAreSelected: Bool
) async throws {
    let photo = try await ReplacedPhoto(refusing: change, .sameName)
    defer { photo.remove() }
    let model = photo.model
    let gate = AppTestGate()
    defer { gate.open() }
    model.afterEarlierChanges { _ in await gate.wait() }
    var answer: Bool?
    #expect(!model.canQuit { answer = $0 })
    try await photo.refuse()
    await waitUntil { change.isRefused(in: model) }
    photo.browser.releaseReads()
    await waitUntil { model.canChangePhotos }
    model.selection = tooManyAreSelected ? MediaSelection(Set(1...100_001), activeID: 1) : MediaSelection()
    try change.make(in: model)
    #expect(!change.isRefused(in: model), "it says something else for the moment")
    gate.open()
    await waitUntil { answer != nil }
    #expect(answer == false)
    #expect(change.isRefused(in: model))
}

@MainActor
@Test(arguments: [
    .stillChanging, .marksNotRead, .nothingSelected, .tooManyItems(100_001), .noChosenKeyword, .cantGetKeywords,
] as [KeywordActionError])
func aKeyBetweenTwoRefusedKeywordsLeavesBothInTheMessage(key: KeywordActionError) throws {
    let (model, _) = try makeKeywordModel()
    model.quitting = .init(failuresBefore: 0)
    model.sayNotChanged(added: "Rome", .itemMoved)
    model.setKeywordError(key)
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
    _ = await earlier.value
    #expect(!model.canChangePhotos)
    gate.release()
    _ = await last.value
    #expect(model.canChangePhotos)
}
#endif
