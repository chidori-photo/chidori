// Scenarios: features/browsing/subfolders.feature
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let balanced = ShuffleSettings(configuration: .stratified(by: .folder))

@MainActor
private func turn(_ isOn: Bool, _ browser: ShuffledBrowser) async throws {
    await browser.model.setShowsSubfolders(isOn)
    try #require(browser.model.showsSubfolders == isOn, "the switch is \(isOn ? "on" : "off")")
}

@MainActor
private func apply(_ settings: ShuffleSettings, _ model: AppModel) async {
    await model.applyShuffleSettings(ShuffleSettingsChange(settings: settings, seed: .kept))
}

extension ShuffledBrowser {
    /// Photos of Day whose names and dates belong between those of Trip.
    fileprivate func mixPhotosOfDay() throws {
        try save(50, as: "t03 b.jpg", in: day)
        try save(200, as: "t07 b.jpg", in: day)
    }

    fileprivate func expectedOrder(_ order: FolderSortOrder, includesSubfolders: Bool) async throws -> [Int64] {
        guard let stored = order.stored else {
            let read = try await catalog.base.shuffleInput(
                of: Population(folderID: trip.id, includesSubfolders: includesSubfolders), for: .uniform,
                checkCancellation: {})
            return try OrderingSession(
                of: Population(folderID: trip.id, includesSubfolders: includesSubfolders), read: read,
                configuration: .uniform, seed: await seedInUse).snapshot.itemIDs
        }
        return try await sortedOrder(of: trip, stored, includesSubfolders: includesSubfolders)
    }
}

// MARK: - Off and on again

/// A cell asks for the details a moment before the photo goes. They come afterward, when it has no
/// place in the view.
@MainActor
@Test(arguments: [false, true])
func aPhotoThatWentWithTheSubfoldersIsShownAgainWithThem(isFiltered: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    if isFiltered { await model.filter(labels: [nil]) }
    // Not one of the first two, whose details come with the folder.
    let photo = try browser.ids(in: browser.day)[4]
    try #require(browser.shown.contains(photo))
    try await turn(false, browser)
    await model.waitForFilter()
    try #require(!browser.shown.contains(photo))
    model.loadItemsIfNeeded(ids: [photo])
    await waitUntil { model.itemLoadFlushTask == nil && model.pendingItemLoads.isEmpty }
    try await turn(true, browser)
    await model.waitForFilter()
    try #require(browser.shown.contains(photo) && !browser.shown.prefix(2).contains(photo))
    model.loadItemsIfNeeded(ids: [photo])
    await waitUntil { model.itemLoadFlushTask == nil && model.pendingItemLoads.isEmpty }
    #expect(model.folderContents?.loadedItems[photo]?.id == photo)
}

/// The cell asks while the filter still looks through the photos of the subfolders.
@MainActor
@Test func aPhotoThatWasAskedForTooEarlyIsShownWithTheSubfolders() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    await model.filter(labels: [nil])
    let photo = try browser.ids(in: browser.day)[4]
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    try await turn(true, browser)
    await waitUntil { probe.searches.count == 1 }
    model.loadItemsIfNeeded(ids: [photo])
    await waitUntil { model.itemLoadFlushTask == nil && model.pendingItemLoads.isEmpty }
    try #require(model.unavailableItemIDs == [photo] && !browser.shown.contains(photo))
    gate.open()
    await model.waitForFilter()
    try #require(browser.shown.contains(photo))
    model.loadItemsIfNeeded(ids: [photo])
    await waitUntil { model.itemLoadFlushTask == nil && model.pendingItemLoads.isEmpty }
    #expect(model.folderContents?.loadedItems[photo]?.id == photo)
}

