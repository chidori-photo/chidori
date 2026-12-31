// Scenarios: "Choosing another sort order before the folder is there", "The remembered
// folder disappears before it is there" and "The library can't be read for a moment when
// chidori opens" in features/browsing/browser-state.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Opens chidori again in a folder, where a photo was selected and scrolled to. The read
/// of its order is held back, but the window is there already.
/// - Parameters:
///   - folder: Nil for Trip.
///   - photoFolder: The one that the photo is in. Nil for the open one.
///   - changeCatalog: Runs while chidori is closed.
@MainActor
private func relaunchSlowly(
    _ browser: ShuffledBrowser, in folder: Folder? = nil, photoFolder: Folder? = nil,
    changeCatalog: () throws -> Void = {}
) async throws -> (photo: Int64, launch: Task<Void, Never>) {
    if let folder {
        await browser.model.selectFolder(folder.id)
    }
    let photo = try #require(browser.ids(in: photoFolder ?? folder ?? browser.trip).last)
    browser.model.selectItem(photo)
    browser.model.recordScrollAnchor(
        BrowserScrollAnchor(
            itemID: photo, itemCanonicalKey: try browser.item(photo).path.canonicalKey, offsetX: 0, offsetY: 3),
        for: .grid)
    try browser.quit(progressDelay: .milliseconds(1))
    try changeCatalog()
    let launch = try await browser.startHeld { await $0.start() }
    let model = browser.model
    await waitUntil { model.orderProgress != nil }
    return (photo, launch)
}

/// Whether `start` has noticed that its request for the first folder was replaced: it
/// waits for the newer one, or it is done, or it wrongly opens another folder.
@MainActor
private func waitUntilLaunchNoticed(in browser: ShuffledBrowser) async {
    let model = browser.model
    await waitUntil {
        model.isRestoringBrowserState || model.isBrowserStateReady || model.selectedFolderID != browser.trip.id
    }
}

/// - Parameter before: The order that chidori was left in.
@MainActor
private func expectPlace(_ photo: Int64, in browser: ShuffledBrowser, before: FolderSortOrder = .random) {
    let model = browser.model
    #expect(model.folderContents?.folder?.id == browser.trip.id)
    #expect(model.selectedFolderID == browser.trip.id)
    #expect(model.selectedItemID == photo)
    // A position in a random order means nothing in another one.
    #expect(model.gridScrollRestore?.anchor.itemID == (before == .random ? nil : photo))
    #expect(model.browserError == nil)
    #expect(browser.stateStore.load()?.folderID == browser.trip.id, "the place isn't forgotten")
}

/// Moves the photos of Other to Trip and marks Other missing, as a check does. The folder
/// list leaves it out then.
@MainActor
private func removeOther(from browser: ShuffledBrowser) throws {
    for id in try browser.ids(in: browser.other) {
        try browser.move(id, to: browser.trip)
    }
    let writer = try #require(browser.store.base as? any CatalogWriter)
    _ = try writer.markFolderMissing(folderID: browser.other.id, limit: .max)
}

/// What the user can choose besides a sort order while the first folder loads.
enum FirstFolderChoice: CaseIterable {
    case reshuffle
    /// Turns the switch for subfolders on.
    case shuffle
    case subfoldersOn
    case subfoldersOff
    /// Sorted, so that no ordering session is needed anymore.
    case subfoldersOffWhileSorted

    var orderBefore: FolderSortOrder { self == .subfoldersOffWhileSorted ? .filename : .random }
    var showsSubfoldersBefore: Bool { self != .shuffle && self != .subfoldersOn }
    var showsSubfoldersAfter: Bool { self != .subfoldersOff && self != .subfoldersOffWhileSorted }

    @MainActor
    func apply(to model: AppModel) async {
        switch self {
        case .reshuffle:
            await model.reshuffleCurrentFolder()
        case .shuffle:
            await model.applyShuffleSettings(
                ShuffleSettingsChange(settings: ShuffledBrowser.balanced, seed: .kept))
        case .subfoldersOn, .subfoldersOff, .subfoldersOffWhileSorted:
            await model.setShowsSubfolders(showsSubfoldersAfter)
        }
    }
}

/// Why the first folder is shown without its subfolders.
enum ShownAloneReason: CaseIterable {
    case switchedOff
    case newerOrderCanceled
    case newerOrderFailed
}

