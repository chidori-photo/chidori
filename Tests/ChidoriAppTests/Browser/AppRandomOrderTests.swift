import Foundation
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// Steps for features/browsing/random-order.feature.

private let balanced = ShuffledBrowser.balanced

/// More new photos than Trip and its subfolders had before.
private let most = 28

/// Trip, with more photos and a new subfolder whose photos can't be read yet.
@MainActor
private func addPhotosToTrip(_ browser: ShuffledBrowser, _ count: Int = 2) {
    browser.fileSystem.setListing(
        [ShuffledBrowser.folder("Day"), ShuffledBrowser.folder("Late")]
            + ShuffledBrowser.photos("t", 12 + count),
        at: "\(ShuffledBrowser.library)/Trip")
    browser.fileSystem.setListing(
        ShuffledBrowser.photos("l", 4), at: "\(ShuffledBrowser.library)/Trip/Late")
}

// MARK: - Random order uses my shuffle settings

@MainActor
@Test func randomOrderWithoutSettingsIsAUniformShuffleOfTheFolder() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let own = try browser.ids(in: browser.trip)

    #expect(browser.model.folderSortOrder == .random)
    #expect(browser.model.shuffleSettings == .uniform)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, .uniform))
    #expect(Set(browser.shown) == Set(own))
    #expect(browser.shown != own)
}

@MainActor
@Test func theSettingsAndTheSeedCountForEveryFolder() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    await model.applyShuffleSettings(ShuffleSettingsChange(settings: balanced, seed: .kept))
    let trip = browser.shown
    #expect(try await trip == browser.freshOrder(of: browser.trip, balanced))

    await model.selectFolder(browser.other.id)
    #expect(model.folderContents?.snapshot.population.includesSubfolders == true)
    let other = browser.shown
    #expect(try await other == browser.freshOrder(of: browser.other, balanced))
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 500))

    // One reshuffle changes the open folder at once, and the others when they open.
    await model.reshuffleCurrentFolder()
    let reshuffled = browser.shown
    #expect(reshuffled != other)
    #expect(Set(reshuffled) == Set(other))
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 1_000))
    await model.selectFolder(browser.trip.id)
    let reopened = browser.shown
    #expect(reopened != trip)
    #expect(Set(reopened) == Set(trip))
    #expect(try await reopened == browser.freshOrder(of: browser.trip, balanced))

    try await browser.relaunch()
    #expect(browser.shown == reopened)
    await browser.model.selectFolder(browser.other.id)
    #expect(browser.shown == reshuffled)

    // The seed from before brings back both orders.
    await browser.model.applyShuffleSettings(
        ShuffleSettingsChange(settings: balanced, seed: .given(ShuffleSeed(rawValue: 500))))
    #expect(browser.shown == other)
    await browser.model.selectFolder(browser.trip.id)
    #expect(browser.shown == trip)
}

/// As at the first launch with a version that has one seed.
@Test func theFirstLaunchMakesASeedThatStays() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ShuffleSettingsStore.ephemeral()
    func launch() throws -> AppEnvironment {
        try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            shuffleSettingsStore: store)
    }
    let seed = try await launch().shuffle.sessions.seed
    #expect(try await launch().shuffle.sessions.seed == seed)
}

@MainActor
@Test func aSeedAppliedWithoutAnOpenFolderCountsForTheNextOne() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let seed = ShuffleSeed(rawValue: 7)
    // The folder can leave the library while the settings are open.
    browser.model.selectedSource = nil
    browser.model.setFolderContents(nil)

    await browser.model.applyShuffleSettings(
        ShuffleSettingsChange(settings: balanced, seed: .given(seed)))
    #expect(browser.savedSeed == seed)
    await browser.model.selectFolder(browser.other.id)
    #expect(try await browser.shown == browser.freshOrder(of: browser.other, balanced))
}

@MainActor
@Test func applyingSettingsSwitchesToRandomOrder() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    #expect(try browser.shown == browser.ids(in: browser.trip))

    let seed = ShuffleSeed(rawValue: 5)
    await browser.model.applyShuffleSettings(
        ShuffleSettingsChange(settings: balanced, seed: .given(seed)))

    #expect(browser.model.folderSortOrder == .random)
    #expect(browser.sortStore.load() == .random)
    #expect(browser.model.shuffleSettings == balanced)
    #expect(browser.settingsStore.loadSettings() == balanced)
    #expect(browser.savedSeed == seed)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, balanced))
}

@MainActor
@Test func applyingUnchangedSettingsSwitchesToRandomOrder() async throws {
    let browser = try await ShuffledBrowser(order: .filename, settings: balanced)
    defer { browser.remove() }
    let model = browser.model

    // Presses Return in the form, as the user sees it when it opens.
    func applyUnchanged() async throws -> Bool {
        let draft = try #require(await model.makeShuffleSettingsDraft())
        var applied: ShuffleSettingsChange?
        let form = OffscreenWindow(ShuffleSettingsView(
            draft: draft, makeSeed: { ShuffleSeed(rawValue: 1) }, onApply: { applied = $0 }, onCancel: {}))
        defer { form.close() }
        #expect(form.press(.returnKey))
        guard let applied else { return false }
        await model.applyShuffleSettings(applied)
        return true
    }
    #expect(try await applyUnchanged())
    #expect(model.folderSortOrder == .random)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, balanced))

    // In random order, photos that arrived since then stay at the end.
    addPhotosToTrip(browser)
    _ = try await browser.environment.indexer.rescanFolder(browser.trip.id, policy: .folderOpen)
    await model.refreshLibrary()
    let (shown, reads) = (browser.shown, browser.catalog.orderReads)
    #expect(try await applyUnchanged())
    #expect(browser.shown == shown)
    #expect(browser.catalog.orderReads == reads)
}

@MainActor
@Test func theSettingsFormStartsWithTheSameSeedInEveryFolder() async throws {
    let browser = try await ShuffledBrowser(order: .filename, settings: balanced)
    defer { browser.remove() }
    let first = try #require(await browser.model.makeShuffleSettingsDraft())
    #expect(first.settings == balanced)
    #expect(first.seed == ShuffleSeed(rawValue: 500))

    await browser.model.reshuffleCurrentFolder()
    let shown = try #require(await browser.model.makeShuffleSettingsDraft())
    #expect(shown.seed == ShuffleSeed(rawValue: 1_000))
    #expect(!shown.hasChanges)

    await browser.model.selectFolder(browser.other.id)
    #expect(await browser.model.makeShuffleSettingsDraft()?.seed == ShuffleSeed(rawValue: 1_000))
    await browser.model.setFolderSortOrder(.filename)
    #expect(await browser.model.makeShuffleSettingsDraft()?.seed == ShuffleSeed(rawValue: 1_000))
}

/// Applying the settings as they are goes on with the reshuffle, so they show its seed.
@MainActor
@Test func theSettingsFormShowsTheSeedOfAReshuffleThatIsNotCompleteYet() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let canceled = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    #expect(await model.makeShuffleSettingsDraft()?.seed == ShuffleSeed(rawValue: 1_000))
    await model.cancelOrder()
    await canceled.value
    #expect(await model.makeShuffleSettingsDraft()?.seed == ShuffleSeed(rawValue: 500))

    let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    let draft = try #require(await model.makeShuffleSettingsDraft())
    #expect(draft.seed == ShuffleSeed(rawValue: 1_001))
    #expect(!draft.hasChanges)
    let reads = browser.catalog.orderReads
    let applying = Task { await model.applyShuffleSettings(draft.change) }
    browser.catalog.release()
    await applying.value
    await reshuffle.value
    // The reshuffle went on, and nothing else began.
    #expect(browser.catalog.orderReads == reads)
    #expect(browser.savedSeed == draft.seed)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, .uniform))
}