/// It has left the folder, but the window doesn't know that yet. So its cell says that it can't be read,
/// instead of asking again and again.
@MainActor
@Test func aPhotoThatIsStillInViewButElsewhereCannotBeRead() async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let photo = try browser.ids(in: browser.day)[4]
    try browser.move(photo, to: browser.other)
    try #require(browser.shown.contains(photo) && model.folderContents?.loadedItems[photo] == nil)
    model.loadItemsIfNeeded(ids: [photo])
    await waitUntil { model.itemLoadFlushTask == nil && model.pendingItemLoads.isEmpty }
    #expect(model.unavailableItemIDs == [photo])
}

// MARK: - One switch counts for every folder and sort order

@MainActor
@Test(arguments: FolderSortOrder.allCases)
func theSwitchMixesThePhotosOfSubfoldersInEveryOrder(order: FolderSortOrder) async throws {
    let browser = try await ShuffledBrowser(order: order)
    defer { browser.remove() }
    try browser.mixPhotosOfDay()
    await browser.model.refreshLibrary()
    let own = try await browser.expectedOrder(order, includesSubfolders: false)
    try #require(browser.shown == own)

    try await turn(true, browser)
    #expect(browser.shown == (try await browser.expectedOrder(order, includesSubfolders: true)))
    #expect(browser.shown.count == 19)
    #expect(browser.model.folderContents?.snapshot.population.includesSubfolders == true)
    #expect(browser.model.folderSortOrder == order)
    if order.stored != nil {
        // Not folder by folder.
        let day = Set(try browser.ids(in: browser.day))
        let inDay = browser.shown.map(day.contains)
        #expect(zip(inDay, inDay.dropFirst()).count { $0 != $1 } > 1)
    }

    try await turn(false, browser)
    #expect(browser.shown == own)
    #expect(browser.model.folderSortOrder == order)
}

@MainActor
@Test func theSwitchStaysForOtherOrdersAndFoldersAndAfterARestart() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    try await turn(true, browser)
    await browser.model.setFolderSortOrder(.captureDate)
    #expect(browser.model.showsSubfolders)
    #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, .captureDate)))
    await browser.model.setFolderSortOrder(.random)
    #expect(browser.model.showsSubfolders)
    #expect(browser.shown.count == 17)
    await browser.model.setFolderSortOrder(.filename)
    let trip = browser.shown
    await browser.model.selectFolder(browser.other.id)
    #expect(browser.model.folderContents?.snapshot.population
        == Population(folderID: browser.other.id, includesSubfolders: true))
    await browser.model.selectFolder(browser.trip.id)

    try await browser.relaunch()
    #expect(browser.model.showsSubfolders)
    #expect(browser.shown == trip)
    try await turn(false, browser)
    try await browser.relaunch()
    #expect(!browser.model.showsSubfolders)
    #expect(try browser.shown == browser.ids(in: browser.trip))
}

