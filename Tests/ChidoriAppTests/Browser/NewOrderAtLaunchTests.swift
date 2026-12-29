// Scenarios: the rule "Each time I open chidori, random order is a new one" in
// features/browsing/random-order.feature, "How long a seed counts" in
// features/browsing/shuffle-settings.feature, and "A place in another order doesn't count" in
// features/browsing/browser-state.feature.
#if DEBUG
import Foundation
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private extension ShuffledBrowser {
    /// The order of a folder with its subfolders for a seed, worked out without the app.
    func order(of folder: Folder, _ settings: ShuffleSettings, _ seed: ShuffleSeed) async throws -> [Int64] {
        let population = Population(folderID: folder.id, includesSubfolders: true)
        let read = try await catalog.base.shuffleInput(
            of: population, for: settings.configuration, checkCancellation: {})
        return try OrderingSession(
            of: population, read: read, configuration: settings.configuration, seed: seed).snapshot.itemIDs
    }

    /// Notes that the grid and the filmstrip were scrolled to this photo.
    func scroll(to photo: Int64) throws {
        let key = try item(photo).path.canonicalKey
        for layout in [ThumbnailGridViewLayout.grid, .filmstrip] {
            model.recordScrollAnchor(
                BrowserScrollAnchor(itemID: photo, itemCanonicalKey: key, offsetX: 0, offsetY: 3), for: layout)
        }
    }
}

@MainActor
@Test func openingChidoriMakesOneNewSeedForAllFolders() async throws {
    let balanced = ShuffledBrowser.balanced
    let browser = try await ShuffledBrowser(settings: balanced, showsSubfolders: true)
    defer { browser.remove() }
    let trip = browser.shown
    let seed = await browser.seedInUse
    #expect(try await trip == browser.order(of: browser.trip, balanced, seed))
    await browser.model.selectFolder(browser.other.id)
    let other = browser.shown
    await browser.model.selectFolder(browser.trip.id)

    try await browser.relaunch()

    let next = await browser.seedInUse
    #expect(next != seed)
    #expect(browser.model.shuffleSettings == balanced)
    #expect(browser.shown != trip)
    #expect(try await browser.shown == browser.order(of: browser.trip, balanced, next))
    await browser.model.selectFolder(browser.other.id)
    #expect(browser.shown != other)
    #expect(try await browser.shown == browser.order(of: browser.other, balanced, next))
    #expect(await browser.model.makeShuffleSettingsDraft()?.seed == next, "the settings show it")

    // Not only the first time.
    try await browser.relaunch()
    #expect(await ![seed, next].contains(browser.seedInUse))
}

@MainActor
@Test func theFirstFolderIsReadAndShuffledOnlyOnce() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    try browser.quit()
    let seed = await browser.seedInUse
    #expect(browser.catalog.orderReads == 0)
    await browser.model.start()
    #expect(browser.catalog.orderReads == 1)
    #expect(await browser.seedInUse == seed, "it was there before the folder")
}

@MainActor
@Test func anEnteredSeedCountsUntilIQuitAndCanBeEnteredAgain() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let mine = ShuffleSettingsChange(settings: .uniform, seed: .given(ShuffleSeed(rawValue: 7)))
    await browser.model.applyShuffleSettings(mine)
    let trip = browser.shown
    await browser.model.selectFolder(browser.other.id)
    await browser.model.selectFolder(browser.trip.id)
    #expect(browser.shown == trip)
    #expect(await browser.seedInUse == ShuffleSeed(rawValue: 7))

    try await browser.relaunch()
    #expect(await browser.seedInUse != ShuffleSeed(rawValue: 7))
    #expect(browser.shown != trip)
    await browser.model.applyShuffleSettings(mine)
    #expect(browser.shown == trip)
}

/// What opens folders, works orders out again or reads the catalog makes no new seed.
@MainActor
@Test func nothingElseChangesTheSeedOrTheOrder() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let (seed, order) = (await browser.seedInUse, browser.shown)
    let collection = try await browser.createItaly().id
    let events: [(name: String, run: @MainActor () async -> Void)] = [
        ("another folder", { await model.selectFolder(browser.other.id) }),
        ("a smart collection", { await model.openCollection(collection) }),
        ("another strategy", {
            // This one turns on the photos of subfolders.
            await model.chooseShuffleStrategy(.hierarchical)
            await model.chooseShuffleStrategy(.uniform)
            await model.setShowsSubfolders(false)
        }),
        ("another sort order", {
            await model.setFolderSortOrder(.filename)
            await model.setFolderSortOrder(.random)
        }),
        ("the photos of subfolders", {
            await model.setShowsSubfolders(true)
            await model.setShowsSubfolders(false)
        }),
        ("a check", { await model.rescanIndexedFolders() }),
        ("indexing", { await model.indexFolders([browser.trip.id], again: true) }),
    ]
    for event in events {
        await event.run()
        await model.selectFolder(browser.trip.id)
        await waitUntil { !model.isIndexing }
        await model.orderRefreshTask?.value
        #expect(await browser.seedInUse == seed, "\(event.name)")
        #expect(browser.shown == order, "\(event.name)")
    }
}

/// The old scroll position is about a photo that is somewhere else now.
///
/// - Parameter isWindowOpen: Whether the photos are in the window before chidori knows which one
///   was active, as after a slow launch.
@MainActor
@Test(arguments: [0, 8, 16], [false, true])
func theActivePhotoIsInViewInTheNewOrder(place: Int, isWindowOpen: Bool) async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let active = browser.shown[place]
    browser.model.selectItem(active)
    try browser.scroll(to: browser.shown[place == 8 ? 0 : 8])

    let grid = try await relaunch(browser, isWindowOpen: isWindowOpen)
    defer { grid.coordinator.tearDown() }

    #expect(browser.model.selectedItemID == active)
    #expect(grid.shownItemIDs.contains(active))
    // Nothing takes the views away from there.
    #expect(browser.model.gridScrollRestore == nil)
    #expect(browser.model.filmstripScrollRestore == nil)
}