/// The menu bar still works while the settings are open.
@MainActor
@Test func theSettingsFormAppliesTheSeedItShowsDuringALaterReshuffle() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    var draft = try #require(await model.makeShuffleSettingsDraft())
    let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    draft.strategy = .stratified
    let change = draft.change
    let applying = Task { await model.applyShuffleSettings(change) }
    // The settings replace the reshuffle, so it ends before the catalog is released.
    await reshuffle.value
    browser.catalog.release()
    await applying.value
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 500))
    #expect(model.shuffleSettings == change.settings)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, change.settings))
}

@MainActor
@Test func anotherSeedReplacesAReshuffleAlsoWithTheSameSettings() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    let seed = ShuffleSeed(rawValue: 7)
    let applying = Task {
        await model.applyShuffleSettings(ShuffleSettingsChange(settings: .uniform, seed: .given(seed)))
    }
    await reshuffle.value
    browser.catalog.release()
    await applying.value
    #expect(browser.savedSeed == seed)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, .uniform))
}

/// The settings say what is shown, so there is nothing to work out.
@MainActor
@Test func applyingUnchangedSettingsGivesUpALaterReshuffle() async throws {
    let browser = try await ShuffledBrowser(progressDelay: .milliseconds(1))
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    let draft = try #require(await model.makeShuffleSettingsDraft())
    try #require(!draft.hasChanges)
    let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    await waitUntil { model.orderProgress == .shuffling }
    let (reads, changes) = (browser.catalog.orderReads, model.placeChanges.count)
    let applying = Task { await model.applyShuffleSettings(draft.change) }
    await reshuffle.value
    browser.catalog.release()
    await applying.value
    #expect(browser.shown == before)
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 500))
    #expect(browser.catalog.orderReads == reads, "nothing was shuffled")
    #expect(model.placeChanges.photosCause(since: changes) == .refresh, "the photos keep their place")
    #expect(model.spokenText?.text == "Shuffling has ended.")
    #expect(model.pendingOrder == nil && model.orderProgress == nil)

    // A reshuffle that is complete has replaced the seed already.
    let gate = ReadGate()
    defer { gate.release() }
    browser.pages.afterNextItemsRead { gate.pass() }
    let complete = Task { await model.reshuffleCurrentFolder() }
    await waitUntil { gate.didEnter }
    try #require(browser.savedSeed == ShuffleSeed(rawValue: 1_001))
    await model.applyShuffleSettings(draft.change)
    gate.release()
    await complete.value
    #expect(browser.shown == before)
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 500))
}

@MainActor
@Test(arguments: [ShuffleStrategy.uniform, .stratified])
func theSettingsFormAppliesTheSeedOfAReshuffleThatFailedMeanwhile(strategy: ShuffleStrategy) async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    var draft = try #require(await model.makeShuffleSettingsDraft())
    browser.catalog.setOrderFailure(CatalogError.storageFailure)
    browser.catalog.release()
    await reshuffle.value
    #expect(model.sortError == .notChanged(.shuffling))
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 500))
    browser.catalog.setOrderFailure(nil)

    // Uniform is what the settings showed already.
    draft.strategy = strategy
    await model.applyShuffleSettings(draft.change)
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 1_000))
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, draft.settings))
}

/// Weighted, then Uniform, then chidori is opened again, and Weighted once more.
@MainActor
@Test(arguments: [ShuffleStrategy.uniform, .hierarchical])
func aStrategyHasTheOptionsChosenLastAlsoAfterARelaunch(other: ShuffleStrategy) async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let weighted = try weightedSettings()
    await browser.model.applyShuffleSettings(ShuffleSettingsChange(settings: weighted, seed: .kept))
    let before = browser.shown
    await browser.model.chooseShuffleStrategy(other)
    #expect(browser.model.shuffleStrategyInUse == other)
    try await browser.relaunch()
    #expect(browser.model.shuffleStrategyInUse == other)
    // The settings know the same.
    var draft = try #require(await browser.model.makeShuffleSettingsDraft())
    draft.strategy = .weighted
    #expect(draft.settings == weighted)

    try await turnSubfolders(off: browser)
    await browser.model.chooseShuffleStrategy(.weighted)
    #expect(browser.model.shuffleSettings == weighted)
    #expect(browser.shown == before, "one seed for the whole app, and it stays")
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 500))
}

/// Hierarchical turned them on.
@MainActor
private func turnSubfolders(off browser: ShuffledBrowser) async throws {
    await browser.model.setShowsSubfolders(false)
    try #require(!browser.model.showsSubfolders)
}

/// From the menu bar. It shuffles at once, as a strategy does, and so it also turns the switch on.
@MainActor
@Test func whatIsBalancedCanBeChosenWhileThePhotosAreSorted() async throws {
    let browser = try await ShuffledBrowser(
        order: .filename, settings: ShuffleSettings(configuration: .stratified(by: .captureYear)))
    defer { browser.remove() }
    let model = browser.model
    let requests = model.lastOrderRequest
    #expect(model.balancingFoldersTurnsOnSubfolders, "the menu says it before")
    await model.balanceShuffle(by: .folder)
    #expect(model.lastOrderRequest == requests + 1, "one choice makes one new order")
    #expect(model.shuffleStrategyInUse == .stratified)
    #expect(model.showsSubfolders)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, balanced))
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 500), "the seed stays")

    await model.setFolderSortOrder(.filename)
    try await browser.relaunch()
    await browser.model.setFolderSortOrder(.random)
    #expect(browser.model.shuffleSettings == balanced)
    #expect(browser.model.showsSubfolders)
}

/// The strategy isn't shown yet, but it is what the user chose last.
@MainActor
@Test(arguments: [(FolderSortOrder.filename, ShuffleGrouping.captureYear), (.random, .folder)])
func whatIsBalancedKeepsAStrategyThatIsNotShownYet(order: FolderSortOrder, before: ShuffleGrouping) async throws {
    let browser = try await ShuffledBrowser(
        order: order, settings: ShuffleSettings(configuration: .stratified(by: before)))
    defer { browser.remove() }
    let model = browser.model
    let half = try strength(0.5)
    let weighting = try await browser.startHeld { await $0.chooseShuffleStrategy(.weighted) }
    #expect(await model.makeShuffleSettingsDraft()?.settings.configuration == .weighted(by: before, strength: half))
    let balancing = Task { await model.balanceShuffle(by: .kind) }
    await weighting.value
    browser.catalog.release()
    await balancing.value
    #expect(model.folderSortOrder == .random)
    #expect(model.shuffleSettings.configuration == .weighted(by: .kind, strength: half))
    #expect(browser.settingsStore.loadSettings() == model.shuffleSettings)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, model.shuffleSettings))
}

