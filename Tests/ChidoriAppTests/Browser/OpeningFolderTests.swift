// Scenarios: features/browsing/opening-folders.feature
#if DEBUG
import AppKit
import Foundation
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// A folder that is opening. Its photos are read but don't arrive before `finish`.
@MainActor
private struct HeldOpening {
    let release: () -> Void
    let task: Task<Void, Never>

    func finish() async {
        release()
        await task.value
    }
}

private extension ShuffledBrowser {
    /// Sorted, a folder on its own only has to be read. Shuffled, an ordering session works
    /// its order out.
    static func make(isShuffled: Bool, progressDelay: Duration = .seconds(3_600)) async throws -> ShuffledBrowser {
        try await ShuffledBrowser(order: isShuffled ? .random : .filename, progressDelay: progressDelay)
    }

    func startOpening(_ folder: Folder) async throws -> HeldOpening {
        guard model.folderSortOrder != .random else {
            let catalog = catalog
            let task = try await startHeld { await $0.selectFolder(folder.id) }
            return HeldOpening(release: { catalog.release() }, task: task)
        }
        let gate = ReadGate()
        readGates.append(gate)
        pages.afterNextItemIDsRead(ofFolder: folder.id) { gate.pass() }
        let model = model
        let task = Task { await model.selectFolder(folder.id) }
        await waitUntil { gate.didEnter }
        try #require(gate.didEnter)
        return HeldOpening(release: gate.release, task: task)
    }

    /// Selects a photo of Trip.
    func selectPhoto() -> Int64 {
        let photo = shown[2]
        model.selectItem(photo)
        return photo
    }

    /// A check finds a new photo. It is on the NAS too, so the check of the folder that
    /// opens finds nothing new and doesn't make up for what opening it missed.
    func findPhoto(in folder: Folder, besides others: [FileEntry]) throws {
        fileSystem.setListing(
            others + [FileEntry(name: "new.jpg", kind: .regularFile, fileSize: 1, modifiedAt: 1_000)],
            at: "/Volumes/Test/\(folder.path.displayPath)")
        try save(1, as: "new.jpg", in: folder)
    }

    func expectTrip(selecting photo: Int64) {
        #expect(model.selectedFolderID == trip.id)
        #expect(model.selectedFolderIDs == [trip.id])
        #expect(model.openContents?.folder?.id == trip.id)
        #expect(model.selectedItemID == photo)
    }
}

private extension HostedApp {
    /// What VoiceOver reads in the toolbar below the photos.
    func photoToolbarNames() throws -> Set<String> {
        try Set(controls(
            Self.buttonRoles.union(["AXSlider", "AXStaticText", "AXImage", "AXGroup", "AXUnknown"]),
            inside: "Photo toolbar").keys)
    }
}