/// What can't be read after the choice came to nothing.
enum UnreadablePart: CaseIterable {
    case openFolder
    case wholeLibrary
}

/// One after another, because a test here can keep a thread of Swift's pool waiting for each
/// read that it holds back. Too many at the same time would stop all tests.
@MainActor
@Suite(.serialized)
struct FirstFolderTests {
    @Test(arguments: [(FolderSortOrder.random, false), (.random, true), (.filename, true)])
    func anotherSortOrderChosenWhileTheFirstFolderLoadsKeepsThePlace(
        before: FolderSortOrder, showsSubfolders: Bool
    ) async throws {
        let browser = try await ShuffledBrowser(order: before, showsSubfolders: showsSubfolders)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model

        // The new order isn't shown yet when the launch finds out that its own is gone.
        let gate = ReadGate()
        browser.pages.afterNextItemsRead { gate.pass() }
        let sorting = Task.immediate { await model.setFolderSortOrder(.captureDate) }
        browser.catalog.release()
        // If chidori opens another folder, this one's photos are never read.
        await waitUntil { gate.didEnter || model.selectedFolderID != browser.trip.id }
        await waitUntilLaunchNoticed(in: browser)
        gate.release()
        await sorting.value
        await launch.value

        #expect(model.folderSortOrder == .captureDate)
        #expect(browser.shown == (try await browser.sortedOrder(
            of: browser.trip, .captureDate, includesSubfolders: showsSubfolders)))
        expectPlace(photo, in: browser, before: before)
    }

    @Test func theLastOfSeveralSortOrdersCountsWhileTheFirstFolderLoads() async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model

        let first = Task.immediate { await model.setFolderSortOrder(.captureDate) }
        await waitUntilLaunchNoticed(in: browser)
        let gate = ReadGate()
        browser.pages.afterNextItemsRead { gate.pass() }
        let second = Task.immediate { await model.setFolderSortOrder(.filename) }
        await first.value
        browser.catalog.release()
        // If chidori opens another folder, this one's photos are never read.
        await waitUntil { gate.didEnter || model.selectedFolderID != browser.trip.id }
        gate.release()
        await second.value
        await launch.value

        #expect(model.folderSortOrder == .filename)
        #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, .filename)))
        expectPlace(photo, in: browser)
    }

    /// The newer order can fail or be given up as well. The folder is shown without its
    /// subfolders then, as when the first order fails.
    @Test(arguments: [false, true])
    func thePlaceStaysIfTheNewerSortOrderDoesNotCome(fails: Bool) async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model

        let sorting = Task.immediate { await model.setFolderSortOrder(.captureDate) }
        await waitUntilLaunchNoticed(in: browser)
        if fails {
            browser.catalog.setOrderFailure(UnexpectedFailure())
            browser.catalog.release()
        } else {
            await model.cancelOrder()
        }
        await sorting.value
        await launch.value

        #expect(!model.showsSubfolders)
        #expect(model.sortError == (fails ? .shownAlone(.sorting) : nil))
        expectPlace(photo, in: browser)
    }

    /// Reading the library then fails too, maybe only for a moment.
    @Test(arguments: [false, true], UnreadablePart.allCases)
    func thePlaceStaysSavedIfTheLibraryCannotBeReadEither(choiceFails: Bool, part: UnreadablePart) async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model
        let saved = try #require(browser.stateStore.load())
        model.environment?.getLibraryFolders = GetLibraryFolders(store: browser.store)
        if part == .openFolder {
            browser.pages.setOrderReadsFail(true)
        } else {
            browser.store.setFolderListReadsFail(true)
            // The folder list is only read again if something about the library changed.
            browser.mount.setPath(nil)
        }

        let sorting = Task.immediate { await model.setFolderSortOrder(.captureDate) }
        await waitUntilLaunchNoticed(in: browser)
        if choiceFails {
            browser.catalog.setOrderFailure(UnexpectedFailure())
            browser.catalog.release()
        } else {
            await model.cancelOrder()
        }
        await sorting.value
        await launch.value
        #expect(model.folderContents == nil)
        model.flushBrowserStateSave()
        #expect(browser.stateStore.load() == saved)

        browser.pages.setOrderReadsFail(false)
        browser.store.setFolderListReadsFail(false)
        browser.mount.setPath("/Volumes/Test")
        if part == .openFolder {
            #expect(model.browserError == .loadFailed)
            // What the button Try Again does.
            await model.loadFailedFolderAgain()
        } else {
            // The window has no button for this and says to reopen chidori. This stands for
            // the next load that works, whatever asks for it.
            await model.refreshLibrary()
        }
        expectPlace(photo, in: browser)
        #expect(model.isBrowserStateReady)
    }

    @Test func anotherFolderOpenedAfterTheFailureIsThePlaceToReturnTo() async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let (_, launch) = try await relaunchSlowly(browser)
        let model = browser.model
        browser.pages.setOrderReadsFail(true)
        await model.cancelOrder()
        await launch.value
        #expect(model.browserError == .loadFailed)

        browser.pages.setOrderReadsFail(false)
        await model.selectFolder(browser.other.id)
        #expect(model.folderContents?.folder?.id == browser.other.id)
        #expect(model.selectedItemID == nil)
        #expect(model.browserError == nil)
        model.flushBrowserStateSave()
        #expect(browser.stateStore.load()?.folderID == browser.other.id)
    }

    /// Nothing can interrupt the read of a sorted folder on its own. But the place doesn't
    /// wait for it, or it would replace what I select meanwhile.
    @Test func thePlaceIsThereAtOnceIfIGiveUpAFolderOnItsOwn() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model

        let gate = ReadGate()
        defer { gate.release() }
        browser.pages.afterNextItemIDsRead { gate.pass() }
        let choosing = Task.immediate { await model.setShowsSubfolders(false) }
        await waitUntil { gate.didEnter && model.isRestoringBrowserState }
        await model.cancelOrder()
        await waitUntil { model.browserStatePendingKeyFetches.isEmpty }
        expectPlace(photo, in: browser, before: .filename)
        #expect(model.isBrowserStateReady)

        let other = try #require(browser.shown.first)
        model.selectItem(other)
        gate.release()
        await choosing.value
        await launch.value
        #expect(model.selectedItemID == other)
    }

    /// A refresh takes over from the one that canceling began. Until it has read the folder,
    /// there is nothing to restore, and the root folder doesn't open instead.
    @Test func givingUpAFolderOnItsOwnDuringARefreshKeepsThePlace() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model
        let gates = (choice: ReadGate(), cancel: ReadGate(), refresh: ReadGate())
        defer { [gates.choice, gates.cancel, gates.refresh].forEach { $0.release() } }

        browser.pages.afterNextItemIDsRead { gates.choice.pass() }
        let choosing = Task.immediate { await model.setShowsSubfolders(false) }
        await waitUntil { gates.choice.didEnter && model.isRestoringBrowserState }
        browser.pages.afterNextItemIDsRead { gates.cancel.pass() }
        let canceling = Task.immediate { await model.cancelOrder() }
        await waitUntil { gates.cancel.didEnter }
        // Canceling goes on only when the refresh reads the folder.
        browser.pages.afterNextItemIDsRead { gates.refresh.pass(insteadOf: [gates.cancel]) }
        let refreshing = Task.immediate { await model.refreshLibrary() }
        await waitUntil { gates.refresh.didEnter }
        await canceling.value
        #expect(model.selectedFolderID == browser.trip.id)
        #expect(model.isRestoringBrowserState)

        gates.refresh.release()
        await refreshing.value
        gates.choice.release()
        await choosing.value
        await launch.value
        expectPlace(photo, in: browser, before: .filename)
    }

    /// The same if the refresh ends last. The choice is over then, and nothing is shown yet.
    @Test(arguments: [false, true])
    func thePlaceWaitsForARefreshThatEndsAfterTheChoice(fails: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model
        let gates = (choice: ReadGate(), back: ReadGate(), refresh: ReadGate())
        defer { [gates.choice, gates.back, gates.refresh].forEach { $0.release() } }

        if fails {
            browser.pages.failNextOrderRead()
            browser.pages.afterNextItemIDsRead { gates.back.pass() }
        } else {
            browser.pages.afterNextItemIDsRead { gates.choice.pass() }
        }
        let choosing = Task.immediate { await model.setShowsSubfolders(false) }
        var canceling: Task<Void, Never>?
        if !fails {
            await waitUntil { gates.choice.didEnter && model.isRestoringBrowserState }
            browser.pages.afterNextItemIDsRead { gates.back.pass() }
            canceling = Task.immediate { await model.cancelOrder() }
        }
        await waitUntil { gates.back.didEnter }
        // The others go on only when the refresh reads the folder.
        browser.pages.afterNextItemIDsRead { gates.refresh.pass(insteadOf: [gates.choice, gates.back]) }
        let refreshing = Task.immediate { await model.refreshLibrary() }
        await waitUntil { gates.refresh.didEnter }
        await canceling?.value
        await choosing.value
        await launch.value
        #expect(model.selectedFolderID == browser.trip.id)
        #expect(model.isRestoringBrowserState)

        gates.refresh.release()
        await refreshing.value
        expectPlace(photo, in: browser, before: .filename)
        #expect(model.isBrowserStateReady)
    }

    /// Then that folder is the place to return to.
    @Test func anotherFolderChosenAfterAnotherSortOrderWins() async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let (_, launch) = try await relaunchSlowly(browser)
        let model = browser.model

        let sorting = Task.immediate { await model.setFolderSortOrder(.captureDate) }
        await waitUntilLaunchNoticed(in: browser)
        let opening = Task.immediate { await model.selectFolder(browser.other.id) }
        browser.catalog.release()
        await sorting.value
        await opening.value
        await launch.value

        #expect(model.folderContents?.folder?.id == browser.other.id)
        #expect(model.selectedItemID == nil)
        #expect(model.isBrowserStateReady)
        await waitUntil { browser.stateStore.load()?.folderID == browser.other.id }
        #expect(browser.stateStore.load()?.folderID == browser.other.id)
    }

    /// A refresh finds that the folder is gone, and opens the root folder. That is the place
    /// to return to from then on, even before its photos are there.
    @Test(arguments: [false, true])
    func theLaunchEndsWhenItsFolderIsGoneMeanwhile(choosesAnotherOrder: Bool) async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let (_, launch) = try await relaunchSlowly(browser, in: browser.other)
        let model = browser.model
        let root = try #require(model.currentSnapshot?.rootFolder).id

        var sorting: Task<Void, Never>?
        if choosesAnotherOrder {
            sorting = Task.immediate { await model.setFolderSortOrder(.captureDate) }
            await waitUntil { model.isRestoringBrowserState }
        }
        try removeOther(from: browser)
        let refreshing = Task.immediate { await model.refreshLibrary() }
        await waitUntil { model.pendingOrder?.source == .folder(root) }
        // Both end, because the order for the root folder replaced theirs.
        await sorting?.value
        await launch.value

        #expect(model.isBrowserStateReady)
        model.flushBrowserStateSave()
        #expect(browser.stateStore.load()?.folderID == root)

        browser.catalog.release()
        await refreshing.value
        #expect(model.folderContents?.folder?.id == root)
        #expect(model.folderSortOrder == (choosesAnotherOrder ? .captureDate : .random))
        #expect(model.browserError == nil)

        // A later choice doesn't open the root folder once more.
        let openings = model.selectionGeneration
        let last: Int64 = try #require(browser.shown.last)
        model.selectItem(last)
        await model.setFolderSortOrder(.filename)
        #expect(model.selectionGeneration == openings)
        model.flushBrowserStateSave()
        #expect(browser.stateStore.load()?.folderID == root)
        #expect(browser.stateStore.load()?.selectedItemID == model.selectedItemID)
    }

    /// A refresh leaves the folder to the choice that is still on its way, which reads it
    /// again for that and fails. The folder is shown all the same.
    @Test func thePlaceComesBackIfTheChoiceFailsAfterARefresh() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model

        let choiceGate = ReadGate()
        browser.pages.afterNextItemIDsRead { choiceGate.pass() }
        let choosing = Task.immediate { await model.setShowsSubfolders(false) }
        await waitUntil { choiceGate.didEnter && model.isRestoringBrowserState }
        await model.refreshLibrary()
        #expect(model.pendingOrder?.isOutdated == true)
        #expect(model.folderContents == nil && model.isRestoringBrowserState)

        browser.pages.failNextOrderRead()
        choiceGate.release()
        await choosing.value
        browser.catalog.release()
        await launch.value

        // The folder was read once more without its subfolders, as I chose.
        #expect(!model.showsSubfolders && model.sortError == nil)
        #expect(model.isBrowserStateReady)
        expectPlace(photo, in: browser, before: .filename)
    }

    @Test(arguments: FirstFolderChoice.allCases)
    func otherChoicesWhileTheFirstFolderLoadsKeepThePlace(choice: FirstFolderChoice) async throws {
        let browser = try await ShuffledBrowser(
            order: choice.orderBefore, showsSubfolders: choice.showsSubfoldersBefore)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model

        let gate = ReadGate()
        browser.pages.afterNextItemsRead { gate.pass() }
        let choosing = Task.immediate { await choice.apply(to: model) }
        // Only a newer request ends the one of the launch, which is still held back.
        await waitUntilLaunchNoticed(in: browser)
        browser.catalog.release()
        // If chidori opens another folder, this one's photos are never read.
        await waitUntil { gate.didEnter || model.selectedFolderID != browser.trip.id }
        gate.release()
        await choosing.value
        await launch.value

        #expect(model.folderSortOrder == choice.orderBefore)
        #expect(model.showsSubfolders == choice.showsSubfoldersAfter)
        #expect(model.shuffleSettings == (choice == .shuffle ? ShuffledBrowser.balanced : .uniform))
        #expect(await browser.seedInUse == ShuffleSeed(rawValue: choice == .reshuffle ? 1_001 : 1_000))
        #expect(browser.shown == (choice.orderBefore == .random
            ? try await browser.freshOrder(of: browser.trip, model.shuffleSettings)
            : try browser.ids(in: browser.trip)))
        #expect(model.isBrowserStateReady)
        expectPlace(photo, in: browser, before: choice.orderBefore)
    }

    /// The root folder opens instead, in the order chosen last and without an error.
    @Test func anotherSortOrderCountsIfTheSavedFolderIsGone() async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let (_, launch) = try await relaunchSlowly(browser, in: browser.other) {
            try removeOther(from: browser)
        }
        let model = browser.model
        let root = try #require(model.currentSnapshot?.rootFolder).id
        #expect(model.selectedFolderID == root)

        let sorting = Task.immediate { await model.setFolderSortOrder(.captureDate) }
        browser.catalog.release()
        await sorting.value
        await launch.value

        #expect(model.folderContents?.folder?.id == root)
        #expect(model.folderSortOrder == .captureDate)
        #expect(model.selectedItemID == nil)
        #expect(model.gridScrollRestore == nil)
        #expect(model.browserError == nil)
        #expect(model.sortError == nil)
        #expect(model.isBrowserStateReady)
        model.flushBrowserStateSave()
        #expect(browser.stateStore.load()?.folderID == root)
    }

    /// The photo isn't shown then, so it can't stay selected. The folder is still the place.
    @Test(arguments: ShownAloneReason.allCases)
    func aPhotoFromASubfolderIsNotSelectedIfTheFolderIsShownAlone(reason: ShownAloneReason) async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser, photoFolder: browser.day)
        let model = browser.model
        #expect(browser.stateStore.load()?.selectedItemID == photo)

        let choosing = Task.immediate {
            if reason == .switchedOff {
                await model.setShowsSubfolders(false)
            } else {
                await model.setFolderSortOrder(.captureDate)
            }
        }
        await waitUntilLaunchNoticed(in: browser)
        if reason == .newerOrderCanceled {
            await model.cancelOrder()
        } else {
            browser.catalog.setOrderFailure(reason == .newerOrderFailed ? UnexpectedFailure() : nil)
            browser.catalog.release()
        }
        await choosing.value
        await launch.value

        #expect(model.folderContents?.folder?.id == browser.trip.id)
        #expect(Set(browser.shown) == Set(try browser.ids(in: browser.trip)))
        #expect(model.selectedItemID == nil)
        #expect(model.gridScrollRestore == nil)
        #expect(model.browserError == nil)
        #expect(model.isBrowserStateReady)
        model.flushBrowserStateSave()
        let saved = try #require(browser.stateStore.load())
        #expect(saved.folderID == browser.trip.id)
        #expect(saved.selectedItemID == nil)
        #expect(saved.gridScroll == nil)
    }
}