@MainActor
@Test func aStrategyKeepsWhatIsBalancedBeforeThatIsShown() async throws {
    let browser = try await ShuffledBrowser(settings: ShuffleSettings(configuration: .stratified(by: .colorLabel)))
    defer { browser.remove() }
    let model = browser.model
    let balancing = try await browser.startHeld { await $0.balanceShuffle(by: .kind) }
    var draft = try #require(await model.makeShuffleSettingsDraft())
    draft.strategy = .distributed
    #expect(draft.settings.configuration == .distributed(by: .kind), "the settings start from the same")
    let choosing = Task { await model.chooseShuffleStrategy(.distributed) }
    await balancing.value
    browser.catalog.release()
    await choosing.value
    #expect(model.shuffleSettings.configuration == .distributed(by: .kind))
}

/// Then the next choice starts again from what is shown.
@MainActor
@Test func aStrategyThatWasCanceledIsForgotten() async throws {
    let settings = ShuffleSettings(configuration: .stratified(by: .colorLabel))
    let browser = try await ShuffledBrowser(settings: settings)
    defer { browser.remove() }
    let model = browser.model
    let weighting = try await browser.startHeld { await $0.chooseShuffleStrategy(.weighted) }
    await model.cancelOrder()
    await weighting.value
    browser.catalog.release()
    #expect(model.shuffleSettings == settings)
    await model.balanceShuffle(by: .kind)
    #expect(model.shuffleSettings.configuration == .stratified(by: .kind))
}

@MainActor
@Test func theOrderIsTheSameAfterARelaunch() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    await browser.model.applyShuffleSettings(ShuffleSettingsChange(settings: balanced, seed: .kept))
    let before = browser.shown
    await browser.model.reshuffleCurrentFolder()
    let reshuffled = browser.shown
    #expect(reshuffled != before)

    try await browser.relaunch()

    #expect(browser.model.selectedFolderID == browser.trip.id)
    #expect(browser.shown == reshuffled)
}

@MainActor
@Test func anotherSortOrderStaysWhenPhotosChange() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    await browser.model.setFolderSortOrder(.filename)
    addPhotosToTrip(browser)
    _ = try await browser.environment.indexer.rescanFolder(browser.trip.id, policy: .folderOpen)
    await browser.model.refreshLibrary()
    await browser.model.orderRefreshTask?.value
    #expect(browser.shown.count == 14)
    #expect(try browser.shown == browser.ids(in: browser.trip))
}

// MARK: - Photos of subfolders

@MainActor
@Test func photosOfSubfoldersCanBeLoadedSelectedAndLabeled() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    await browser.model.setShowsSubfolders(true)
    let model = browser.model
    let own = try browser.ids(in: browser.trip)
    let below = try browser.ids(in: browser.day)
    #expect(browser.shown.sorted() == (own + below).sorted())

    let foreign = try browser.ids(in: browser.other)
    model.loadItemsIfNeeded(ids: browser.shown + foreign)
    await waitUntil { model.folderContents?.items.count == browser.shown.count }
    #expect(model.folderContents?.items.map(\.id) == browser.shown)
    #expect(foreign.allSatisfy { model.folderContents?.loadedItems[$0] == nil })

    let photo = try #require(below.first)
    model.selectItem(photo)
    await model.setSelectedItemLabel(.green)
    #expect(model.folderContents?.loadedItems[photo]?.colorLabel == .green)
    model.requestThumbnail(forItemID: photo, priority: .visible, owner: UUID())
    await waitUntil { model.thumbnails[photo] != nil && model.thumbnails[photo] != .loading }
    guard case .loaded = model.thumbnails[photo] else {
        Issue.record("no thumbnail for a photo of a subfolder")
        return
    }
    #expect(model.canPerformMediaItemAction(.revealInFinder))
    await model.performMediaItemAction(.revealInFinder)
    #expect(model.mediaActionError == nil)
}

@Test func aPhotoInASubfolderSaysWhereItIs() throws {
    func item(_ path: String) throws -> MediaItem {
        try MediaItem(
            id: 1, volumeID: 1, folderID: 2, kind: .photo, path: try RelativePath(path),
            metadata: .photo(try PhotoMetadata()),
            fileSize: 1, modifiedAt: 1, dateAdded: 1, contentFingerprint: nil)
    }
    let trip = try Folder(
        id: 1, volumeID: 1, parentID: nil, path: try RelativePath("Library/Trip"),
        indexState: .indexed, lastCheckedAt: 5)
    #expect(try FolderSortText.subfolder(of: item("Library/Trip/a.jpg"), in: trip) == nil)
    #expect(try FolderSortText.subfolder(of: item("Library/Trip/Day/a.jpg"), in: trip) == "Day")
    #expect(try FolderSortText.subfolder(of: item("Library/Trip/Day/Late/a.jpg"), in: trip) == "Day/Late")
    // An accent at the start of a name looks as if it belonged to the "/".
    #expect(try FolderSortText.subfolder(of: item("Library/Trip/\u{301}Day/a.jpg"), in: trip) == "\u{301}Day")
}

@MainActor
@Test func aFolderThatIsNotIndexedShowsItsIndexedSubfolders() throws {
    let folder = try Folder(
        id: 1, volumeID: 1, parentID: nil, path: try RelativePath("Library"), indexState: .notIndexed)
    func contents(_ itemIDs: [Int64], includesSubfolders: Bool) throws -> OpenFolderContents {
        OpenFolderContents(
            folder: folder,
            snapshot: try MediaIDSnapshot(
                population: Population(folderID: 1, includesSubfolders: includesSubfolders),
                itemIDs: itemIDs),
            loadedItems: LoadedMediaItems())
    }
    #expect(try FolderContentsView.showsItems(of: contents([5], includesSubfolders: true)))
    // Never an empty grid that looks as if there were no photos.
    #expect(try !FolderContentsView.showsItems(of: contents([], includesSubfolders: true)))
    #expect(try !FolderContentsView.showsItems(of: contents([], includesSubfolders: false)))
    #expect(LibrarySummaryText.notIndexedText(isRoot: true, showsSubfolders: true)
        != LibrarySummaryText.notIndexedText(isRoot: true))
}

@MainActor
@Test func aPhotoInASubfolderIsSelectedAndScrolledToAfterARelaunch() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let photo = try #require(browser.ids(in: browser.day).last)
    browser.model.selectItem(photo)
    browser.model.recordScrollAnchor(
        BrowserScrollAnchor(
            itemID: photo, itemCanonicalKey: try browser.item(photo).path.canonicalKey,
            offsetX: 0, offsetY: 3),
        for: .grid)

    try await browser.relaunch()

    #expect(browser.model.selectedItemID == photo)
    #expect(browser.model.gridScrollRestore?.anchor.itemID == photo)
    #expect(browser.model.folderContents?.loadedItems[photo] != nil)
}

// MARK: - The order only changes when I ask for it