/// What versions up to 0.1.3 saved, and the switch at the first start with this version.
@MainActor
@Test(arguments: [
    (FolderSortOrder.random, #""includesSubfolders":true"#, true),
    (.random, #""includesSubfolders":false"#, false),
    (.filename, #""includesSubfolders":true"#, false),
    // From a newer version. Version 0.1.3 showed only the folder then.
    (.random, #""includesSubfolders":true,"configuration":{"algorithmVersion":9}"#, false),
])
func theFirstStartTakesTheChoiceFromTheShuffleSettings(
    order: FolderSortOrder, choice: String, isOn: Bool
) throws {
    try withTemporaryDefaults { defaults in
        let configuration = choice.contains("configuration")
            ? "" : #","configuration":{"algorithmVersion":1,"grouping":"folder","strategy":"stratified"}"#
        defaults.set(order.rawValue, forKey: FolderSortPreferenceStore.defaultsKey)
        defaults.set(Data("{\(choice)\(configuration)}".utf8), forKey: ShuffleSettingsStore.settingsKey)
        @MainActor func start() -> AppModel {
            AppModel(
                sortPreferenceStore: FolderSortPreferenceStore(defaults: defaults),
                shuffleSettingsStore: ShuffleSettingsStore(defaults: defaults))
        }
        let model = start()
        #expect(model.showsSubfolders == isOn)
        #expect(model.shuffleSettings == (configuration.isEmpty ? .uniform : balanced))
        // From then on, the switch is on its own.
        let store = FolderSortPreferenceStore(defaults: defaults)
        store.save(order == .random ? .captureDate : .random)
        #expect(start().showsSubfolders == isOn)
        store.save(showsSubfolders: !isOn)
        #expect(start().showsSubfolders == !isOn)
    }
}

// MARK: - My place stays

@MainActor
@Test(arguments: [FolderSortOrder.filename, .random], [false, true])
func theSwitchKeepsTheSelectionAndTheActivePhoto(order: FolderSortOrder, isLoupe: Bool) async throws {
    let browser = try await ShuffledBrowser(order: order)
    defer { browser.remove() }
    let model = browser.model
    let photos = try browser.ids(in: browser.trip)
    model.selection = MediaSelection(Set(photos[3...6]), activeID: photos[5])
    if isLoupe { model.openLoupe() }

    try await turn(true, browser)
    #expect(model.selection.itemIDs == Set(photos[3...6]))
    #expect(model.selectedItemID == photos[5])
    let inDay = try #require(browser.ids(in: browser.day).first)
    model.toggleItem(inDay)
    model.chooseItem(inDay)
    try #require(model.selectedItemID == inDay)

    try await turn(false, browser)
    #expect(model.selection.itemIDs == Set(photos[3...6]), "the one in the subfolder isn't shown anymore")
    #expect(model.selectedItemID.map(photos[3...6].contains) == true)
    #expect((model.loupe != nil) == isLoupe)
}

@MainActor
@Test func thePhotoOfASubfolderIsThereAgainAfterARestart() async throws {
    let browser = try await ShuffledBrowser(order: .captureDate, showsSubfolders: true)
    defer { browser.remove() }
    try #require(browser.model.showsSubfolders)
    let photo = try #require(browser.ids(in: browser.day).last)
    browser.model.selectItem(photo)
    browser.model.recordScrollAnchor(
        BrowserScrollAnchor(
            itemID: photo, itemCanonicalKey: try browser.item(photo).path.canonicalKey, offsetX: 0, offsetY: 3),
        for: .grid)
    try await browser.relaunch()
    #expect(browser.model.selectedItemID == photo)
    #expect(browser.model.gridScrollRestore?.anchor.itemID == photo)
    #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, .captureDate)))
}

@MainActor
@Test func aFilterWorksWithAndWithoutSubfolders() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([1, 4, 9])
    let writer = try #require(browser.store.base as? any CatalogWriter)
    let inDay = try #require(browser.ids(in: browser.day).last)
    _ = try writer.setMediaItemColorLabels([browser.item(inDay)], label: .red)
    await model.filter(labels: [.red])
    let own = browser.shown
    try #require(own.count == 3)
    model.selectItem(own[1])

    await model.setShowsSubfolders(true)
    await model.waitForFilter()
    #expect(browser.shown == [inDay] + own)
    #expect(model.openContents?.allItems.count == 17)
    #expect(model.selectedItemID == own[1])
    await model.setShowsSubfolders(false)
    await model.waitForFilter()
    #expect(browser.shown == own)
    #expect(model.openContents?.allItems.count == 12)
    #expect(model.selectedItemID == own[1])
}

// MARK: - Photos that come and go

@MainActor
@Test(arguments: [false, true])
func sortedPhotosOfSubfoldersAppearWhileTheyAreIndexed(isPaused: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    try #require(browser.shown.count == 17)
    let selected = try #require(browser.shown.last)
    model.selectItem(selected)
    // The new photos of Trip are read at once, those of Late only later.
    browser.addLateFolder()
    browser.fileSystem.setListing(
        [ShuffledBrowser.folder("Day"), ShuffledBrowser.folder("Late")] + ShuffledBrowser.photos("t", 14),
        at: "\(ShuffledBrowser.library)/Trip")
    let job = Task { await model.indexFolders([browser.trip.id], again: true) }
    await waitUntil { browser.shown.count == 19 }
    #expect(model.isIndexing)
    #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, .filename)))
    if isPaused { model.cancelIndexing() }
    browser.lateGate.open()
    await job.value
    await model.orderRefreshTask?.value
    #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, .filename)))
    #expect(isPaused || browser.shown.count == 23)
    #expect(model.selectedItemID == selected)
}

@MainActor
@Test func aRescanPutsPhotosOfSubfoldersInTheirPlaces() async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    try #require(browser.shown.count == 17)
    let gone = try #require(browser.ids(in: browser.day).first)
    try browser.move(gone, to: browser.other)
    browser.fileSystem.setListing(
        Array(ShuffledBrowser.photos("d", 5).dropFirst()) + [FileEntry(
            name: "t05 b.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)],
        at: "\(ShuffledBrowser.library)/Trip/Day")
    await browser.model.rescanIndexedFolders()
    let new = try #require(browser.ids(in: browser.day).max())
    #expect(!browser.shown.contains(gone))
    #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, .filename)))
    #expect(try browser.shown.firstIndex(of: new).map { try browser.item(browser.shown[$0 - 1]).displayName } == "t04.jpg")
}

/// The refresh of the view with subfolders still reads when they are hidden.
@MainActor
@Test func aLateRefreshDoesNotBringPhotosOfSubfoldersBack() async throws {
    let browser = try await ShuffledBrowser(settings: .uniform, showsSubfolders: true)
    defer { browser.remove() }
    try #require(browser.shown.count == 17)
    browser.catalog.hold(refreshes: true)
    let refresh = Task { await browser.model.refreshLibrary() }
    await waitUntil { browser.catalog.isHolding }
    let sorting = Task {
        await browser.model.setFolderSortOrder(.filename)
        await browser.model.setShowsSubfolders(false)
    }
    await sorting.value
    browser.catalog.release()
    await refresh.value
    await browser.model.orderRefreshTask?.value
    #expect(try browser.shown == browser.ids(in: browser.trip))
    #expect(browser.model.folderSortOrder == .filename)
}

@MainActor
@Test func labelsSetWhileSubfoldersAreAddedStay() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    for (isOn, label) in [(true, Label.red), (false, .green)] {
        model.loadItemsIfNeeded(ids: browser.shown)
        await waitUntil { model.folderContents?.items.count == browser.shown.count }
        let gate = ReadGate()
        defer { gate.release() }
        browser.pages.afterNextItemsRead { gate.pass() }
        var hasEnded = false
        let running = Task {
            await model.setShowsSubfolders(isOn)
            hasEnded = true
        }
        await waitUntil { gate.didEnter || hasEnded }
        try #require(gate.didEnter)
        for id in try browser.ids(in: browser.trip) {
            model.selectItem(id)
            await model.setSelectedItemLabel(label)
        }
        // A refresh starts and ends in between.
        await model.loadLibrary(using: browser.environment)
        gate.release()
        await running.value
        #expect(model.showsSubfolders == isOn)
        #expect(try model.folderContents?.items.filter { $0.folderID == browser.trip.id }
            .allSatisfy { $0.colorLabel == label } == true)
    }
}

/// Undo knows the photos by their IDs, so it works whatever is shown by then.
@MainActor
@Test func aLabelInASubfolderCanBeUndoneAfterTheSwitchIsOff() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    try await turn(true, browser)
    let model = browser.model
    let photo = try #require(browser.ids(in: browser.day).first)
    model.selectItem(photo)
    await model.setSelectedItemLabel(.red)
    try #require(try browser.item(photo).colorLabel == .red)
    try await turn(false, browser)
    await model.takeBack(.undo).value
    #expect(try browser.item(photo).colorLabel == nil)
    #expect(try browser.shown == browser.ids(in: browser.trip))
}

// MARK: - I don't have to wait for a large folder

@MainActor
@Test func aSlowSortingSaysSoAndCanBeCanceled() async throws {
    let browser = try await ShuffledBrowser(order: .filename, progressDelay: .milliseconds(1))
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    let turning = try await browser.startHeld { await $0.setShowsSubfolders(true) }
    await waitUntil { model.orderProgress != nil }
    #expect(model.orderProgress == .sorting)
    #expect(browser.shown == before)
    #expect(!model.showsSubfolders)

    await model.cancelOrder()
    await turning.value
    browser.catalog.release()
    #expect(model.orderProgress == nil)
    #expect(browser.shown == before)
    #expect(!model.showsSubfolders)
    #expect(model.folderSortOrder == .filename)
    #expect(model.sortError == nil)
    try await browser.relaunch()
    #expect(browser.shown == before)
    #expect(!browser.model.showsSubfolders)
}

@MainActor
@Test func theFirstFolderAfterLaunchIsShownAloneIfItsSortingIsCanceled() async throws {
    let browser = try await ShuffledBrowser(order: .captureDate, showsSubfolders: true)
    defer { browser.remove() }
    try #require(browser.shown.count == 17)
    try browser.quit(progressDelay: .milliseconds(1))
    let launch = try await browser.startHeld { await $0.start() }
    await waitUntil { browser.model.orderProgress == .sorting }
    await browser.model.cancelOrder()
    await launch.value
    browser.catalog.release()
    #expect(browser.model.folderSortOrder == .captureDate)
    #expect(!browser.model.showsSubfolders)
    #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, .captureDate, includesSubfolders: false)))
    try await browser.relaunch()
    #expect(browser.model.showsSubfolders)
    #expect(browser.shown.count == 17)
}

@MainActor
@Test func onlyMyLastChoiceIsShownWhilePhotosAreSorted() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let own = browser.shown

    // Off again, which is what is still shown.
    var turning = try await browser.startHeld { await $0.setShowsSubfolders(true) }
    await model.setShowsSubfolders(false)
    await turning.value
    #expect(browser.shown == own)
    #expect(model.pendingOrder == nil)

    // Another sort order, which keeps the switch that I turned on.
    turning = try await browser.startHeld { await $0.setShowsSubfolders(true) }
    let sorting = Task { await model.setFolderSortOrder(.captureDate) }
    await turning.value
    browser.catalog.release()
    await sorting.value
    #expect(model.folderSortOrder == .captureDate)
    #expect(model.showsSubfolders)
    #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, .captureDate)))

    // Another folder, which opens in the new order.
    turning = try await browser.startHeld { await $0.setFolderSortOrder(.dateAdded) }
    let opening = Task { await model.selectFolder(browser.other.id) }
    await turning.value
    browser.catalog.release()
    await opening.value
    #expect(model.folderContents?.folder?.id == browser.other.id)
    #expect(model.folderSortOrder == .dateAdded)

    // The folder on its own, before it is open.
    browser.fileSystem.setListing(
        [ShuffledBrowser.folder("Day")] + ShuffledBrowser.photos("t", 13), at: "\(ShuffledBrowser.library)/Trip")
    let slowOpening = try await browser.startHeld { await $0.selectFolder(browser.trip.id) }
    await model.setShowsSubfolders(false)
    await slowOpening.value
    browser.catalog.release()
    #expect(model.folderContents?.folder?.id == browser.trip.id)
    #expect(!model.showsSubfolders)
    #expect(Set(browser.shown).isSuperset(of: own))
    #expect(browser.shown.count == 13, "opening it also looked for new photos")
}

