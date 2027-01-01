// Scenarios: "What I see stays up to date" and "Sorting fails" in
// features/browsing/subfolders.feature, and features/browsing/filtered-photos-stay.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// An order replaces the one before in `OrderingSessions` as soon as it is complete. The
// window shows it only after its first page is read, and by then the user may have
// chosen something else. If that is given up too, the sessions have another order than
// the window.

private let balanced = ShuffledBrowser.balanced

extension ShuffledBrowser {
    /// Starts something that needs a new order, and returns once that is complete, but
    /// its first page isn't read yet. The returned function lets it go on and waits for it.
    ///
    /// - Parameter others: Reads that were held up before and go on as soon as this one is
    ///   held up. Only for those that this action replaces, so that nobody waits for them.
    func startUntilComplete(
        lettingGo others: [ReadGate] = [], _ action: @escaping @MainActor (AppModel) async -> Void
    ) async throws -> @MainActor () async -> Void {
        let gate = ReadGate()
        readGates.append(gate)
        pages.afterNextItemsRead { gate.pass(insteadOf: others) }
        let model = model
        let task = Task { await action(model) }
        await waitUntil { gate.didEnter }
        try #require(gate.didEnter)
        return {
            gate.release()
            await task.value
        }
    }

    /// Completes an order of Trip whose result the model doesn't get, as if it was still
    /// on its way.
    fileprivate func completeOrderUnnoticed() async throws {
        let population = Population(folderID: trip.id, includesSubfolders: model.showsSubfolders)
        _ = try await environment.shuffle.sessions.start(population, sortedBy: .dateAdded)
    }

    /// What the sort order, the settings and the switch in the window say.
    fileprivate func expectedOrder() async throws -> [Int64] {
        guard let order = model.folderSortOrder.stored else {
            return try await freshOrder(of: trip, model.shuffleSettings)
        }
        return try await sortedOrder(of: trip, order, includesSubfolders: model.showsSubfolders)
    }

    /// Trip is shown the way the window says, and a photo that arrives appears.
    fileprivate func expectTripIsUpToDate() async throws {
        #expect(model.folderContents?.folder?.id == trip.id)
        #expect(model.selectedFolderID == trip.id)
        #expect(shown == (try await expectedOrder()))
        let (count, choice) = (shown.count, model.orderChoice)
        try save(300, as: "t01 \(count).jpg", in: trip)
        await model.refreshLibrary()
        await model.orderRefreshTask?.value
        #expect(shown.count == count + 1, "the new photo is shown")
        #expect(model.orderChoice == choice, "a refresh changes nothing else")
        #expect(Set(shown) == Set(try await expectedOrder()))
    }

    /// Whether the sessions have an order of Trip, which can be millions of IDs.
    fileprivate func hasSession(includesSubfolders: Bool) async throws -> Bool {
        try await environment.shuffle.sessions.refresh(
            .afterChanges, of: Population(folderID: trip.id, includesSubfolders: includesSubfolders)) != nil
    }
}

enum GivenUpAfterCompletion: CaseIterable {
    case sortingFails, anotherOrderIsCanceled, anotherFolderIsCanceled
}