@MainActor
@Test func lookingAroundNeverChangesTheOrder() async throws {
    let browser = try await ShuffledBrowser(settings: balanced, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let order = browser.shown
    let reads = browser.catalog.orderReads
    let selected = try #require(order.last)
    let grid = SmallGrid(model: model)
    defer { grid.coordinator.tearDown() }
    grid.update()
    grid.scrollToEnd()
    model.loadItemsIfNeeded(ids: order)
    await waitUntil { model.folderContents?.items.count == order.count }
    for item in model.folderContents?.items ?? [] { model.requestThumbnail(for: item) }
    await waitUntil { model.thumbnails.states.count == order.count }
    model.selectItem(selected)
    await model.setSelectedItemLabel(.red)
    await model.setFolderLabel(.blue, for: [browser.trip.id])
    #expect(browser.shown == order)

    // Balancing by label would give another order now, but nobody asked for one.
    await model.refreshLibrary()
    grid.update()
    #expect(browser.shown == order)
    #expect(model.selectedItemID == selected)
    #expect(browser.catalog.orderReads == reads)
}

@MainActor
@Test func onlyReshufflingAndOtherSettingsChangeTheOrder() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let selected = try #require(browser.ids(in: browser.trip).first)
    model.selectItem(selected)
    var orders = [browser.shown]

    await model.reshuffleCurrentFolder()
    orders.append(browser.shown)
    await model.applyShuffleSettings(ShuffleSettingsChange(settings: balanced, seed: .kept))
    orders.append(browser.shown)
    #expect(Set(orders).count == 3)
    #expect(model.selectedItemID == selected)

    // Going back to the settings from before also brings back their order.
    await model.applyShuffleSettings(ShuffleSettingsChange(settings: .uniform, seed: .kept))
    #expect(browser.shown == orders[1])

    // The same settings again aren't another order.
    let reads = browser.catalog.orderReads
    await model.applyShuffleSettings(ShuffleSettingsChange(settings: .uniform, seed: .kept))
    await model.setFolderSortOrder(.random)
    #expect(browser.catalog.orderReads == reads)
}

@MainActor
@Test(arguments: [true, false])
func photosFollowAtTheEndWhileIndexingAndAreBalancedAfterwardsIfMostAreNew(isPaused: Bool) async throws {
    let browser = try await ShuffledBrowser(settings: balanced, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    let selected = try #require(before.last)
    model.selectItem(selected)
    let reads = browser.catalog.orderReads
    addPhotosToTrip(browser, most)

    let job = Task { await model.indexFolders([browser.trip.id], again: true) }
    await waitUntil { browser.shown.count == before.count + most }
    #expect(browser.shown.count == before.count + most)
    #expect(Array(browser.shown.prefix(before.count)) == before)
    #expect(model.isIndexing)
    #expect(browser.catalog.orderReads == reads)
    // Polls that find nothing new leave the grid alone.
    let (revision, polls) = (model.folderSnapshotRevision, model.loadGeneration)
    await waitUntil { model.loadGeneration > polls + 5 }
    #expect(model.folderSnapshotRevision == revision)

    if isPaused { model.cancelIndexing() }
    browser.lateGate.open()
    await job.value
    let expected = try await browser.freshOrder(of: browser.trip, balanced)
    await waitUntil { browser.shown == expected }
    #expect(browser.shown == expected)
    #expect(expected.count >= before.count + most)
    #expect(model.selectedItemID == selected)
}

@MainActor
@Test(arguments: [true, false])
func aFewNewPhotosNeverMoveTheOthers(isPaused: Bool) async throws {
    let browser = try await ShuffledBrowser(settings: balanced, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    let reads = browser.catalog.orderReads
    addPhotosToTrip(browser)

    let job = Task { await model.indexFolders([browser.trip.id], again: true) }
    await waitUntil { browser.shown.count == before.count + 2 }
    if isPaused { model.cancelIndexing() }
    browser.lateGate.open()
    await job.value
    await model.orderRefreshTask?.value
    #expect(browser.shown.count >= before.count + (isPaused ? 2 : 6))
    #expect(browser.shown.starts(with: before))
    #expect(browser.catalog.orderReads == reads)

    // Only when I ask for it.
    await model.reshuffleCurrentFolder()
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, balanced))
    #expect(!browser.shown.starts(with: before))
}

/// chidori indexes a new folder by itself after a check has found it.
@MainActor
@Test func aNewFolderThatACheckFindsMovesNothing() async throws {
    let browser = try await ShuffledBrowser(settings: balanced, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    browser.addLateFolder(photos: 1)
    browser.lateGate.open()
    await model.rescanIndexedFolders()
    await model.indexNewChosenFolders(using: browser.environment)?.value
    await waitUntil { browser.shown.count == before.count + 1 && !model.isIndexing }
    await model.orderRefreshTask?.value
    #expect(browser.shown.count == before.count + 1)
    #expect(browser.shown.starts(with: before))
}

@MainActor
@Test func aSingleFolderIsBalancedOnceItIsDoneWhileOthersAreIndexed() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    addPhotosToTrip(browser, most)
    let job = Task { await browser.model.indexFolders([browser.trip.id], again: true) }
    let count = browser.shown.count
    await waitUntil { browser.shown.count == count + most }
    // All photos of Trip are in the catalog by now. The order follows a moment later.
    let balanced = try await browser.freshOrder(of: browser.trip, .uniform)
    await waitUntil { browser.shown == balanced }
    #expect(browser.model.isIndexing)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, .uniform))
    #expect(browser.shown.count == count + most)
    browser.lateGate.open()
    await job.value
}

@MainActor
@Test func theEndOfIndexingIsNoticedDuringASlowRefresh() async throws {
    let browser = try await ShuffledBrowser(settings: balanced, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    addPhotosToTrip(browser, most)
    let job = Task { await model.indexFolders([browser.trip.id], again: true) }
    await waitUntil { browser.shown.count == 17 + most }
    browser.catalog.hold(refreshes: true)
    // One refresh is reading and the next one waits.
    await waitUntil { browser.catalog.isHolding && !model.queuedOrderRefreshes.isEmpty }
    #expect(!model.queuedOrderRefreshes.isEmpty)
    browser.lateGate.open()
    await job.value
    browser.catalog.release()
    await model.orderRefreshTask?.value
    #expect(browser.shown.count == 21 + most)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, balanced))
}

@MainActor
@Test func photosThatARefreshFindsWhileIndexingAreBalancedToo() async throws {
    // Only the refresh finds them, because the first poll comes too late.
    let browser = try await ShuffledBrowser(pollInterval: .seconds(3_600))
    defer { browser.remove() }
    let before = browser.shown
    addPhotosToTrip(browser, most)
    let job = Task { await browser.model.indexFolders([browser.trip.id], again: true) }
    await waitUntil { (try? browser.ids(in: browser.trip).count) == 12 + most }
    await browser.model.refreshLibrary()
    #expect(Array(browser.shown.prefix(before.count)) == before)
    #expect(browser.shown.count == before.count + most)
    browser.lateGate.open()
    await job.value
    await browser.model.orderRefreshTask?.value
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, .uniform))
}

@MainActor
@Test func balancingThatFailedAfterIndexingIsMadeUpFor() async throws {
    let browser = try await ShuffledBrowser(settings: balanced, showsSubfolders: true)
    defer { browser.remove() }
    let before = browser.shown
    addPhotosToTrip(browser, most)
    let job = Task { await browser.model.indexFolders([browser.trip.id], again: true) }
    await waitUntil { browser.shown.count == before.count + most }
    browser.catalog.setOrderFailure(CatalogError.storageFailure)
    browser.lateGate.open()
    await job.value
    await browser.model.orderRefreshTask?.value
    #expect(browser.model.browserError == .loadFailed)
    #expect(Array(browser.shown.prefix(before.count)) == before)

    browser.catalog.setOrderFailure(nil)
    await browser.model.refreshLibrary()
    #expect(browser.model.browserError == nil)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, balanced))
}