/// The shuffle turned the switch on, so it goes with the shuffle.
@MainActor
@Test func aShuffleThatIsGivenUpDoesNotLeaveTheSwitchOn() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shuffle = try await browser.startHeld { await apply(balanced, $0) }
    try #require(model.pendingOrder?.population.includesSubfolders == true)
    await model.setFolderSortOrder(.captureDate)
    await shuffle.value
    browser.catalog.release()
    #expect(model.folderSortOrder == .captureDate)
    #expect(!model.showsSubfolders)
    #expect(model.shuffleSettings == .uniform)
    #expect(browser.shown.count == 12)
}

/// A capture date order is complete, but its first page isn't read yet, when I choose
/// another order and then cancel that.
@MainActor
@Test func cancelingShowsTheLastOrderThatWasCompleteUnderItsOwnName() async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    try browser.mixPhotosOfDay()
    await model.refreshLibrary()
    try #require(browser.shown.count == 19)
    let gate = ReadGate()
    defer { gate.release() }
    browser.pages.afterNextItemsRead { gate.pass() }
    let complete = Task { await model.setFolderSortOrder(.captureDate) }
    await waitUntil { gate.didEnter }
    let next = try await browser.startHeld { await $0.setFolderSortOrder(.dateAdded) }
    gate.release()
    await complete.value
    await model.cancelOrder()
    await next.value
    browser.catalog.release()
    let order = try #require(model.folderSortOrder.stored)
    #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, order)))
    // It is still kept up to date.
    try browser.save(300, as: "t01 b.jpg", in: browser.day)
    await model.refreshLibrary()
    #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, order)))
    #expect(browser.shown.count == 20)
}