@MainActor
@Test(arguments: [false, true])
func withoutAnActivePhotoTheNewOrderBeginsAtItsStart(isWindowOpen: Bool) async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    // Wherever this one is now, the start of the order is what counts.
    for place in [8, 16] {
        try browser.scroll(to: browser.shown[place])
        let grid = try await relaunch(browser, isWindowOpen: isWindowOpen)
        defer { grid.coordinator.tearDown() }
        #expect(browser.model.selection.isEmpty)
        #expect(grid.offset <= 0)
        #expect(grid.shownItemIDs.first == browser.shown.first)
        #expect(browser.model.gridScrollRestore == nil)
        #expect(browser.model.filmstripScrollRestore == nil)
    }
}

/// Then the folder is shown by filename, but the position is still one in random order.
@MainActor
@Test func anOldPositionAlsoDoesNotCountIfICancelTheFirstOrder() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    try browser.scroll(to: browser.ids(in: browser.trip)[9])
    try browser.quit(progressDelay: .milliseconds(1))
    let launch = try await browser.startHeld { await $0.start() }
    await browser.model.cancelOrder()
    await launch.value
    browser.catalog.release()
    try #require(browser.model.folderSortOrder == .filename)
    #expect(browser.model.gridScrollRestore == nil)
    #expect(browser.model.filmstripScrollRestore == nil)
}

/// If I left it in random order, the position is one in that. In a new random order, none counts.
@MainActor
@Test(arguments: [(FolderSortOrder.random, .filename), (.filename, .random)] as [(FolderSortOrder, FolderSortOrder)])
func anOldPositionDoesNotCountIfIChooseAnotherOrderBeforeTheFirstOneIsThere(
    before: FolderSortOrder, after: FolderSortOrder
) async throws {
    let browser = try await ShuffledBrowser(order: before, showsSubfolders: true)
    defer { browser.remove() }
    try browser.scroll(to: browser.shown[9])
    try browser.quit(progressDelay: .milliseconds(1))
    let model = browser.model
    let launch = try await browser.startHeld { await $0.start() }
    await waitUntil { model.orderProgress != nil }

    let choosing = Task.immediate { await model.setFolderSortOrder(after) }
    browser.catalog.release()
    await launch.value
    await choosing.value

    try #require(model.folderSortOrder == after && model.isBrowserStateReady)
    #expect(model.gridScrollRestore == nil)
    #expect(model.filmstripScrollRestore == nil)
}

/// The order that I choose in a smart collection counts for folders too, but chidori returns to the
/// folder from before, whose position is one in the earlier order.
@MainActor
@Test(arguments: [(FolderSortOrder.random, .filename), (.filename, .captureDate)] as [(FolderSortOrder, FolderSortOrder)])
func anOldPositionDoesNotCountIfIChooseAnotherOrderInASmartCollection(
    before: FolderSortOrder, after: FolderSortOrder
) async throws {
    let browser = try await ShuffledBrowser(order: before)
    defer { browser.remove() }
    let collection = try await browser.createItaly().id
    try browser.scroll(to: browser.shown[9])
    browser.model.flushBrowserStateSave()
    await browser.model.openCollection(collection)
    await browser.model.setFolderSortOrder(after)

    try await browser.relaunch()

    let model = browser.model
    try #require(model.folderContents?.folder?.id == browser.trip.id && model.folderSortOrder == after)
    #expect(model.gridScrollRestore == nil)
    #expect(model.filmstripScrollRestore == nil)
}

/// Opens chidori again, and shows its photos in a grid.
@MainActor
private func relaunch(_ browser: ShuffledBrowser, isWindowOpen: Bool) async throws -> SmallGrid {
    try browser.quit()
    let model = browser.model
    guard isWindowOpen else {
        await model.start()
        let grid = SmallGrid(model: model)
        grid.update()
        return grid
    }
    // The saved photos are being read, to check that they are still the same.
    let gate = ReadGate()
    defer { gate.release() }
    browser.items.afterNextItemsRead { gate.pass() }
    let launch = Task { await model.start() }
    await waitUntil { gate.didEnter }
    try #require(model.folderContents != nil)
    let grid = SmallGrid(model: model)
    grid.update()
    gate.release()
    await launch.value
    grid.update()
    return grid
}

extension WindowTests {
    /// chidori keeps running.
    @Test func closingTheWindowAndOpeningItAgainKeepsTheOrder() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let (seed, order) = (await browser.seedInUse, browser.shown)
        let app = await HostedApp(browser.model)
        app.closeForGood()
        await app.settle()
        try #require(browser.model.isWindowClosed)
        let next = await HostedApp(browser.model)
        defer { next.closeForGood() }
        await next.settle()
        #expect(await browser.seedInUse == seed)
        #expect(browser.shown == order)
    }

    @Test func theShuffleSettingsSayHowLongTheSeedCounts() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let draft = try #require(await browser.model.makeShuffleSettingsDraft())
        let form = OffscreenWindow(ShuffleSettingsView(
            draft: draft, makeSeed: { draft.seed }, onApply: { _ in }, onCancel: {}))
        defer { form.close() }
        let texts = form.spokenNames(.staticText)
        #expect(texts.contains { $0.contains("until you quit chidori") })
        #expect(texts.contains { $0.contains("copy the seed and enter it again") })
    }
}
#endif