@MainActor
@Test func aRescanOfASubfolderThatWasOpenBeforeIsShown() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let before = browser.shown
    let gate = AppTestGate()
    let dayPath = "\(ShuffledBrowser.library)/Trip/Day"
    browser.fileSystem.resetCalls()
    browser.fileSystem.setListing(ShuffledBrowser.photos("d", 6), at: dayPath)
    browser.fileSystem.setBeforeListing { if $0 == dayPath { gate.blockUntilOpen() } }
    let day = Task { await browser.model.selectFolder(browser.day.id) }
    await waitUntil { browser.model.isRescanning }
    // Day is still being rescanned when Trip is open again.
    await browser.model.selectFolder(browser.trip.id)
    #expect(browser.shown == before)
    gate.open()
    await day.value
    let new = try #require(browser.ids(in: browser.day).max())
    #expect(browser.shown == before + [new])
}

@MainActor
@Test func aRescanAddsAtTheEndAndRemovesWhatIsGone() async throws {
    let browser = try await ShuffledBrowser(settings: balanced, showsSubfolders: true)
    defer { browser.remove() }
    let before = browser.shown
    // Not one of Day, whose new listing below would bring it back.
    let gone = try #require(browser.ids(in: browser.trip).first)
    let selected = try #require(before.first { $0 != gone })
    browser.model.selectItem(selected)
    try browser.move(gone, to: browser.other)
    // The new photo is in a subfolder.
    browser.fileSystem.setListing(
        ShuffledBrowser.photos("d", 6), at: "\(ShuffledBrowser.library)/Trip/Day")

    await browser.model.rescanIndexedFolders()

    let new = try #require(browser.ids(in: browser.day).max())
    #expect(browser.shown == before.filter { $0 != gone } + [new])
    #expect(browser.model.selectedItemID == selected)
}

@MainActor
@Test func anOrderStaysWhenTheVolumeIsDisconnected() async throws {
    let browser = try await ShuffledBrowser(settings: balanced, showsSubfolders: true)
    defer { browser.remove() }
    let before = browser.shown
    browser.mount.setPath(nil)
    await browser.model.refreshLibrary()
    await browser.model.rescanIndexedFolders()
    #expect(browser.shown == before)
    #expect(browser.model.currentSnapshot?.volumeStatus?.availability == .unavailable)
    await browser.model.reshuffleCurrentFolder()
    #expect(browser.shown != before)
    #expect(browser.shown.sorted() == before.sorted())
}

// MARK: - I don't have to wait for a large folder

@MainActor
@Test func progressAppearsOnlyAfterAMomentAndTheOldOrderStays() async throws {
    let browser = try await ShuffledBrowser(progressDelay: .milliseconds(1))
    defer { browser.remove() }
    let before = browser.shown
    let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    await waitUntil { browser.model.orderProgress == .shuffling }
    #expect(browser.model.orderProgress == .shuffling)
    #expect(browser.shown == before)
    browser.catalog.release()
    await reshuffle.value
    #expect(browser.model.orderProgress == nil)
    #expect(browser.shown != before)

    let patient = try await ShuffledBrowser()
    defer { patient.remove() }
    let quick = try await patient.startHeld { await $0.reshuffleCurrentFolder() }
    #expect(patient.model.orderProgress == nil)
    patient.catalog.release()
    await quick.value
}

@MainActor
@Test func cancelingKeepsTheOrderTheSettingsAndTheSeed() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let before = browser.shown
    await browser.model.selectFolder(browser.other.id)
    let other = browser.shown
    await browser.model.selectFolder(browser.trip.id)
    let changes: [@MainActor (AppModel) async -> Void] = [
        { await $0.reshuffleCurrentFolder() },
        { await $0.applyShuffleSettings(
            ShuffleSettingsChange(settings: balanced, seed: .given(ShuffleSeed(rawValue: 7)))) },
    ]
    for change in changes {
        let running = try await browser.startHeld(change)
        await browser.model.cancelOrder()
        await running.value
        browser.catalog.release()
        #expect(browser.shown == before)
        #expect(browser.model.shuffleSettings == .uniform)
        #expect(browser.model.sortError == nil)
        #expect(browser.savedSeed == ShuffleSeed(rawValue: 500))
    }
    try await browser.relaunch()
    #expect(browser.shown == before)
    await browser.model.selectFolder(browser.other.id)
    #expect(browser.shown == other)
}

// It shows the whole window, whose announcements other tests would get.
extension WindowTests {
    @Test func escapeCancelsTheShuffleBeforeItDismissesAMessage() async throws {
        let browser = try await ShuffledBrowser(progressDelay: .milliseconds(1))
        defer { browser.remove() }
        let model = browser.model
        let before = browser.shown
        model.finishedIndexing = IndexingReport(
            jobID: 1, processedFolderCount: 1, indexedMediaCount: 1)
        let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
        await waitUntil { model.orderProgress == .shuffling }
        let window = OffscreenWindow(AppShellView(model: model))
        defer { window.close() }

        #expect(window.press(.escape))
        await waitUntil { model.pendingOrder == nil }
        #expect(model.pendingOrder == nil)
        #expect(model.finishedIndexing != nil)
        browser.catalog.release()
        await reshuffle.value
        #expect(browser.shown == before)

        // Now it belongs to the message again. SwiftUI needs a moment to notice.
        await waitUntil { window.press(.escape) && model.finishedIndexing == nil }
        #expect(model.finishedIndexing == nil)

        // The same for the message about an error.
        model.indexingError = .failed
        let again = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
        await waitUntil { model.orderProgress == .shuffling }
        let second = OffscreenWindow(AppShellView(model: model))
        defer { second.close() }
        #expect(second.press(.escape))
        await waitUntil { model.pendingOrder == nil }
        #expect(model.pendingOrder == nil)
        #expect(model.indexingError == .failed)
        browser.catalog.release()
        await again.value
    }
}

@MainActor
@Test func cancelingRandomOrderKeepsTheOtherSortOrder() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let random = try await browser.startHeld { await $0.setFolderSortOrder(.random) }
    await browser.model.cancelOrder()
    await random.value
    #expect(browser.model.folderSortOrder == .filename)
    #expect(browser.sortStore.load() == .filename)
    #expect(try browser.shown == browser.ids(in: browser.trip))
}

@MainActor
@Test func cancelingWhileAFolderOpensGoesBackAndCatchesUp() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let before = browser.shown
    let opening = try await browser.startHeld { await $0.selectFolder(browser.other.id) }
    #expect(browser.model.selectedFolderID == browser.other.id)
    // Trip gets a photo while Other opens.
    addPhotosToTrip(browser)
    _ = try await browser.environment.indexer.rescanFolder(browser.trip.id, policy: .folderOpen)

    await browser.model.cancelOrder()
    await opening.value

    #expect(browser.model.selectedFolderID == browser.trip.id)
    #expect(Array(browser.shown.prefix(before.count)) == before)
    #expect(browser.shown.count == before.count + 2)
    #expect(browser.model.sortError == nil && browser.model.browserError == nil)
}

@MainActor
@Test func theWindowOpensWhileTheFirstFolderIsShuffled() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    try browser.quit(progressDelay: .milliseconds(1))
    let launch = try await browser.startHeld { await $0.start() }
    let model = browser.model
    await waitUntil { model.orderProgress == .shuffling }
    guard case .ready = model.phase else {
        Issue.record("the window waits for the order")
        return
    }
    #expect(!model.folderRows.isEmpty)
    #expect(model.selectedFolderID == browser.trip.id)

    // Opening another folder counts, and isn't undone once the launch goes on.
    browser.catalog.release()
    browser.catalog.hold(orders: true)
    let other = Task { await model.selectFolder(browser.other.id) }
    await launch.value
    browser.catalog.release()
    await other.value
    #expect(model.selectedFolderID == browser.other.id)
    #expect(model.folderContents?.folder?.id == browser.other.id)
    #expect(try await browser.shown == browser.freshOrder(of: browser.other, .uniform))
    await waitUntil { browser.stateStore.load()?.folderID == browser.other.id }
    #expect(browser.stateStore.load()?.folderID == browser.other.id)
}