@MainActor
@Test func aSortingThatFailsSaysSoAndChangesNothing() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    browser.catalog.setOrderFailure(CatalogError.storageFailure)
    await model.setShowsSubfolders(true)
    let message = try #require(model.sortError?.userMessage)
    #expect(!message.lowercased().contains("shuffl"))
    #expect(!model.showsSubfolders)
    #expect(browser.shown == before)

    browser.catalog.setOrderFailure(nil)
    try await turn(true, browser)
    #expect(model.sortError == nil)
    let sorted = browser.shown
    // The folder alone can't be read either.
    browser.pages.setItemReadsFail(true)
    await model.setShowsSubfolders(false)
    #expect(model.sortError != nil)
    #expect(model.showsSubfolders)
    #expect(browser.shown == sorted)
}

/// The switch is off, so nothing here is about subfolders.
@MainActor
@Test func aFolderAloneThatCannotBeSortedSaysNothingAboutSubfolders() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let before = browser.shown
    let opening = try await browser.startHeld { await $0.selectFolder(browser.other.id) }
    browser.pages.setItemReadsFail(true)
    await browser.model.setFolderSortOrder(.captureDate)
    browser.catalog.release()
    await opening.value
    let message = try #require(browser.model.sortError?.userMessage)
    #expect(message.contains("wasn't opened"))
    #expect(!message.lowercased().contains("subfolder"))
    #expect(browser.model.selectedFolderID == browser.trip.id)
    #expect(browser.shown == before)
}