/// One after another, because an order whose page isn't read yet blocks one of Swift's
/// shared threads. Many at once would leave none for the other tests.
@MainActor
@Suite(.serialized)
struct GivenUpSessionTests {
    @Test(arguments: [false, true])
    func whatISeeStaysUpToDateIfAnotherFolderDoesNotOpen(fails: Bool) async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let model = browser.model
        let finish = try await browser.startUntilComplete { await $0.setShowsSubfolders(true) }
        let opening = try await browser.startHeld { await $0.selectFolder(browser.other.id) }
        await finish()
        if fails {
            browser.catalog.setOrderFailure(CatalogError.storageFailure)
        } else {
            await model.cancelOrder()
        }
        browser.catalog.release()
        await opening.value
        browser.catalog.setOrderFailure(nil)
        #expect(model.sortError == (fails ? .notOpened(.shuffling) : nil))
        #expect(model.showsSubfolders, "that was complete, so it is shown after all")
        #expect(model.spokenText?.text == "Showing photos in subfolders")
        try await browser.expectTripIsUpToDate()
    }

    /// In features/collections/open-a-smart-collection.feature.
    @Test func aCanceledOrderOfASmartCollectionLeavesTheSwitchForSubfolders() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let writer = try #require(browser.store.base as? any CatalogWriter)
        let id = try writer.createSmartCollection(
            named: CollectionName("Photos"), rules: RuleTree(.kind(.photo)), inFolder: nil).id
        await model.readCollections()
        await model.openCollection(id)
        let finish = try await browser.startUntilComplete { await $0.setFolderSortOrder(.captureDate) }
        let sorting = try await browser.startHeld { await $0.setFolderSortOrder(.dateAdded) }
        await finish()
        await model.cancelOrder()
        browser.catalog.release()
        await sorting.value
        #expect(model.folderSortOrder == .captureDate, "that was complete, so it is shown after all")
        #expect(model.showsSubfolders)
        #expect(browser.shown.count == 23)
    }

    /// The other folder's order was complete when I went back to the first one, and I
    /// cancel that too.
    @Test func whatISeeStaysUpToDateIfItsOwnFolderDoesNotOpenAgain() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let before = browser.shown
        let finish = try await browser.startUntilComplete { await $0.selectFolder(browser.other.id) }
        let opening = try await browser.startHeld { await $0.selectFolder(browser.trip.id) }
        await finish()
        await browser.model.cancelOrder()
        browser.catalog.release()
        await opening.value
        #expect(browser.shown == before)
        #expect(browser.model.spokenText == nil, "nothing changed")
        // Indexing asks only the sessions for new photos.
        #expect(try await browser.hasSession(includesSubfolders: false))
        try await browser.expectTripIsUpToDate()
    }

    /// The order of Trip starts again, although I didn't ask for another one. Nor is it one to choose
    /// the order that I see.
    @Test(arguments: [false, true])
    func photosThatNoLongerFitStayIfTheSameOrderStartsAgain(isChosenAgain: Bool) async throws {
        let browser = try await ShuffledBrowser(order: isChosenAgain ? .filename : .random, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        browser.comparison.wait = { _ in }
        await model.filter(labels: [nil])
        let before = browser.shown
        model.selectItem(before[4])
        await model.setSelectedItemLabel(.red)
        await browser.finishComparing()
        try #require(browser.shown == before && browser.changes == [1, 0])
        let finish = try await browser.startUntilComplete {
            if isChosenAgain {
                await $0.setFolderSortOrder(.captureDate)
            } else {
                await $0.selectFolder(browser.other.id)
            }
        }
        let orders = browser.catalog.orderReads
        let next = try await browser.startHeld {
            if isChosenAgain {
                await $0.setFolderSortOrder(.filename)
            } else {
                await $0.selectFolder(browser.trip.id)
            }
        }
        await finish()
        if !isChosenAgain { await model.cancelOrder() }
        browser.catalog.release()
        await next.value
        await model.waitForFilter()
        await browser.finishComparing()
        try #require(browser.catalog.orderReads > orders)
        #expect(browser.shown == before)
        #expect(browser.changes == [1, 0] && model.canUpdatePhotos)
        #expect(model.selection == MediaSelection(before[4]))
    }

    /// Leaves Trip in the order from before a reshuffle, while the sessions have the
    /// reshuffled order of Other. Then Trip is about to open again. The returned function
    /// cancels that, and then the order of Trip starts again.
    private func openTripAgain(
        after browser: ShuffledBrowser
    ) async throws -> @MainActor () async -> Void {
        let finishReshuffle = try await browser.startUntilComplete { await $0.reshuffleCurrentFolder() }
        let finishOther = try await browser.startUntilComplete { await $0.selectFolder(browser.other.id) }
        // Opening Other has replaced it, so nothing depends on when it ends. Three reads that
        // wait would be too many (`BlockedPoolThreads`).
        await finishReshuffle()
        let opening = try await browser.startHeld { await $0.selectFolder(browser.trip.id) }
        await finishOther()
        return {
            await browser.model.cancelOrder()
            browser.catalog.release()
            await opening.value
        }
    }

    /// The seed counts for every folder, so Trip can't have its order from before.
    @Test func anOrderThatStartsAgainWithAnotherSeedIsANewOne() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let model = browser.model
        let before = browser.shown
        let cancel = try await openTripAgain(after: browser)
        try #require(browser.shown == before)
        let changes = model.placeChanges.count
        await cancel()
        #expect(await browser.seedInUse == ShuffleSeed(rawValue: 1_000))
        #expect(try await browser.shown == browser.freshOrder(of: browser.trip, .uniform))
        try #require(browser.shown != before)
        #expect(model.spokenText?.text == "New random order")
        #expect(model.placeChanges.photosCause(since: changes) == .order, "the grid goes to the active photo")
        try await browser.expectTripIsUpToDate()
    }

    /// - Parameter byButton: With Try Again, which is about the order that is chosen already, or with a refresh.
    @Test(arguments: [false, true])
    func anOrderThatCannotStartAgainIsNotTriedAtEveryPoll(byButton: Bool) async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let model = browser.model
        let before = browser.shown
        let cancel = try await openTripAgain(after: browser)
        browser.catalog.setOrderFailure(CatalogError.storageFailure)
        await cancel()
        #expect(model.sortError == .notChanged(.shuffling))
        #expect(browser.shown == before)

        let requests = model.lastOrderRequest
        browser.addLateFolder()
        let job = Task { await model.indexFolders([browser.trip.id], again: true) }
        await waitUntil { model.isIndexing }
        let loads = model.loadGeneration
        await waitUntil { model.loadGeneration > loads + 10 }
        browser.lateGate.open()
        await job.value
        #expect(model.lastOrderRequest == requests, "polling starts no order")
        #expect(model.sortError == .notChanged(.shuffling), "the message stays")

        // Only I do.
        browser.catalog.setOrderFailure(nil)
        if byButton {
            #expect(model.orderToTryAgain?.choice == model.orderChoice)
            await model.tryOrderAgain()
            #expect(model.lastOrderRequest == requests + 1)
        } else {
            await model.refreshLibrary()
        }
        #expect(model.sortError == nil)
        try await browser.expectTripIsUpToDate()
    }

    /// A shuffle is complete, and what I choose instead fails. So I see that shuffle.
    @Test(arguments: [FolderSortOrder.filename, .random])
    func theMessageDoesNotSayThatNothingChangedIfAnotherOrderAppears(order: FolderSortOrder) async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let model = browser.model
        let finish = try await browser.startUntilComplete {
            await $0.applyShuffleSettings(ShuffleSettingsChange(settings: balanced, seed: .kept))
        }
        if order == .filename {
            browser.pages.setItemReadsFail(true)
            await model.setFolderSortOrder(.filename)
            browser.pages.setItemReadsFail(false)
        } else {
            browser.catalog.setOrderFailure(CatalogError.storageFailure)
            await model.reshuffleCurrentFolder()
            browser.catalog.setOrderFailure(nil)
        }
        await finish()
        #expect(model.shuffleSettings == balanced)
        #expect(model.showsSubfolders)
        #expect(model.spokenText?.text == "New random order, with photos in subfolders")
        let message = try #require(model.sortError?.userMessage)
        #expect(!message.contains("nothing changed"))
        #expect(!message.contains("didn't change"))
        try await browser.expectTripIsUpToDate()
    }

    /// I see the order by filename all the time, so that is what choosing it again has to
    /// give, and not the order that was complete in between.
    @Test func choosingTheOrderThatISeeKeepsItAndItsPhotosUpToDate() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let before = browser.shown
        let finish = try await browser.startUntilComplete { await $0.setFolderSortOrder(.captureDate) }
        let next = try await browser.startHeld { await $0.setFolderSortOrder(.dateAdded) }
        await finish()
        let back = Task { await model.setFolderSortOrder(.filename) }
        await next.value
        browser.catalog.release()
        await back.value
        #expect(model.folderSortOrder == .filename)
        #expect(browser.shown == before)
        #expect(model.spokenText == nil, "nothing changed")
        try await browser.expectTripIsUpToDate()
    }

    /// The order with subfolders is complete already, and has the same seed.
    @Test func turningTheSwitchBackBeforeThePhotosAppearKeepsThoseThatISee() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let before = browser.shown
        let finish = try await browser.startUntilComplete { await $0.setShowsSubfolders(true) }
        await browser.model.setShowsSubfolders(false)
        await finish()
        #expect(!browser.model.showsSubfolders)
        #expect(browser.shown == before)
        try await browser.expectTripIsUpToDate()
    }

    /// The switch takes over the reshuffle, and so does turning it off again. So the settings
    /// are as before, but not the order.
    @Test func voiceOverSaysThatAReshuffleWentOnWithTheSettingsFromBefore() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let model = browser.model
        let before = browser.shown
        let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
        let on = Task { await model.setShowsSubfolders(true) }
        await reshuffle.value
        let off = Task { await model.setShowsSubfolders(false) }
        await on.value
        browser.catalog.release()
        await off.value
        #expect(browser.shown != before)
        #expect(browser.shown.sorted() == before.sorted())
        #expect(model.spokenText?.text == "New random order")
    }

    /// Giving up the shuffle takes a moment, and must not end what I choose meanwhile.
    @Test func aChoiceCountsAlsoIfTheOneBeforeIsStillBeingGivenUp() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let shuffle = try await browser.startHeld { await $0.setFolderSortOrder(.random) }
        let back = Task { await model.setFolderSortOrder(.filename) }
        let turning = Task { await model.setShowsSubfolders(true) }
        await back.value
        await shuffle.value
        browser.catalog.release()
        await turning.value
        #expect(model.showsSubfolders)
        try await browser.expectTripIsUpToDate()

        // The same if another order was complete just before.
        try await browser.completeOrderUnnoticed()
        let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
        let again = Task { await model.setFolderSortOrder(.filename) }
        let sorting = Task { await model.setFolderSortOrder(.captureDate) }
        await reshuffle.value
        browser.catalog.release()
        await again.value
        await sorting.value
        #expect(model.folderSortOrder == .captureDate)
        try await browser.expectTripIsUpToDate()
    }

    /// The order is complete, but the app doesn't know that yet.
    @Test func anOrderThatIsCompleteInTheMomentIGiveItUpChangesNothing() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let before = browser.shown
        try await browser.completeOrderUnnoticed()
        let reshuffle = try await browser.startHeld { await $0.reshuffleCurrentFolder() }
        let back = Task { await model.setFolderSortOrder(.filename) }
        await reshuffle.value
        browser.catalog.release()
        await back.value
        #expect(model.folderSortOrder == .filename)
        #expect(browser.shown == before)
        try await browser.expectTripIsUpToDate()
    }

    /// A refresh ends while the folder is read by filename, and brings the reshuffled order
    /// that I didn't wait for.
    @Test func aLateRefreshDoesNotReplaceTheSortOrderThatIChose() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let model = browser.model
        let finish = try await browser.startUntilComplete { await $0.reshuffleCurrentFolder() }
        browser.catalog.hold(refreshes: true)
        let refresh = Task { await model.refreshLibrary() }
        await waitUntil { browser.catalog.isHolding }
        let finishSorting = try await browser.startUntilComplete(lettingGo: browser.readGates) {
            await $0.setFolderSortOrder(.filename)
        }
        browser.catalog.release()
        await refresh.value
        await model.orderRefreshTask?.value
        await finishSorting()
        await finish()
        #expect(model.folderSortOrder == .filename)
        try await browser.expectTripIsUpToDate()
    }

    /// A shuffle is complete when I choose a sort order, and I open another folder before I
    /// see that.
    @Test func anOrderThatNothingShowsIsNotKeptWhenAnotherFolderOpens() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let finish = try await browser.startUntilComplete {
            await $0.applyShuffleSettings(ShuffleSettingsChange(settings: balanced, seed: .kept))
        }
        let finishSorting = try await browser.startUntilComplete { await $0.setFolderSortOrder(.captureDate) }
        await model.selectFolder(browser.other.id)
        await finishSorting()
        await finish()
        #expect(model.folderContents?.folder?.id == browser.other.id)
        #expect(try await !browser.hasSession(includesSubfolders: true))
    }

    /// A shuffle is complete, but gives way to something else that comes to nothing.
    @Test(arguments: GivenUpAfterCompletion.allCases)
    func anOrderThatNothingShowsIsNotKept(way: GivenUpAfterCompletion) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let before = browser.shown
        let finish = try await browser.startUntilComplete {
            await $0.applyShuffleSettings(ShuffleSettingsChange(settings: balanced, seed: .kept))
        }
        switch way {
        case .sortingFails:
            browser.pages.setItemReadsFail(true)
            await model.setFolderSortOrder(.captureDate)
            browser.pages.setItemReadsFail(false)
            await finish()
            #expect(model.sortError == .notChanged(.sorting))
        case .anotherOrderIsCanceled, .anotherFolderIsCanceled:
            let next = try await browser.startHeld {
                if way == .anotherOrderIsCanceled {
                    await $0.reshuffleCurrentFolder()
                } else {
                    await $0.selectFolder(browser.other.id)
                }
            }
            await finish()
            await model.cancelOrder()
            browser.catalog.release()
            await next.value
        }
        #expect(browser.shown == before)
        #expect(model.folderSortOrder == .filename)
        #expect(!model.showsSubfolders)
        #expect(try await !browser.hasSession(includesSubfolders: true))
        try await browser.expectTripIsUpToDate()
    }

    /// Its result can reach the window while the session closes, or after that. It has the IDs of
    /// all photos, which can be millions.
    @Test func aRefreshThatEndsAsTheOrderIsClosedDoesNotKeepIt() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let model = browser.model
        let refreshed = try #require(await browser.environment.shuffle.sessions.refresh(
            .afterChanges, of: Population(folderID: browser.trip.id)))
        // Runs until it waits for the sessions.
        let closing = Task.immediate { await model.closeOrder() }
        model.noteOrder(refreshed, readAfter: .unknown)
        await closing.value
        #expect(model.newestOrder == nil)
        model.noteOrder(refreshed, readAfter: .unknown)
        #expect(model.newestOrder == nil)

        // The next one counts.
        await model.selectFolder(browser.other.id)
        #expect(model.newestOrder != nil)
        #expect(try await browser.shown == browser.freshOrder(of: browser.other, .uniform))
    }

    /// The user can already have chosen another order by the time the window hears that the session
    /// is closed.
    @Test func closingAnOrderLeavesTheNextOneAlone() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let model = browser.model
        // Stands for the next order. Those of other sessions can be there before anything is
        // closed, so nothing depends on which answer comes first.
        let others = OrderingSessions(
            catalog: browser.catalog, seed: ShuffleSeed(rawValue: 1), makeSeed: { ShuffleSeed(rawValue: 1) })
        let population = Population(folderID: browser.trip.id)
        var next = try await others.start(population, configuration: .uniform)
        while next.revision < 10 { next = try await others.start(population, configuration: .uniform) }

        let closing = Task.immediate { await model.closeOrder() }
        model.noteOrder(next, readAfter: .unknown)
        model.shownOrderRevision = next.revision
        await closing.value
        #expect(model.newestOrder?.revision == next.revision)
        #expect(model.shownOrderRevision == next.revision)
    }
}