@MainActor
@Test func aFolderOpenedRightAfterASlowLaunchHasNothingSelected() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    browser.model.selectItem(browser.shown.first)
    try browser.quit(progressDelay: .milliseconds(1))
    let model = browser.model
    let launch = try await browser.startHeld { await $0.start() }
    await waitUntil { model.orderProgress == .shuffling }
    // The saved photo is being read, to check that it is still the same.
    let gate = ReadGate()
    browser.items.afterNextItemsRead { gate.pass() }
    browser.catalog.release()
    await waitUntil { gate.didEnter }
    #expect(gate.didEnter)
    await model.selectFolder(browser.other.id)
    gate.release()
    await launch.value
    #expect(model.selectedFolderID == browser.other.id)
    #expect(model.selectedItemID == nil)
    #expect(model.gridScrollRestore == nil)
    // It opens the next time, although it was opened before places are saved.
    await waitUntil { browser.stateStore.load()?.folderID == browser.other.id }
    #expect(browser.stateStore.load()?.folderID == browser.other.id)
}

@MainActor
@Test func cancelingTheFirstOrderShowsTheFolderByFilenameForNow() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let selected = try #require(browser.shown.first)
    browser.model.selectItem(selected)
    try browser.quit(progressDelay: .milliseconds(1))
    let launch = try await browser.startHeld { await $0.start() }
    await browser.model.cancelOrder()
    await launch.value
    #expect(browser.model.folderSortOrder == .filename)
    #expect(try browser.shown == browser.ids(in: browser.trip))
    #expect(browser.model.selectedItemID == selected)
    #expect(browser.model.sortError == nil)
    // The next launch tries again.
    #expect(browser.sortStore.load() == .random)

    // Unless I choose what I see, also after another try at random order.
    await browser.model.setFolderSortOrder(.filename)
    #expect(browser.sortStore.load() == .filename)
    browser.sortStore.save(.random)
    let random = try await browser.startHeld { await $0.setFolderSortOrder(.random) }
    await browser.model.setFolderSortOrder(.filename)
    browser.catalog.release()
    await random.value
    #expect(browser.sortStore.load() == .filename)
}

@MainActor
@Test func onlyTheLastChoiceIsShown() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model

    // Another folder, which takes over the new seed
    let first = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    let second = Task { await model.selectFolder(browser.other.id) }
    await first.value
    browser.catalog.release()
    await second.value
    #expect(model.folderContents?.folder?.id == browser.other.id)
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 1_000))
    #expect(try await browser.shown == browser.freshOrder(of: browser.other, .uniform))

    // Other settings, which take over the new seed
    let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    let settings = Task {
        await model.applyShuffleSettings(ShuffleSettingsChange(settings: balanced, seed: .kept))
    }
    await reshuffle.value
    #expect(model.shuffleSettings == .uniform)
    browser.catalog.release()
    await settings.value
    #expect(model.shuffleSettings == balanced)
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 1_001))
    #expect(try await browser.shown == browser.freshOrder(of: browser.other, balanced))

    // Other settings, while only the first page of the order before is missing
    let gate = ReadGate()
    defer { gate.release() }
    browser.pages.afterNextItemsRead { gate.pass() }
    let complete = Task { await model.reshuffleCurrentFolder() }
    await waitUntil { gate.didEnter }
    let next = try await browser.startHeld {
        await $0.applyShuffleSettings(ShuffleSettingsChange(settings: .uniform, seed: .kept))
    }
    gate.release()
    await complete.value
    #expect(model.shuffleSettings == balanced)
    browser.catalog.release()
    await next.value
    #expect(model.shuffleSettings == .uniform)
    #expect(try await browser.shown == browser.freshOrder(of: browser.other, .uniform))

    // Another sort order, which gives up the new seed
    await model.setShowsSubfolders(false)
    let late = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    await model.setFolderSortOrder(.captureDate)
    browser.catalog.release()
    await late.value
    #expect(model.folderSortOrder == .captureDate)
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 1_002))
    #expect(try browser.shown == browser.environment.catalogStore.mediaItemIDs(
        inFolder: browser.other.id, sortedBy: .captureDate))

    // Back to the order that is still shown
    let again = try await browser.startHeld { await $0.setFolderSortOrder(.random) }
    await model.setFolderSortOrder(.captureDate)
    browser.catalog.release()
    await again.value
    #expect(model.folderSortOrder == .captureDate)
    #expect(model.pendingOrder == nil)
}

@MainActor
@Test func aSortOrderThatFailsGivesUpAReshuffleButKeepsTheOrder() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let before = browser.shown
    let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    browser.pages.setItemReadsFail(true)
    await browser.model.setFolderSortOrder(.captureDate)
    browser.catalog.release()
    await reshuffle.value
    #expect(browser.model.sortError == .notChanged(.sorting))
    #expect(browser.model.folderSortOrder == .random)
    #expect(browser.shown == before)
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 500))
}

@MainActor
@Test func onlyTheUserCancelsAnOrder() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let random = try await browser.startHeld { await $0.setFolderSortOrder(.random) }
    // Photos arrive after the order was read, and whoever asked for it is gone.
    addPhotosToTrip(browser)
    _ = try await browser.environment.indexer.rescanFolder(browser.trip.id, policy: .folderOpen)
    await browser.model.refreshLibrary()
    #expect(try browser.shown == browser.ids(in: browser.trip))
    random.cancel()
    browser.catalog.release()
    await random.value
    await browser.model.orderRefreshTask?.value
    #expect(browser.model.folderSortOrder == .random)
    #expect(browser.shown.count == 14)
}

@MainActor
@Test func aFolderOpenedDuringASwitchToRandomOrderOpensInRandomOrder() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let random = try await browser.startHeld { await $0.setFolderSortOrder(.random) }
    let other = Task { await model.selectFolder(browser.other.id) }
    await random.value
    await model.loadLibrary(using: browser.environment, refreshing: .folderList)
    #expect(model.folderContents?.folder?.id == browser.trip.id)
    browser.catalog.release()
    await other.value
    #expect(model.folderSortOrder == .random)
    #expect(try await browser.shown == browser.freshOrder(of: browser.other, .uniform))
}

@MainActor
@Test func pollingDuringIndexingNeverKeepsAFirstOrderFromAppearing() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    await model.selectFolder(browser.other.id)
    let read = try browser.ids(in: browser.trip) + browser.ids(in: browser.day)
    let opening = try await browser.startHeld { await $0.selectFolder(browser.trip.id) }
    let reads = browser.catalog.orderReads
    addPhotosToTrip(browser)
    let job = Task { await model.indexFolders([browser.trip.id], again: true) }
    // Many polls later, the new photos are in the catalog.
    let polls = model.loadGeneration
    await waitUntil { model.loadGeneration > polls + 10 && (try? browser.ids(in: browser.trip).count) == 14 }
    #expect(try browser.ids(in: browser.trip).count == 14)
    #expect(browser.catalog.orderReads == reads)
    #expect(model.indexProgress != nil)

    browser.catalog.release()
    await opening.value
    await waitUntil { browser.shown.count == read.count + 2 }
    #expect(browser.shown.count == read.count + 2)
    #expect(Set(browser.shown.prefix(read.count)) == Set(read))
    #expect(model.isIndexing)
    browser.lateGate.open()
    await job.value
}