/// The catalog can't be read once, and then it can again.
@MainActor
@Test(arguments: [FolderSortOrder.captureDate, .filename])
func theFirstFolderAloneThatCannotBeSortedSaysNothingAboutSubfolders(order: FolderSortOrder) async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let (model, pages) = (browser.model, browser.pages)
    // As during a launch: the folder is chosen, but nothing is shown yet.
    model.setFolderContents(nil)
    let first = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    pages.setItemReadsFail(true)
    pages.afterNextItemIDsRead {
        pages.afterNextItemIDsRead { pages.setItemReadsFail(false) }
    }
    await model.setFolderSortOrder(order)
    browser.catalog.release()
    await first.value
    #expect(try browser.shown == browser.ids(in: browser.trip), "by filename")
    #expect(model.folderSortOrder == .filename)
    if order == .filename {
        #expect(model.sortError == nil, "that is what I chose")
        #expect(browser.sortStore.load() == .filename)
    } else {
        let message = try #require(model.sortError?.userMessage)
        #expect(!message.lowercased().contains("subfolder"))
        #expect(!message.contains("its own"))
        #expect(browser.sortStore.load() == .random)
    }
}

// MARK: - A shuffle that balances folders

@MainActor
@Test(arguments: [
    (ShuffleStrategy.stratified, ShuffleGrouping.folder, true), (.weighted, .topLevelFolder, true),
    (.hierarchical, .captureYear, true), (.distributed, .captureYear, false), (.uniform, .folder, false),
])
func onlyAShuffleThatBalancesFoldersTurnsTheSwitchOn(
    strategy: ShuffleStrategy, grouping: ShuffleGrouping, isOn: Bool
) async throws {
    let browser = try await ShuffledBrowser(
        order: .filename, settings: ShuffleSettings(configuration: .stratified(by: grouping)))
    defer { browser.remove() }
    let model = browser.model
    #expect(model.balancingFoldersTurnsOnSubfolders)
    await model.chooseShuffleStrategy(strategy)
    #expect(model.showsSubfolders == isOn)
    #expect(browser.shown.count == (isOn ? 17 : 12))
    #expect(model.balancingFoldersTurnsOnSubfolders == !isOn, "the menu says it before")
    #expect(model.shuffleStrategyInUse == strategy)
    #expect(browser.sortStore.showsSubfolders { !isOn } == isOn, "it is remembered")

    // Uniform leaves it alone, and so do the other sort orders.
    try await turn(true, browser)
    await apply(.uniform, model)
    #expect(model.showsSubfolders)
    await model.setFolderSortOrder(.filename)
    #expect(model.showsSubfolders)
    #expect(browser.shown.count == 17)
}