/// Each folder that is held back blocks one of Swift's shared threads, and too many at once
/// would leave none for the other tests. Here they run one after another, together with
/// those that show a whole window.
extension WindowTests {
    @Test(arguments: [false, true])
    func whatIDoMeanwhileIsNotDoneToAnyPhoto(isShuffled: Bool) async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: isShuffled)
        defer { browser.remove() }
        let model = browser.model
        let photo = browser.selectPhoto()
        await waitUntil { model.canPerformMediaItemAction(.revealInFinder) }
        let performer = try #require(
            browser.environment.mediaItemActionPerformer as? FakeMediaItemActionPerformer)
        model.gridWidth = 900
        let columns = model.gridRow.columns
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        #expect(model.selectedFolderIDs == [browser.other.id])
        #expect(model.folderContents?.folder?.id == browser.trip.id)

        await model.chooseSelectedItemLabel(.red)
        await model.setSelectedItemLabel(.red)
        model.keywordEntry.text = "Rome"
        model.addKeywordText()
        await model.newestChange?.value
        #expect(model.keywordEntry.text == "Rome", "for the photos of the other folder")
        #expect(model.takePhotosToKeyword(model.photosNow, orRefuse: { _ in }) == nil)
        #expect(model.keywordError == nil && model.labelError == nil && model.labelToConfirm == nil)
        await model.performMediaItemAction(.revealInFinder)
        #expect(!model.canPerformMediaItemAction(.revealInFinder))
        for change: (AppModel) -> Void in [
            { $0.selectItem(browser.shown[5]) }, { $0.selectItem(nil) }, { $0.toggleItem(browser.shown[5]) },
            { $0.extendSelection(to: browser.shown[5]) }, { $0.selectAllItems(activating: nil) },
            { $0.selectFirstItem() }, { $0.selectLastItem() }, { $0.stepToPhoto(forward: true) },
        ] {
            change(model)
            #expect(model.selection == MediaSelection(photo))
        }
        model.openLoupe()
        #expect(model.loupe == nil)
        model.stepThumbnailSize(1)
        #expect(model.gridRow.columns == columns)
        model.toggleFilterLabel(.red)
        #expect(model.filtering.chosen.isEmpty)
        model.filtering.failed = MediaFilter(labels: [.red])
        model.tryFilterAgain()
        #expect(model.filtering.chosen.isEmpty)

        await opening.finish()
        await model.newestChange?.value
        #expect(model.openContents?.folder?.id == browser.other.id)
        #expect(model.selection.isEmpty)
        #expect(performer.performed.isEmpty)
        for id in try browser.ids(in: browser.trip) + browser.ids(in: browser.other) {
            #expect(try browser.item(id).colorLabel == nil)
            #expect(try model.savedKeywords(ofItem: id).isEmpty)
        }
        // From here on, it is about the new photos.
        model.selectItem(browser.shown[0])
        await model.setSelectedItemLabel(.green)
        #expect(try browser.item(browser.shown[0]).colorLabel == .green)
    }

    /// Not something the user does: the item stands for another photo now.
    @Test func aPhotoThatIsAnotherOneIsDeselectedAlsoMeanwhile() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let photo = browser.selectPhoto()
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        browser.model.deselectItems([photo])
        #expect(browser.model.selection.isEmpty)
        await opening.finish()
    }

    /// The same if a change of keywords from before is refused, and nobody knows what the
    /// photo was. If I cancel, the next change would go to another photo otherwise.
    @Test func aRefusedPhotoIsDeselectedAlsoMeanwhile() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        _ = browser.selectPhoto()
        let refused = model.photosToChange
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        await model.readRefusedItems(refused, known: [], using: browser.environment)
        await model.cancelOrder()
        #expect(model.openContents?.folder?.id == browser.trip.id)
        #expect(model.selection.isEmpty)
        await opening.finish()
    }

    @Test func loupeViewStaysAsItIsMeanwhile() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let photo = browser.selectPhoto()
        model.loadItemsIfNeeded(ids: [photo])
        await waitUntil { model.selectedItem != nil }
        model.openLoupe()
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        model.toggleLoupeZoom()
        #expect(model.loupe == LoupeState())
        model.closeLoupe()
        #expect(model.loupe == LoupeState())
        await opening.finish()
        model.closeLoupe()
        #expect(model.loupe == nil)
    }

    @Test(arguments: [false, true])
    func aSortOrderChosenMeanwhileIsForTheNewFolder(isShuffled: Bool) async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: isShuffled)
        defer { browser.remove() }
        let model = browser.model
        let before = browser.shown
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        let gate = ReadGate()
        defer { gate.release() }
        browser.pages.afterNextItemIDsRead { gate.pass() }
        let sorting = Task { await model.setFolderSortOrder(.dateAdded) }
        await waitUntil { gate.didEnter }
        #expect(browser.shown == before)
        opening.release()
        gate.release()
        await sorting.value
        await opening.task.value
        #expect(model.openContents?.folder?.id == browser.other.id)
        #expect(model.folderSortOrder == .dateAdded)
        #expect(browser.shown == (try await browser.sortedOrder(
            of: browser.other, .dateAdded, includesSubfolders: false)))
        #expect(!model.isUpdatingSort)
    }

    @Test(arguments: [false, true])
    func onlyTheThirdFolderOpens(isShuffled: Bool) async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: isShuffled)
        defer { browser.remove() }
        let model = browser.model
        let second = try await browser.startOpening(browser.other)
        defer { second.release() }
        let third = Task { await model.selectFolder(browser.day.id) }
        await waitUntil { model.selectedFolderID == browser.day.id }
        if isShuffled { second.release() }
        await third.value
        #expect(model.openContents?.folder?.id == browser.day.id)
        await second.finish()
        #expect(model.openContents?.folder?.id == browser.day.id)
        #expect(model.selectedFolderIDs == [browser.day.id])
    }

    /// Going back to the folder that is still in view keeps its photos, with the selection.
    @Test(arguments: [false, true])
    func theFolderInViewCanBeChosenAgain(isShuffled: Bool) async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: isShuffled)
        defer { browser.remove() }
        let photo = browser.selectPhoto()
        let before = browser.shown
        let second = try await browser.startOpening(browser.other)
        defer { second.release() }
        let back = Task { await browser.model.selectFolder(browser.trip.id) }
        await waitUntil { browser.model.selectedFolderID == browser.trip.id }
        browser.expectTrip(selecting: photo)
        if isShuffled { second.release() }
        await back.value
        await second.finish()
        browser.expectTrip(selecting: photo)
        #expect(browser.shown == before)
    }

    /// The read can't be interrupted, but nobody has to wait for it.
    @Test(arguments: [false, true])
    func cancelingGoesBackAtOnceAndCatchesUp(isShuffled: Bool) async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: isShuffled)
        defer { browser.remove() }
        let model = browser.model
        let photo = browser.selectPhoto()
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        try browser.save(1, as: "new.jpg", in: browser.trip)

        await model.cancelOrder()
        // A session ends its request itself.
        if isShuffled { await opening.task.value }
        browser.expectTrip(selecting: photo)
        #expect(browser.shown.count == 13)
        #expect(model.browserError == nil && model.sortError == nil && model.pendingOrder == nil)

        await opening.finish()
        browser.expectTrip(selecting: photo)
        #expect(browser.shown.count == 13)
    }

    /// Opening is given up for good, so the next choice starts from the folder in view.
    @Test func aSortThatIsCanceledDoesNotBlockTheNextOne() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let gate = ReadGate()
        defer { gate.release() }
        browser.pages.afterNextItemIDsRead { gate.pass() }
        let sorting = Task { await model.setFolderSortOrder(.captureDate) }
        await waitUntil { gate.didEnter }
        // Until it is done, the controls for the order can't be used.
        #expect(model.isUpdatingSort)
        await model.setFolderSortOrder(.random)
        #expect(model.pendingOrder?.choice.sortOrder == .captureDate)
        await model.cancelOrder()
        #expect(!model.isUpdatingSort)
        #expect(model.folderSortOrder == .filename)
        await model.setFolderSortOrder(.dateAdded)
        #expect(model.folderSortOrder == .dateAdded)
        gate.release()
        await sorting.value
        #expect(model.folderSortOrder == .dateAdded)
        #expect(browser.sortStore.load() == .dateAdded)
    }

    @Test func aFolderThatCannotBeReadLeavesMeWhereIWas() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let photo = browser.selectPhoto()
        try browser.save(1, as: "new.jpg", in: browser.trip)
        browser.pages.failNextOrderRead()
        await model.selectFolder(browser.other.id)
        browser.expectTrip(selecting: photo)
        #expect(model.browserError == .loadFailed && model.sortError == nil)
        #expect(browser.shown.count == 13)
        await model.loadFailedFolderAgain()
        #expect(model.openContents?.folder?.id == browser.other.id)
        #expect(model.browserError == nil)
    }

    /// The message is about a folder that I no longer want.
    @Test func aFailureIsNotReportedOnceAThirdFolderIsOpen() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        // Fails to read Other, and holds the read of Trip that follows.
        browser.pages.failNextOrderRead()
        let gate = ReadGate()
        defer { gate.release() }
        browser.pages.afterNextItemIDsRead { gate.pass() }
        let failing = Task { await model.selectFolder(browser.other.id) }
        await waitUntil { gate.didEnter }
        #expect(model.selectedFolderID == browser.trip.id)
        await model.selectFolder(browser.day.id)
        gate.release()
        await failing.value
        #expect(model.openContents?.folder?.id == browser.day.id)
        #expect(model.browserError == nil)
    }

    /// I went back to the folder in view, so only its photos would have been read again.
    @Test(arguments: [false, true])
    func theFolderInViewStaysIfItIsNotReadAgain(isCanceled: Bool) async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let photo = browser.selectPhoto()
        let before = browser.shown
        if isCanceled {
            let again = try await browser.startOpening(browser.trip)
            defer { again.release() }
            await model.cancelOrder()
            await again.finish()
        } else {
            browser.pages.failNextOrderRead()
            await model.selectFolder(browser.trip.id)
        }
        browser.expectTrip(selecting: photo)
        #expect(browser.shown == before)
        #expect(model.browserError == (isCanceled ? nil : .loadFailed))
        #expect(model.sortError == nil)
    }

    /// Then the folder from before can't be read again either. Its photos stay, and Try
    /// Again is still for the one that I opened.
    @Test func tryingAgainIsForTheFolderIOpenedIfNoneCanBeRead() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let photo = browser.selectPhoto()
        browser.pages.setOrderReadsFail(true)
        await model.selectFolder(browser.other.id)
        browser.expectTrip(selecting: photo)
        #expect(browser.shown.count == 12)
        #expect(model.browserError == .loadFailed)
        #expect(model.browserErrorSequence == 1, "said once")
        browser.pages.setOrderReadsFail(false)
        await model.loadFailedFolderAgain()
        #expect(model.openContents?.folder?.id == browser.other.id)
    }

    @Test func aShuffleThatIGiveUpMeanwhileIsNotWorkedOutAnyFurther() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        let shuffle = try await browser.startHeld { await $0.setFolderSortOrder(.random) }
        await model.setFolderSortOrder(.filename)
        #expect(model.openContents?.folder?.id == browser.other.id)
        #expect(try browser.shown == browser.ids(in: browser.other))
        await shuffle.value
        // The catalog is still held back, so only being canceled ends the read.
        await waitUntil { !browser.catalog.isHolding }
        #expect(!browser.catalog.isHolding)
        await opening.finish()
        #expect(model.folderSortOrder == .filename)
    }

    /// The request in the middle still waits for the shuffle to end when the last one
    /// begins. What a check finds from then on is for the last one.
    @Test func aRequestThatWasReplacedDoesNotHideWhatChangedFromTheNewestOne() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        let shuffle = try await browser.startHeld { await $0.setFolderSortOrder(.random) }
        let gate = ReadGate()
        defer { gate.release() }
        // The shuffle may still hold up its thread. Nobody waits for the first read of the other
        // folder anymore, so this one takes its place (`BlockedPoolThreads`).
        browser.pages.afterNextItemIDsRead { [others = browser.readGates] in gate.pass(insteadOf: others) }
        var hasSortingEnded = false
        // Both run up to their first `await`, before anything else can.
        let sorting = Task.immediate {
            await model.setFolderSortOrder(.filename)
            hasSortingEnded = true
        }
        let third = Task.immediate { await model.selectFolder(browser.day.id) }
        let refresh = Task.immediate {
            _ = await model.loadLibrary(using: browser.environment, refreshing: .contents)
        }
        await waitUntil { gate.didEnter && (hasSortingEnded || model.openContents != nil) }
        try browser.findPhoto(in: browser.day, besides: ShuffledBrowser.photos("d", 5))
        gate.release()
        await third.value
        #expect(model.openContents?.folder?.id == browser.day.id)
        #expect(browser.shown.count == 6)
        await refresh.value
        await sorting.value
        await shuffle.value
        await opening.finish()
    }

    /// A check can end meanwhile, and its refresh of the library reads the new folder too.
    @Test(arguments: [false, true])
    func photosFoundMeanwhileAreThereOnceTheFolderIs(isShuffled: Bool) async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: isShuffled)
        defer { browser.remove() }
        let model = browser.model
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        try browser.findPhoto(in: browser.other, besides: ShuffledBrowser.photos("o", 6))
        let refresh = Task { await model.refreshLibrary() }
        await waitUntil { model.pendingOrder?.isOutdated == true }
        // Only the request that opens the folder shows it.
        #expect(model.folderContents?.folder?.id == browser.trip.id)
        await opening.finish()
        await refresh.value
        #expect(model.openContents?.folder?.id == browser.other.id)
        #expect(browser.shown.count == 7)
    }

    /// The refresh began first, so what it is about is in what opening the folder reads. It
    /// must not ask for the folder once more, which would also say that photos are sorted.
    @Test(arguments: [nil, FolderSortOrder.dateAdded])
    func aRefreshThatEndsLaterLeavesTheFolderAsItIs(orderChosenMeanwhile: FolderSortOrder?) async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        try browser.findPhoto(in: browser.other, besides: ShuffledBrowser.photos("o", 6))
        let gate = ReadGate()
        defer { gate.release() }
        browser.store.afterNextFolderRead { gate.pass() }
        let refresh = Task { _ = await model.loadLibrary(using: browser.environment, refreshing: .contents) }
        await waitUntil { gate.didEnter }
        if let orderChosenMeanwhile {
            await model.setFolderSortOrder(orderChosenMeanwhile)
        }
        await opening.finish()
        #expect(model.openContents?.folder?.id == browser.other.id)
        #expect(browser.shown.count == 7)

        let (reads, requests) = (browser.pages.orderReadCount, model.lastOrderRequest)
        gate.release()
        await refresh.value
        #expect(browser.pages.orderReadCount == reads)
        #expect(model.lastOrderRequest == requests)
        #expect(browser.shown.count == 7)
    }

    /// A poll takes over what the refresh was asked for. The folder has been read since.
    @Test func aPollAfterARefreshDoesNotReadTheFolderAgain() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        let gate = ReadGate()
        defer { gate.release() }
        browser.store.afterNextFolderRead { gate.pass() }
        let refresh = Task { _ = await model.loadLibrary(using: browser.environment, refreshing: .contents) }
        await waitUntil { gate.didEnter }
        await opening.finish()
        let reads = browser.pages.orderReadCount
        await model.loadLibrary(using: browser.environment, isProgressPoll: true)
        gate.release()
        await refresh.value
        #expect(browser.pages.orderReadCount == reads)
        #expect(model.openContents?.folder?.id == browser.other.id)
    }

    /// The last look at the library when indexing ends doesn't ask for photos. It only finds
    /// that the folder has another state than when its photos were read.
    @Test(arguments: [false, true])
    func aFolderThatChangedItsStateMeanwhileIsReadAgain(endsLater: Bool) async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        model.environment?.getLibraryFolders = GetLibraryFolders(store: browser.store)
        let environment = try #require(model.environment)
        let writer = try #require(browser.store.base as? any CatalogWriter)
        _ = try writer.markFolderStale(folderID: browser.other.id)
        await model.refreshLibrary()
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        try browser.findPhoto(in: browser.other, besides: ShuffledBrowser.photos("o", 6))
        _ = try writer.markFolderIndexed(folderID: browser.other.id, checkedAt: 2_000)
        let gate = ReadGate()
        defer { gate.release() }
        if endsLater {
            browser.store.afterNextFolderListRead { gate.pass() }
        }
        let load = Task { _ = await model.loadLibrary(using: environment) }
        if endsLater {
            await waitUntil { gate.didEnter }
            await opening.finish()
            gate.release()
            await load.value
        } else {
            await load.value
            await opening.finish()
        }
        #expect(model.openContents?.folder?.id == browser.other.id)
        #expect(browser.shown.count == 7)
    }

    /// Cells load the details of photos all the time while I scroll.
    @Test func sortingGoesOnWhileDetailsOfPhotosArrive() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let gate = ReadGate()
        defer { gate.release() }
        let reads = browser.pages.orderReadCount
        browser.pages.afterNextItemIDsRead { gate.pass() }
        let sorting = Task { await model.setFolderSortOrder(.dateAdded) }
        await waitUntil { gate.didEnter }
        let photo = browser.shown[8]
        try #require(model.folderContents?.loadedItems[photo] == nil)
        model.showReadItems([try browser.item(photo)])
        gate.release()
        await sorting.value
        #expect(model.folderSortOrder == .dateAdded)
        #expect(browser.pages.orderReadCount == reads + 1)
    }

    /// Sorting reads the photos for the refresh, so it also does the rest of it.
    @Test func aRefreshWhileSortingLetsThumbnailsThatFailedLoadAgain() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let gates = (sort: ReadGate(), refresh: ReadGate())
        defer { [gates.sort, gates.refresh].forEach { $0.release() } }
        browser.pages.afterNextItemIDsRead { gates.sort.pass() }
        let sorting = Task { await model.setFolderSortOrder(.dateAdded) }
        await waitUntil { gates.sort.didEnter }
        model.thumbnails[browser.shown[0]] = .unavailable
        browser.pages.afterNextItemIDsRead { gates.refresh.pass() }
        let refresh = Task { _ = await model.loadLibrary(using: browser.environment, refreshing: .contents) }
        await waitUntil { gates.refresh.didEnter }
        gates.sort.release()
        await sorting.value
        gates.refresh.release()
        await refresh.value
        #expect(model.folderSortOrder == .dateAdded)
        #expect(model.thumbnails.states.isEmpty)
    }

    /// New photos come several times a second then, and would start the read over each time.
    /// Once the folder is sorted, the next poll brings those that are missing.
    @Test func sortingEndsWhilePhotosAreIndexed() async throws {
        let browser = try await ShuffledBrowser(order: .filename, pollInterval: .seconds(3_600))
        defer { browser.remove() }
        let model = browser.model
        browser.addLateFolder()
        let job = Task { await model.indexFolders([browser.trip.id], again: true) }
        func late() -> Folder? {
            try? browser.environment.catalogStore.folders().first {
                $0.path.displayPath == "Library/Trip/Late" && $0.indexState == .indexing
            }
        }
        await waitUntil { model.isIndexing && late() != nil }
        let folder = try #require(late())
        await model.selectFolder(folder.id)
        try #require(model.openContents?.folder?.id == folder.id)

        let gate = ReadGate()
        defer { gate.release() }
        browser.pages.afterNextItemIDsRead { gate.pass() }
        let sorting = Task { await model.setFolderSortOrder(.dateAdded) }
        await waitUntil { gate.didEnter }
        for number in 1...3 {
            try browser.save(Int64(number), as: "new \(number).jpg", in: folder)
            await model.loadLibrary(using: browser.environment, isProgressPoll: true)
            #expect(browser.shown.count == number)
        }
        let reads = browser.pages.orderReadCount
        gate.release()
        await sorting.value
        #expect(model.folderSortOrder == .dateAdded)
        #expect(browser.pages.orderReadCount == reads)
        await model.loadLibrary(using: browser.environment, isProgressPoll: true)
        #expect(browser.shown.count == 3)
        #expect(model.isIndexing)
        browser.lateGate.open()
        await job.value
    }

    /// The folder that opens isn't shown early in the new order, which counts only once its
    /// photos are there.
    @Test func aRefreshMeanwhileDoesNotSeparateThePhotosFromTheirOrder() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        let gate = ReadGate()
        defer { gate.release() }
        browser.pages.afterNextItemIDsRead { gate.pass() }
        let sorting = Task { await model.setFolderSortOrder(.dateAdded) }
        await waitUntil { gate.didEnter }
        await model.refreshLibrary()
        await model.cancelOrder()
        #expect(model.openContents?.folder?.id == browser.trip.id)
        #expect(model.folderSortOrder == .filename)
        #expect(try browser.shown == browser.ids(in: browser.trip))
        gate.release()
        await sorting.value
        await opening.finish()
    }

    @Test func aFolderThatCannotBeReadLeavesMeThereAlsoAfterARefresh() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        let model = browser.model
        let photo = browser.selectPhoto()
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        browser.pages.setOrderReadsFail(true)
        await model.refreshLibrary()
        #expect(model.folderContents?.folder?.id == browser.trip.id)
        #expect(model.selectedFolderID == browser.other.id)
        // Only the folder itself says that it can't be read.
        await model.loadLibrary(using: browser.environment, refreshing: .contents)
        #expect(model.browserError == nil)
        browser.pages.setOrderReadsFail(false)
        await model.cancelOrder()
        browser.expectTrip(selecting: photo)
        await opening.finish()
        browser.expectTrip(selecting: photo)
    }

    /// While the folder is read on its own, the order with the subfolders is still in view.
    @Test func photosFoundWhileTheSwitchGoesOffAreThereIfICancel() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let gate = ReadGate()
        defer { gate.release() }
        browser.pages.afterNextItemIDsRead { gate.pass() }
        let turningOff = Task { await model.setShowsSubfolders(false) }
        await waitUntil { gate.didEnter }
        try browser.save(1, as: "new.jpg", in: browser.trip)
        await model.loadLibrary(using: browser.environment, refreshing: .contents)
        await model.cancelOrder()
        #expect(model.showsSubfolders)
        #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, .filename)))
        #expect(browser.shown.count == 18)
        gate.release()
        await turningOff.value
        #expect(browser.shown.count == 18)
    }

    @Test(arguments: [false, true])
    func quittingMeanwhileReturnsToThePhotosInView(isShuffled: Bool) async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: isShuffled)
        defer { browser.remove() }
        let photo = browser.selectPhoto()
        let opening = try await browser.startOpening(browser.other)
        browser.model.flushBrowserStateSave()
        let saved = try #require(browser.stateStore.load())
        #expect(saved.folderID == browser.trip.id)
        #expect(saved.folderCanonicalKey == browser.trip.path.canonicalKey)
        #expect(saved.selectedItemID == photo)
        await opening.finish()
        await waitUntil { browser.stateStore.load()?.folderID == browser.other.id }
        #expect(browser.stateStore.load()?.selectedItemID == nil)
    }

    // MARK: - The window

    @Test(arguments: [false, true])
    func thePhotosStayUntilThoseOfTheNextFolderAreThere(isShuffled: Bool) async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: isShuffled)
        defer { browser.remove() }
        for number in 0..<40 {
            try browser.save(Int64(number + 1), as: "more \(number).jpg", in: browser.trip)
            try browser.save(Int64(number + 101), as: "more \(number).jpg", in: browser.other)
        }
        await browser.model.refreshLibrary()
        let app = await HostedApp(browser.model)
        defer { app.close() }
        try app.scrollGrid(to: 400)
        await app.settle()
        let grid = try app.grid()
        let place = try app.photosInView()
        let filmstrip = try #require(app.filmstrip)
        let toolbar = try app.photoToolbar()

        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        await app.settle()
        let tree = try app.folderTree()
        #expect(tree.selectedRowIndexes.count == 1)
        #expect(browser.model.selectedFolderIDs == [browser.other.id])
        #expect(try app.grid() === grid && app.filmstrip === filmstrip)
        #expect(grid.accessibilityLabel() == "Items in Trip")
        #expect(try app.photosInView() == place)
        #expect(try app.photoToolbar() == toolbar)
        #expect(app.window.title.hasPrefix("Trip"))
        #expect(app.window.subtitle.contains("photos"))

        await opening.finish()
        await app.settle()
        #expect(try app.grid().accessibilityLabel() == "Items in Other")
        #expect(app.window.title.hasPrefix("Other"))
        #expect(try app.photosInView().range.lowerBound == 0)
        // Nothing remembers the place in the folder from before.
        let anchor = try #require(browser.model.browserScrollAnchors[.grid])
        #expect(browser.shown.contains(anchor.itemID))
    }

    /// Everything that is said about the photos in view stays with them: the messages, the
    /// filter, and which subfolder the photo is in. With `isClearing`, a new search for all
    /// photos hasn't found them yet.
    @Test(arguments: [(isClearing: false, showsBar: false), (true, false), (false, true)])
    func whatIsSaidAboutThePhotosStaysAsWell(isClearing: Bool, showsBar: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        // It isn't indexed, so the filter may lack photos.
        let writer = try #require(browser.store.base as? any CatalogWriter)
        let trip = try #require(try browser.store.base.folder(id: browser.trip.id))
        _ = try writer.addSubfolders(
            [ListedSubfolder(path: browser.day.path), ListedSubfolder(path: try RelativePath("Library/Trip/New"))],
            ifUnchanged: FolderWithSubfolders(
                folder: trip, subfolders: try browser.store.base.childFolders(parentID: trip.id)))
        _ = try writer.markFolderStale(folderID: browser.trip.id)
        await model.refreshLibrary()
        let first: Int64 = try #require(browser.ids(in: browser.day).first)
        model.selectItem(first)
        await model.setSelectedItemLabel(.red)
        await model.filter(labels: [.red])
        #expect(browser.shown.count == 1)
        model.filtering.showsBar = showsBar
        if isClearing { model.filtering.chosen = MediaFilter() }
        model.filtering.failed = MediaFilter(labels: [.red])
        model.setBrowserError(.loadFailed, folderID: browser.trip.id)
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 700))
        defer { app.close() }
        await waitUntil { model.selectedItem != nil }
        await app.settle()
        // The details are in a popover, so they get a window of their own here.
        func details() throws -> [String] {
            let snapshot = try #require(model.currentSnapshot)
            let window = OffscreenWindow(LibraryDetails(model: model, snapshot: snapshot) { _ in })
            defer { window.close() }
            return window.spokenNames(.staticText)
        }
        let toolbar = try app.photoToolbarNames()
        let folderDetails = try details()
        #expect(toolbar.contains { $0.hasSuffix(" is in subfolder Day") })
        #expect(folderDetails.contains("Library/Trip"))
        let texts = try app.textFrames()
        let subtitle = app.window.subtitle
        #expect(texts.keys.contains("Problem: \(FilterText.notUpdated)"))
        #expect(texts.keys.contains("Note: \(LibrarySummaryText.staleText(wasFinished: true))"))
        #expect(texts.keys.contains("Note: \(FilterText.mayLackPhotos)") == !isClearing)
        #expect(texts.keys.contains(FilterText.looking) == isClearing)
        #expect(texts.keys.contains { $0.hasPrefix("Filter: Red") } == !showsBar)
        #expect(model.canChooseThumbnailSize)

        let opening = try await browser.startHeld { await $0.selectFolder(browser.other.id) }
        await app.settle()
        #expect(model.isLeavingFolder)
        #expect(try app.textFrames() == texts)
        #expect(try app.photoToolbarNames() == toolbar)
        #expect(try details() == folderDetails)
        #expect(app.window.subtitle == subtitle)
        #expect(model.canChooseThumbnailSize)
        if showsBar {
            let keywords = try #require(try app.element("AXButton", "Keywords"))
            #expect(keywords.value(forKey: "accessibilityEnabled") as? Bool == true)
        }
        browser.catalog.release()
        await opening.value
        await app.settle()
        #expect(model.openContents?.folder?.id == browser.other.id)
        #expect(try !app.texts().contains("Problem: \(FilterText.notUpdated)"))
    }

    @Test func aSlowFolderShowsProgressInPlaceOfThePhotosAndCanBeCanceled() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false, progressDelay: .milliseconds(1))
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        let photo = browser.selectPhoto()
        await app.settle()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)

        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        await waitUntil { model.orderProgress != nil }
        #expect(await announcements.said(in: app) == ["Opening folder…"])
        #expect(try app.texts().contains("Opening folder…"))
        #expect(app.views(NSCollectionView.self).isEmpty)
        #expect(app.window.title.hasPrefix("Other"))

        // A third folder doesn't bring the photos of the first one back.
        let third = try await browser.startOpening(browser.day)
        defer { third.release() }
        await app.settle()
        #expect(app.views(NSCollectionView.self).isEmpty)
        #expect(app.window.title.hasPrefix("Day"))

        let cancel = try #require(try app.element("AXButton", "Cancel Opening"))
        _ = cancel.perform(NSSelectorFromString("accessibilityPerformPress"))
        await waitUntil { model.pendingOrder == nil && model.selectedItem != nil }
        #expect(await announcements.said(in: app) == ["Opening has ended."])
        #expect(app.window.title.hasPrefix("Trip"))
        #expect(try app.selectedCells(in: app.grid()) == [2])
        #expect(model.selectedItemID == photo)
        await opening.finish()
        await third.finish()
        #expect(model.openContents?.folder?.id == browser.trip.id)
    }

    /// SwiftUI leaves what it replaces in the window while that is animated, and on GitHub's Mac
    /// also without an animation. Menu commands and keys then still found the old photos.
    @Test(arguments: ["the progress", "a problem", "nothing", "another folder", "the grid alone"])
    func photosAreGoneAtOnceWhateverTakesTheirPlace(what: String) async throws {
        let model = PreviewFixtures.makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        try await app.showPhotos(20)
        func photoViews() -> [String?] {
            app.views(ThumbnailCollectionView.self).map { $0.accessibilityLabel() }.sorted { $0 ?? "" < $1 ?? "" }
        }
        let grid = try #require(app.grid().accessibilityLabel())
        try #require(photoViews() == ["Filmstrip", grid])
        let contents = try #require(model.folderContents)
        let folders = try #require(model.environment).catalogStore.folders()
        let other = try #require(folders.first { $0.id != contents.folder?.id && $0.indexState == .indexed })
        let next = OpenFolderContents(
            folder: other, snapshot: try MediaIDSnapshot(folderID: other.id, itemIDs: contents.snapshot.itemIDs),
            loadedItems: contents.loadedItems)
        // It would take hours.
        withAnimation(.linear(duration: 10_000)) {
            switch what {
            case "another folder":
                model.folderContents = next
            case "the grid alone":
                model.showsFilmstrip = false
            default:
                model.folderContents = nil
                if what == "the progress" { model.orderProgress = .opening }
                if what == "a problem" { model.browserError = .loadFailed }
            }
        }
        await app.settle()
        switch what {
        case "another folder": #expect(photoViews() == ["Filmstrip", "Items in \(other.displayName)"])
        case "the grid alone": #expect(photoViews() == [grid])
        default: #expect(photoViews() == [])
        }
    }

    /// While the photos from before are still in view, the buttons don't turn gray: that would
    /// only flicker if the folder is ready at once. What they do is refused all the same.
    @Test(arguments: [false, true])
    func buttonsAreDisabledOnceTheProgressIsThere(isSlow: Bool) async throws {
        let browser = try await ShuffledBrowser.make(
            isShuffled: false, progressDelay: isSlow ? .milliseconds(1) : .seconds(3_600))
        defer { browser.remove() }
        let model = browser.model
        model.showsRightPanel = true
        model.startChoosingKeyword()
        await model.addKeywords("Family")
        model.selectItem(browser.shown[1])
        await model.addKeywords("Boats")
        _ = browser.selectPhoto()
        await model.addKeywords("Rome")
        await model.filter(labels: [nil])
        model.filtering.showsBar = true
        let app = await HostedApp(model, size: NSSize(width: 1_300, height: 1_000))
        defer { app.close() }
        let names = ["Add Boats", "Add or Remove Family", "Remove Rome", "Boats", "Clear Filter"]
        func enabled() throws -> [String: Bool] {
            var found: [String: Bool] = [:]
            let clear = try app.element("AXButton", "Clear Filter")
            for button in try app.panelElements() + [clear].compactMap({ $0 }) {
                if let name = button.value(forKey: "accessibilityLabel") as? String, names.contains(name),
                   button.value(forKey: "accessibilityRole") as? String == "AXButton" {
                    found[name] = button.value(forKey: "accessibilityEnabled") as? Bool
                }
                if let box = KeywordBox(button, of: "Boats") { found["Boats"] = box.isOn }
            }
            return found
        }
        func all(_ isEnabled: Bool) -> [String: Bool] {
            Dictionary(uniqueKeysWithValues: names.map { ($0, isEnabled) })
        }
        let menu = OffscreenWindow(FilterMenuItems(model: model))
        defer { menu.close() }
        #expect(menu.isButtonEnabled("Clear Filter") == true)
        let boats = try #require(model.keywordTree?.keywords(named: KeywordName("Boats")).first)
        let rowMenu = OffscreenWindow(KeywordContextMenu(model: model, keywordID: boats.id))
        defer { rowMenu.close() }
        let rowActions = ["Show Only Photos with “Boats”", "Add “Boats”"]
        await waitUntil { (try? enabled()) == all(true) }
        #expect(rowActions.map(rowMenu.isButtonEnabled) == [true, true])
        #expect(try enabled() == all(true))

        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        if isSlow { await waitUntil { model.orderProgress != nil } }
        await app.settle()
        #expect(!model.canChangePhotos)
        #expect(try enabled() == all(!isSlow))
        #expect(rowActions.map(rowMenu.isButtonEnabled) == [!isSlow, !isSlow])
        let hosted = NSHostingMenu(rootView: KeywordContextMenu(model: model, keywordID: boats.id))
        hosted.update()
        #expect(hosted.items.prefix(2).map { $0.toolTip ?? "" } == Array(repeating: isSlow ? "A folder is still opening." : "", count: 2))
        // A menu isn't in view, so it can't flicker.
        #expect(menu.isButtonEnabled("Clear Filter") == false)
        await opening.finish()
    }

    /// Without photos from before, there may be the message about the first folder.
    @Test func progressTakesThePlaceOfAnOlderMessage() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false)
        defer { browser.remove() }
        try browser.quit(progressDelay: .milliseconds(1))
        let model = browser.model
        browser.pages.setOrderReadsFail(true)
        await model.start()
        let app = await HostedApp(model)
        defer { app.close() }
        let failed = AppModel.BrowserError.loadFailed.userMessage
        #expect(try app.texts().contains(failed))

        browser.pages.setOrderReadsFail(false)
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        await waitUntil { model.orderProgress != nil }
        await app.settle()
        #expect(try app.texts().contains("Opening folder…"))
        #expect(try !app.texts().contains(failed))
        await opening.finish()
        #expect(model.openContents?.folder?.id == browser.other.id)
    }

    @Test func voiceOverSaysThatASlowFolderIsOpen() async throws {
        let browser = try await ShuffledBrowser.make(isShuffled: false, progressDelay: .milliseconds(1))
        defer { browser.remove() }
        let app = await HostedApp(browser.model)
        defer { app.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)
        let opening = try await browser.startOpening(browser.other)
        defer { opening.release() }
        await waitUntil { browser.model.orderProgress != nil }
        #expect(await announcements.said(in: app) == ["Opening folder…"])
        await opening.finish()
        #expect(await announcements.said(in: app) == ["Other is open."])
    }

    /// `LoupeZoomMotionTests` changes the setting too, one test after the other.
    @Test func progressFadesInUnlessMotionIsReduced() {
        let before = (Motion.timeScale, Motion.isReduced)
        defer { (Motion.timeScale, Motion.isReduced) = before }
        (Motion.timeScale, Motion.isReduced) = ((1, 1), { false })
        #expect(Motion.fadeIn != nil)
        Motion.isReduced = { true }
        #expect(Motion.fadeIn == nil)
    }
}
#endif