@MainActor
@Test func colorLabelsSetWhileAnOrderIsMadeStay() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let changes: [@MainActor (AppModel) async -> Void] = [
        { await $0.reshuffleCurrentFolder() },
        { await $0.setFolderSortOrder(.filename) },
        { await $0.setFolderSortOrder(.random) },
    ]
    for (change, label) in zip(changes, [Label.red, .green, .blue]) {
        model.loadItemsIfNeeded(ids: browser.shown)
        await waitUntil { model.folderContents?.items.count == browser.shown.count }
        // While the first page was read, but isn't shown yet.
        let gate = ReadGate()
        browser.pages.afterNextItemsRead { gate.pass() }
        let running = Task { await change(model) }
        await waitUntil { gate.didEnter }
        #expect(gate.didEnter)
        for id in browser.shown {
            model.selectItem(id)
            await model.setSelectedItemLabel(label)
        }
        await model.setFolderLabel(label, for: [browser.trip.id])
        // A refresh starts and ends in between.
        await model.loadLibrary(using: browser.environment)
        gate.release()
        await running.value
        #expect(model.folderContents?.folder?.colorLabel == label)
        #expect(browser.model.folderContents?.items.allSatisfy { $0.colorLabel == label } == true)
    }

    // While the order itself is worked out
    let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    await model.setSelectedItemLabel(.purple)
    let labeled = try #require(model.selectedItemID)
    browser.catalog.release()
    await reshuffle.value
    #expect(model.folderContents?.loadedItems[labeled]?.colorLabel == .purple)
}

/// The photo was read again and isn't in the folder anymore, but the order that
/// leaves it out is still on its way.
@MainActor
@Test func labelForAPhotoThatLeftTheFolderSaysThatItMoved() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let photo = try #require(browser.shown.last)
    model.loadItemsIfNeeded(ids: [photo])
    model.selectItem(photo)
    await waitUntil { model.selectedItem != nil }
    try browser.move(photo, to: browser.other)
    browser.catalog.hold(refreshes: true)
    let refresh = Task { await model.refreshLibrary() }
    await waitUntil { model.selectedItem == nil }
    #expect(model.selectedItemID == photo)

    let labeling = Task { await model.setSelectedItemLabel(.red) }
    await waitUntil { model.runningChangeCount > 0 || model.labelError != nil }
    browser.catalog.release()
    await labeling.value
    await refresh.value

    #expect(model.labelError == .itemMoved)
    #expect(try browser.item(photo).colorLabel == nil)
    #expect(!browser.shown.contains(photo))
    #expect(model.selectedItemID == nil)
}

@MainActor
@Test func photoThatMovedToASubfolderCanBeLabeledRightAfterTheRefusal() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let photo = try #require(browser.ids(in: browser.trip).first)
    model.selectItem(photo)
    model.loadItemsIfNeeded(ids: [photo])
    await waitUntil { model.selectedItem != nil }
    try browser.move(photo, to: browser.day)

    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .itemMoved)
    #expect(model.selectedItem?.folderID == browser.day.id)
    await model.setSelectedItemLabel(.red)
    #expect(try browser.item(photo).colorLabel == .red)
}

/// Showing them can wait for an order that is being worked out.
@MainActor
@Test func aCheckGoesOnWhilePhotosItRecognizedAreShown() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let writer = try #require(browser.store.base as? any CatalogWriter)
    func save(in folder: Folder, isProvisional: Bool) throws {
        try writer.upsertMediaItems([MediaItemDraft(
            volumeID: folder.volumeID, folderID: folder.id, kind: .photo,
            path: try RelativePath("\(folder.path.displayPath)/moved.jpg"),
            metadata: .photo(try PhotoMetadata()), fileSize: 1, modifiedAt: 1_000, dateAdded: 1,
            contentFingerprint: try ContentFingerprint(
                fileSize: 1, sha256: String(repeating: "a", count: 64)),
            isProvisional: isProvisional)])
    }
    // An earlier check didn't get to compare these two.
    try save(in: browser.other, isProvisional: false)
    let original = try #require(browser.ids(in: browser.other).first)
    #expect(try browser.item(original).displayName == "moved.jpg")
    try writer.markMediaItemsMissing(ids: [original])
    try save(in: browser.trip, isProvisional: true)

    browser.catalog.hold(refreshes: true)
    let check = Task { await browser.model.rescanIndexedFolders() }
    await waitUntil { browser.catalog.isHolding }
    #expect(try browser.item(original).folderID == browser.trip.id)
    let store = browser.store.base
    let volume = browser.trip.volumeID
    await waitUntil { (try? store.lastScheduledRescanAt(volumeID: volume)) != nil }
    browser.catalog.release()
    #expect(await check.value)
}

/// The selected item stands for another photo by now, in a subfolder that is shown
/// as well. Nothing was refused before.
@MainActor
@Test func aRefreshDoesNotSelectAnotherPhotoInPlaceOfTheOneISee() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let selected = try await browser.selectPhotoThatIsReplacedAndMoved()

    await model.refreshLibrary()
    model.loadItemsIfNeeded(ids: browser.shown)
    await waitUntil { model.folderContents?.loadedItems[selected]?.fileSize == 2 }

    #expect(browser.shown.contains(selected))
    #expect(model.selectedItemID == nil)
    await model.setSelectedItemLabel(.blue)
    #expect(try browser.item(selected).colorLabel == nil)
}

@MainActor
@Test func labelAfterARefusedOneNeverGoesToAnotherPhoto() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let selected = try await browser.selectPhotoThatIsReplacedAndMoved()

    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemMoved)
    #expect(browser.shown.contains(selected))
    await model.setSelectedItemLabel(.blue)
    #expect(try browser.item(selected).colorLabel == nil)

    // Selected again, it is what the window shows.
    model.selectItem(selected)
    model.loadItemsIfNeeded(ids: [selected])
    await waitUntil { model.selectedItem != nil }
    await model.setSelectedItemLabel(.blue)
    #expect(try browser.item(selected).colorLabel == .blue)
}

@MainActor
@Test func changesFoundWhileThePageIsReadAreShown() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let gate = ReadGate()
    browser.pages.afterNextItemsRead { gate.pass() }
    let reshuffle = Task { await model.reshuffleCurrentFolder() }
    await waitUntil { gate.didEnter }
    // All files were changed on the NAS, and one is new.
    let changed = ShuffledBrowser.photos("t", 13).map {
        FileEntry(name: $0.name, kind: $0.kind, fileSize: 200, modifiedAt: 2_000)
    }
    browser.fileSystem.setListing(
        [ShuffledBrowser.folder("Day")] + changed, at: "\(ShuffledBrowser.library)/Trip")
    #expect(await model.rescanIndexedFolders())
    gate.release()
    await reshuffle.value

    #expect(browser.shown.count == 13)
    model.loadItemsIfNeeded(ids: browser.shown)
    await waitUntil { model.folderContents?.items.filter { $0.fileSize == 200 }.count == 13 }
    #expect(model.folderContents?.items.allSatisfy { $0.fileSize == 200 } == true)
}