@MainActor
@Test func theSwitchCanBeOffWhileFoldersAreBalanced() async throws {
    let browser = try await ShuffledBrowser(settings: balanced)
    defer { browser.remove() }
    let model = browser.model
    await model.chooseShuffleStrategy(.stratified)
    #expect(model.showsSubfolders, "choosing the strategy again turns it on")
    try await turn(false, browser)
    #expect(browser.shown.count == 12)
    #expect(model.shuffleStrategyInUse == .stratified)
    // Random order alone doesn't choose the strategy again.
    await model.setFolderSortOrder(.filename)
    await model.setFolderSortOrder(.random)
    #expect(!model.showsSubfolders)
    #expect(model.shuffleSettings == balanced)
}

/// A shuffle that isn't there yet is given up for the next choice, and what it turned on too.
@MainActor
@Test func theMenuSaysThatTheSwitchTurnsOnUntilItIsOn() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let stratifying = try await browser.startHeld { await apply(balanced, $0) }
    #expect(model.balancingFoldersTurnsOnSubfolders)
    #expect(await model.makeShuffleSettingsDraft()?.turnsOnSubfolders == true)
    let balancing = Task { await model.balanceShuffle(by: .topLevelFolder) }
    await stratifying.value
    browser.catalog.release()
    await balancing.value
    #expect(model.showsSubfolders)
    #expect(!model.balancingFoldersTurnsOnSubfolders)

    // If I turn it on myself, no later choice gives that up.
    try await turn(false, browser)
    let turning = try await browser.startHeld { await $0.setShowsSubfolders(true) }
    #expect(!model.balancingFoldersTurnsOnSubfolders)
    browser.catalog.release()
    await turning.value
}

@Test func theNeedForSubfoldersFollowsFromTheConfiguration() throws {
    let half = try strength(0.5)
    func needsSubfolders(_ configuration: ShuffleConfiguration) -> Bool {
        ShuffleSettings(configuration: configuration).needsSubfolders
    }
    let needing: [ShuffleConfiguration] = [
        .stratified(by: .folder), .weighted(by: .topLevelFolder, strength: half),
        .distributed(by: .folder), .hierarchical(),
    ]
    let others: [ShuffleConfiguration] = [
        .uniform, .stratified(by: .captureYear), .weighted(by: .kind, strength: half),
        .distributed(by: .colorLabel), .stratified(by: .captureDay),
    ]
    #expect(needing.allSatisfy(needsSubfolders))
    #expect(!others.contains(where: needsSubfolders))
}