@MainActor
@Test func filesThatChangedAreReadAgainWithoutMoving() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    model.loadItemsIfNeeded(ids: before)
    await waitUntil { model.folderContents?.items.count == before.count }
    let changed = ShuffledBrowser.photos("t", 12).map {
        FileEntry(name: $0.name, kind: $0.kind, fileSize: 200, modifiedAt: 2_000)
    }
    browser.fileSystem.setListing(
        [ShuffledBrowser.folder("Day")] + changed, at: "\(ShuffledBrowser.library)/Trip")
    #expect(await model.rescanIndexedFolders())

    model.loadItemsIfNeeded(ids: before)
    await waitUntil { model.folderContents?.items.allSatisfy { $0.fileSize == 200 } == true }
    #expect(model.folderContents?.items.allSatisfy { $0.fileSize == 200 } == true)
    #expect(browser.shown == before)
}

@MainActor
@Test func photosFoundWhileAFolderOpensAreShown() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let opening = try await browser.startHeld { await $0.selectFolder(browser.other.id) }
    // The order was read before this photo came.
    browser.fileSystem.setListing(
        ShuffledBrowser.photos("o", 7), at: "\(ShuffledBrowser.library)/Other")
    _ = try await browser.environment.indexer.rescanFolder(browser.other.id, policy: .folderOpen)
    let refresh = Task { await model.refreshLibrary() }
    await waitUntil { model.pendingOrder?.isOutdated == true }
    browser.catalog.release()
    await opening.value
    await refresh.value

    #expect(model.folderContents?.folder?.id == browser.other.id)
    let new = try #require(browser.ids(in: browser.other).max())
    #expect(browser.shown.count == 7)
    #expect(browser.shown.last == new)
}

@MainActor
@Test func aFolderLabelSetWhileARefreshReadsTheFolderStays() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let gate = ReadGate()
    browser.store.afterNextFolderRead { gate.pass() }
    let refresh = Task {
        _ = await model.loadLibrary(using: browser.environment, refreshing: .contents)
    }
    await waitUntil { gate.didEnter }
    #expect(gate.didEnter)
    await model.setFolderLabel(.red, for: [browser.trip.id])
    gate.release()
    await refresh.value
    #expect(model.folderContents?.folder?.colorLabel == .red)
}

/// The result of a refresh that the model hasn't received yet: one photo is gone.
@MainActor
private func resultOnItsWay(
    _ browser: ShuffledBrowser
) async throws -> (update: OrderingUpdate, gone: Int64) {
    let gone = try #require(browser.shown.first)
    try browser.move(gone, to: browser.other)
    let update = try #require(await browser.environment.shuffle.sessions.refresh(
        .afterChanges, of: Population(folderID: browser.trip.id)))
    return (update, gone)
}

@MainActor
@Test func ofTwoResultsInTheWrongOrderTheNewerOneIsShown() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    let older = try #require(model.newestOrder)
    let (newer, gone) = try await resultOnItsWay(browser)
    #expect(newer.revision > older.revision)

    model.noteOrder(newer, readAfter: .unknown)
    model.noteOrder(older.update, readAfter: .unknown)
    model.showNewestOrder()
    #expect(browser.shown == before.filter { $0 != gone })
}

/// What a check reported between the two is known to the one that was asked for later.
@MainActor
@Test func theSameOrderKnowsWhatWasReportedBeforeItsNewestRead() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let order = try #require(model.newestOrder).update
    let before = model.replacedItems.now
    try browser.report(browser.shown[1], for: browser.shown[0])
    let after = model.replacedItems.now
    model.noteOrder(order, readAfter: after)
    model.noteOrder(order, readAfter: before)
    #expect(model.newestOrder?.moment == after)
}

@MainActor
@Test func cancelingShowsWhatARefreshFoundMeanwhile() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    let (update, gone) = try await resultOnItsWay(browser)
    let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
    // It arrives now, but has to wait, because a new order is about to come.
    model.noteOrder(update, readAfter: .unknown)
    model.showNewestOrder()
    #expect(browser.shown == before)

    await model.cancelOrder()
    await reshuffle.value
    #expect(browser.shown == before.filter { $0 != gone })
}

@MainActor
@Test func anOrderThatCannotBeShownIsNotKept() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let random = try await browser.startHeld { await $0.setFolderSortOrder(.random) }
    // The folder left the tree, and its first page can't be read either.
    model.folderList = FolderList()
    browser.pages.setItemReadsFail(true)
    browser.catalog.release()
    await random.value

    #expect(model.sortError == .notChanged(.shuffling))
    #expect(model.folderSortOrder == .filename)
    #expect(try browser.shown == browser.ids(in: browser.trip))
    // Up to millions of IDs would stay in memory.
    let session = try await browser.environment.shuffle.sessions.refresh(
        .afterChanges, of: Population(folderID: browser.trip.id))
    #expect(session == nil)
}

@MainActor
@Test func aFailureSaysSoAndKeepsTheOrder() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    browser.catalog.setOrderFailure(ShuffleError.folderCycle(1))

    await model.applyShuffleSettings(ShuffleSettingsChange(settings: balanced, seed: .kept))
    #expect(model.sortError == .notChanged(.shuffling))
    #expect(browser.shown == before)
    #expect(model.shuffleSettings == .uniform)

    await model.selectFolder(browser.other.id)
    #expect(model.sortError == .notOpened(.shuffling))
    #expect(model.selectedFolderID == browser.trip.id)
    #expect(browser.shown == before)

    // A reshuffle that fails keeps the seed too.
    await model.reshuffleCurrentFolder()
    #expect(model.sortError == .notChanged(.shuffling))
    #expect(browser.shown == before)
    #expect(browser.savedSeed == ShuffleSeed(rawValue: 500))

    browser.catalog.setOrderFailure(nil)
    await model.reshuffleCurrentFolder()
    #expect(model.sortError == nil)
    #expect(browser.shown != before)

    // After a launch there is nothing to go back to.
    try browser.quit()
    browser.catalog.setOrderFailure(CatalogError.storageFailure)
    await browser.model.start()
    #expect(browser.model.sortError == .shownAlone(.shuffling))
    #expect(try browser.shown == browser.ids(in: browser.trip))
    #expect(browser.sortStore.load() == .random)
}

@MainActor
@Test func aFirstPageThatCannotBeReadDoesNotLoseTheOrder() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    browser.pages.setItemReadsFail(true)

    // The new seed is stored already, so the new order counts. Cells load photos.
    await model.reshuffleCurrentFolder()
    #expect(browser.shown != before)
    #expect(try await browser.shown == browser.freshOrder(of: browser.trip, .uniform))

    // The same when another folder opens. It also still follows changes.
    await model.selectFolder(browser.other.id)
    #expect(model.folderContents?.folder?.id == browser.other.id)
    #expect(try await browser.shown == browser.freshOrder(of: browser.other, .uniform))
    model.loadItemsIfNeeded(ids: browser.shown)
    await waitUntil { model.folderContents?.items.count == browser.shown.count }
    #expect(model.folderContents?.items.count == browser.shown.count)
    let gone = try #require(browser.shown.first)
    try browser.move(gone, to: browser.trip)
    await model.refreshLibrary()
    #expect(!browser.shown.contains(gone))
}
