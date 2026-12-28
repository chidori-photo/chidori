import Foundation
import ChidoriDomain
import ChidoriServices

/// How the user wants to see the photos of every folder and smart collection.
struct OrderChoice: Equatable {
    var sortOrder: FolderSortOrder
    /// Also there while photos are sorted, for the next shuffle.
    var shuffleSettings: ShuffleSettings
    var showsSubfolders: Bool

    /// The order of a folder on its own, which the catalog reads quickly
    /// (`GetFolderContentsPage`). Nil if an ordering session has to work the order out, as
    /// always for a smart collection.
    func plainOrder(of source: PhotoSource) -> StoredSortOrder? {
        source.folderID == nil || showsSubfolders ? nil : sortOrder.stored
    }

    var progress: OrderProgress {
        sortOrder == .random ? .shuffling : .sorting
    }

    /// The switch for subfolders is only for folders. The rules of a smart collection say
    /// themselves whether subfolders count.
    func population(of source: PhotoSource) -> Population {
        switch source {
        case .folder(let id): .folder(id, includesSubfolders: showsSubfolders)
        case .collection(let id): .collection(id)
        }
    }
}

/// Photos that the user asked for and that aren't shown yet: those of another folder or
/// smart collection, or the same ones in another order.
struct PendingOrder {
    /// Tells it apart from requests that came before and after it.
    let request: Int
    let source: PhotoSource
    let choice: OrderChoice
    /// Whether it began with a new seed, or took one over from a reshuffle.
    let hasNewSeed: Bool
    /// Whether the shuffle turned the switch for subfolders on, and not the user. If
    /// the shuffle is given up for something else, the switch isn't turned on either.
    var turnsOnSubfolders: Bool
    /// Whether this opens a folder or smart collection. Until then, the window shows another
    /// one or none.
    let isOpening: Bool
    /// What the photos take into account (`PhotoComparison`), because they are read later.
    let changeCount: Int
    /// Whether photos may have changed in the catalog since the request began, or since it
    /// last read the folder, so that what it reads is too old (`loadLibrary`).
    var isOutdated = false

    var population: Population { choice.population(of: source) }
    var plainOrder: StoredSortOrder? { choice.plainOrder(of: source) }

    var progress: OrderProgress {
        guard isOpening else {
            return choice.progress
        }
        // Finding its photos takes most of the time, in any order.
        if source.collectionID != nil {
            return .openingCollection
        }
        return plainOrder != nil ? .opening : choice.progress
    }
}

/// A result of the ordering sessions.
struct NotedOrder {
    let update: OrderingUpdate
    /// The newest moment after which its photos were read or compared.
    var moment: ReplacedItems.Moment

    var session: OrderingSession { update.session }
    var revision: Int { update.revision }
}

/// Opening a folder or a smart collection, and showing the open one in another order: shuffled
/// (decision 0019), sorted together with the photos of its subfolders (decision 0022) or of all
/// folders (decision 0023), or sorted on its own.
///
/// `OrderingSessions` works all but the last out. A folder on its own only has to be read. For
/// all of them, `showOrder` is the one way to show it, and the newest request counts. Until
/// its photos are there, the screen, the sort order, the settings and the switch stay as
/// they were, so there is nothing to undo if the user cancels or something fails. Only the
/// sidebar shows the requested folder or smart collection at once (`selectedSource`).
///
/// `AppModel+Sorting.swift` has what the user can choose.
extension AppModel {
    /// What is open or about to open. A sort order chosen now is for it.
    var openSource: PhotoSource? {
        selectedSource ?? folderContents?.source
    }

    /// What is shown now.
    var orderChoice: OrderChoice {
        OrderChoice(
            sortOrder: folderSortOrder, shuffleSettings: shuffleSettings, showsSubfolders: showsSubfolders)
    }

    /// What the user chose last, even if it isn't shown yet.
    var requestedChoice: OrderChoice {
        pendingOrder?.choice ?? orderChoice
    }

    /// Whether a change in another folder than the open one can change what the view shows:
    /// its photos or their details, or the text that says where there are some.
    var dependsOnOtherFolders: Bool {
        pendingOrder?.population.spansFolders == true
            || folderContents?.snapshot.population.spansFolders == true
            || folderContents?.allItems.isEmpty == true
    }

    /// Gives up the folder that is opening or the order that is being worked out. What was
    /// shown before stays, also the seed.
    ///
    /// The request of a session then ends with an error in `showOrder`, which cleans up.
    /// If its order was complete just before, it is shown after all.
    func cancelOrder() async {
        guard let environment else {
            return
        }
        if let pendingOrder, pendingOrder.plainOrder != nil {
            // Nothing can interrupt this read, but nobody has to wait for it. What it
            // returns is dropped, because its request doesn't count anymore.
            await end(pendingOrder, after: CancellationError(), using: environment)
        } else {
            await environment.shuffle.sessions.cancel()
        }
    }

    // MARK: - A new order

    /// Reads a folder, or starts an ordering session for a folder or smart collection, and
    /// shows it once its photos are there. A newer call replaces an older one, which then does
    /// nothing more.
    ///
    /// - Parameter turnsOnSubfolders: See `PendingOrder`.
    /// - Returns: Whether the order is shown now.
    @discardableResult
    func showOrder(
        of source: PhotoSource,
        _ choice: OrderChoice,
        seed: SeedChoice = .kept,
        turnsOnSubfolders: Bool = false
    ) async -> Bool {
        guard let environment else {
            return false
        }
        lastOrderRequest += 1
        let request = lastOrderRequest
        let replaced = pendingOrder
        let pending = PendingOrder(
            request: request, source: source, choice: choice,
            // As in `OrderingSessions`: a sorted order gives a reshuffle up.
            hasNewSeed: seed != .kept || choice.sortOrder == .random && pendingOrder?.hasNewSeed == true,
            turnsOnSubfolders: turnsOnSubfolders,
            isOpening: folderContents?.source != source,
            changeCount: collections.comparison.changeCount)
        pendingOrder = pending
        collections.comparison.stop()
        isUpdatingSort = pending.plainOrder != nil && choice != orderChoice
        sortError = nil
        if orderProgress != nil {
            // That of the request before is still shown, and may say something else. While
            // a folder opens it stays, or the photos from before would come back for a
            // moment. Sorting the open folder on its own is usually done at once, so
            // VoiceOver says nothing about that.
            orderProgress = pending.isOpening || pending.plainOrder == nil ? pending.progress : nil
        }
        let progress = Task { await showProgress(of: request) }
        // `defer` runs when the function ends, whichever way that is.
        defer { progress.cancel() }

        do {
            if case .folder(let folderID) = source, let order = pending.plainOrder {
                if replaced.map({ $0.plainOrder == nil }) == true {
                    await cancelRequest(using: environment)
                    // During the `await`, the user may have chosen something else.
                    guard pendingOrder?.request == request else {
                        return false
                    }
                }
                return try await showPlainFolder(folderID, pending, order, using: environment)
            }
            let moment = replacedItems.now
            // A task of its own isn't canceled together with the caller, such as the
            // polling of progress when a job ends. Only the user cancels an order.
            let update = try await Task {
                let sessions = environment.shuffle.sessions
                return if let order = choice.sortOrder.stored {
                    try await sessions.start(pending.population, sortedBy: order)
                } else {
                    try await sessions.start(
                        pending.population, configuration: choice.shuffleSettings.configuration, seed: seed)
                }
            }.value
            noteOrder(update, readAfter: moment)
            guard pendingOrder?.request == request else {
                return false
            }
            // Labels set from here on may be missing in the page.
            runningPageReads += 1
            defer { runningPageReads -= 1 }
            let read = await firstPage(of: update.session.snapshot, using: environment)
            guard pendingOrder?.request == request else {
                return false
            }
            do {
                showNewOrder(NotedOrder(update: update, moment: moment), page: try read.get())
            } catch {
                // The session has replaced the one before and its seed counts, so
                // the order counts anyway. Cells ask for the photos they need.
                guard let opened = known(source) else {
                    // Nothing shows this session, and it may hold millions of IDs. A
                    // view that was open starts a new one.
                    await closeOrder()
                    throw error
                }
                showNewOrder(NotedOrder(update: update, moment: moment), page: ReadPhotos(
                    opened: opened, snapshot: update.session.snapshot, items: []))
            }
            return true
        } catch {
            // Replaced by a newer request, which takes care of everything.
            guard pendingOrder?.request == request else {
                return false
            }
            await end(pending, after: error, using: environment)
            return false
        }
    }

    /// Reads the details of the first photos, and those of a folder too.
    private func firstPage(
        of snapshot: MediaIDSnapshot, using environment: AppEnvironment
    ) async -> Result<ReadPhotos, any Error> {
        let page = environment.getFolderContentsPage
        // The sidebar has the only list of them.
        let collection = snapshot.population.source.collectionID.map { id in
            Result { try collections.collection(id) ?? { throw CatalogError.smartCollectionNotFound(id) }() }
        }
        return await Task.detached(priority: .userInitiated) {
            Result {
                guard let collection else {
                    return ReadPhotos(try page.execute(showing: snapshot))
                }
                return ReadPhotos(
                    opened: .collection(try collection.get()), snapshot: snapshot,
                    items: try page.items(showing: snapshot))
            }
        }.value
    }

    /// The folder or smart collection as the sidebar has it, or nil if it is gone.
    func known(_ source: PhotoSource) -> OpenedSource? {
        switch source {
        case .folder(let id): folderList.known([id]).first.map(OpenedSource.folder)
        case .collection(let id): collections.collection(id).map(OpenedSource.collection)
        }
    }

    /// The part of `showOrder` for a sorted folder without its subfolders. The catalog has
    /// an index for that, so it needs no session.
    private func showPlainFolder(
        _ folderID: Int64, _ pending: PendingOrder, _ order: StoredSortOrder, using environment: AppEnvironment
    ) async throws -> Bool {
        // Labels set from here on may be missing in what is read.
        runningPageReads += 1
        defer { runningPageReads -= 1 }
        let page = environment.getFolderContentsPage
        // The folder as library loads found it last.
        func knownState() -> IndexState? {
            folderList.known([folderID]).first?.indexState
        }
        var contents: FolderContents
        var stateAtStart: IndexState?
        var moment: ReplacedItems.Moment
        // `repeat ... while` runs the body before checking the condition. Only two things
        // start the read over, because nothing would replace the older photos afterwards:
        // a load that was asked for new photos, and the start or end of indexing the folder.
        // While indexing runs, its polls do neither, so this ends however many photos are
        // added. The next poll brings those: it reads a folder that is being indexed again.
        repeat {
            stateAtStart = knownState()
            pendingOrder?.isOutdated = false
            moment = replacedItems.now
            contents = try await Task.detached(priority: .userInitiated) {
                try page.execute(folderID: folderID, sortOrder: order)
            }.value
            guard pendingOrder?.request == pending.request else {
                return false
            }
        } while pendingOrder?.isOutdated == true || knownState() != stateAtStart
        // Every load that was asked for photos began before this read did.
        if pendingRefresh.remove(.contents) != nil {
            clearUnavailableThumbnailStates()
        }
        sayDone(endPendingOrder(), pending, contents.folder.displayName)
        let isAnotherChoice = pending.choice != orderChoice
        if isAnotherChoice {
            use(pending.choice)
        }
        // Undo can change photos of this folder while another one is still shown.
        showFolderContents(withLabelsSetDuringLoad(ReadPhotos(contents)), readAfter: moment)
        if isAnotherChoice {
            await closeOrder()
        }
        return true
    }

    /// Ends the pending request, because it failed or was canceled.
    private func end(
        _ pending: PendingOrder, after error: any Error, using environment: AppEnvironment
    ) async {
        let shownProgress = endPendingOrder()
        // Another error has its own message.
        if let shownProgress, error is CancellationError {
            say(shownProgress.ended)
        }
        await goBack(from: pending.source, pending.choice, after: error, using: environment)
    }

    /// Lets VoiceOver say that the wait is over, if it said that there is one. If the user
    /// asked for a new order, saying that there is one replaces this.
    private func sayDone(_ progress: OrderProgress?, _ pending: PendingOrder, _ name: String) {
        if let progress {
            say(pending.isOpening ? "\(name) is open." : progress.ended)
        }
    }

    /// Shows the progress if the order takes longer than a moment. At launch, the
    /// window waits for the first folder, so it also has to open then.
    private func showProgress(of request: Int) async {
        do {
            try await Task.sleep(for: orderProgressDelay)
        } catch {
            return
        }
        guard let pendingOrder, pendingOrder.request == request else {
            return
        }
        orderProgress = pendingOrder.progress
        if case .opening = phase, let environment {
            phase = .ready(environment)
        }
    }

    /// Forgets the pending order, so that a result still on its way is dropped.
    ///
    /// - Returns: The progress that was shown, if any. VoiceOver said so then, and the
    ///   caller lets it say how that ended.
    func endPendingOrder() -> OrderProgress? {
        pendingOrder = nil
        isUpdatingSort = false
        // `defer` runs after the value to return was read.
        defer { orderProgress = nil }
        // The photos in view stay, or others were read that may be out of date already.
        compareIfNeeded()
        return orderProgress
    }

    private func showNewOrder(_ update: NotedOrder, page: ReadPhotos) {
        // A refresh may have added photos while the first page was read.
        let order = newestOrder?.session.population == update.session.population
            ? newestOrder ?? update : update
        if case .collection(let collection) = page.opened {
            collections.unopenable.remove(collection.id)
        }
        let isOutdated = pendingOrder?.isOutdated == true
        let hasNewSeed = pendingOrder?.hasNewSeed == true
        var choice = choice(of: order.session)
        if let pendingOrder {
            // Before the request ends, or the photos would be compared for older changes too. With
            // a filter, others are in view until it has answered.
            if folderContents?.source != page.opened.source || !isFiltering {
                collections.comparison.photosWereRead(after: pendingOrder.changeCount)
            }
            if case .collection = page.opened {
                // The user can have changed it in a folder right before.
                choice.showsSubfolders = pendingOrder.choice.showsSubfolders
            }
            sayDone(endPendingOrder(), pendingOrder, page.opened.name)
        }
        // It can start again after a reshuffle in another folder.
        let hasOtherSeed = folderContents?.source == page.opened.source && folderSortOrder == .random
            && shownSeed != order.session.seed
        use(choice, isReshuffled: hasNewSeed || hasOtherSeed)
        shownSeed = order.session.seed
        shownOrder = order.update
        shownOrderRevision = order.revision
        showFolderContents(
            withLabelsSetDuringLoad(ReadPhotos(
                opened: page.opened, snapshot: order.session.snapshot, items: page.items,
                hasPhotosInSubfolders: page.hasPhotosInSubfolders)),
            readAfter: order.moment)
        if isOutdated {
            folderContents?.loadedItems.markAllOutdated()
        }
    }

    /// What a session shows. The settings for shuffling stay if it is sorted, and the switch
    /// for subfolders if it is a smart collection.
    private func choice(of session: OrderingSession) -> OrderChoice {
        var choice = orderChoice
        switch session.order {
        case let .shuffled(configuration, _):
            choice.sortOrder = .random
            choice.shuffleSettings = ShuffleSettings(configuration: configuration)
        case let .sorted(order):
            choice.sortOrder = FolderSortOrder(order)
        }
        if case .folder(_, let includesSubfolders) = session.population {
            choice.showsSubfolders = includesSubfolders
        }
        return choice
    }

    /// Makes this the choice for all folders, together with the order that is shown now.
    func use(_ choice: OrderChoice, isReshuffled: Bool = false) {
        // Tells library loads that are running that they read the order from before.
        sortRevision += 1
        if choice == orderChoice, !isReshuffled {
            // The session only started again. So the photos in a filtered view stay
            // (`showRefreshedFolder`).
            filtering.sortRevision = sortRevision
        }
        var onlySwitched = orderChoice
        onlySwitched.showsSubfolders = choice.showsSubfolders
        if isReshuffled || choice != onlySwitched {
            placeChanges.expectPhotos(because: .order)
            selection.endRange()
        }
        if folderSortOrder != choice.sortOrder {
            folderSortOrder = choice.sortOrder
            sortPreferenceStore.save(choice.sortOrder)
        }
        if shuffleSettings != choice.shuffleSettings {
            shuffleSettings = choice.shuffleSettings
            shuffleSettingsStore.save(choice.shuffleSettings)
            shuffleSettingsStore.save(shuffleOptions)
        }
        if showsSubfolders != choice.showsSubfolders {
            showsSubfolders = choice.showsSubfolders
            sortPreferenceStore.save(showsSubfolders: choice.showsSubfolders)
        }
    }

    /// Returns to what was shown before, because an order was canceled or failed.
    func goBack(
        from source: PhotoSource,
        _ choice: OrderChoice,
        after error: any Error,
        using environment: AppEnvironment
    ) async {
        let isCanceled = error is CancellationError
        var isFolderGone = false
        if case CatalogError.folderNotFound = error {
            isFolderGone = true
        }
        let isPlain = choice.plainOrder(of: source) != nil
        // Then only the folder couldn't be read, and no message about its order is needed.
        let isSameChoice = isPlain && choice == orderChoice
        if folderContents?.source == source {
            if case .collection(let id) = source, !isCanceled, let problem = CollectionProblem(error, of: id) {
                // Trying again wouldn't help.
                show(problem, as: CollectionActionError.notReordered, ofCollection: id)
            } else if isSameChoice, !isCanceled {
                setBrowserError(isFolderGone ? .folderNotFound : .loadFailed, folderID: source.folderID)
            } else if !isCanceled {
                let changes = shownOrder != nil && !isShownOrderCurrent
                    && newestOrder?.session.population.source == source
                sortError = isFolderGone ? .folderNotFound
                    : changes ? .earlierChoiceShown(choice.progress) : .notChanged(choice.progress)
            }
            if await !returnToShownOrder() {
                await loadLibrary(using: environment, refreshing: .contents)
            }
            return
        }

        if case .collection(let id) = source {
            await goBack(fromCollection: id, after: error, using: environment)
            return
        }

        // The folder was about to open.
        if let previous = folderContents {
            selectedSource = previous.source
            collections.highlightOpenOne()
            if !isCanceled, !isFolderGone, !isSameChoice {
                sortError = isPlain ? .plainFolderNotOpened : .notOpened(choice.progress)
            }
        } else {
            // There is nothing to go back to, and an empty window would have no menu
            // to choose another order. The saved choice stays, for the next launch.
            if folderSortOrder == .random {
                folderSortOrder = .filename
            }
            showsSubfolders = false
            sortRevision += 1
            // If the user chose what is shown now, the load below tries it again, and says
            // so if that fails too.
            if !isCanceled, !isFolderGone, choice != orderChoice {
                sortError = isPlain ? .plainFolderInAnotherOrder : .shownAlone(choice.progress)
            }
        }
        if isFolderGone {
            setBrowserError(.folderNotFound, folderID: source.folderID)
        }
        _ = await returnToShownOrder()
        let shownSource = folderContents?.source
        let errors = browserErrorSequence
        // Whatever changed in the meantime wasn't shown.
        await loadLibrary(using: environment, refreshing: .contents)
        guard isSameChoice, !isCanceled, !isFolderGone, let shownSource,
              selectedSource == shownSource else {
            return
        }
        if browserErrorSequence == errors {
            setBrowserError(.loadFailed, folderID: source.folderID)
        } else {
            // The folder from before couldn't be read either, and the message is there
            // already. Trying again is for the one that the user asked for.
            failedFolderID = source.folderID
        }
    }

    /// The same for a smart collection that was about to open. A message names it and the
    /// reason, and its row says that something is wrong with it.
    private func goBack(
        fromCollection id: Int64, after error: any Error, using environment: AppEnvironment
    ) async {
        if let shown = folderContents {
            selectedSource = shown.source
        } else {
            // The folder that couldn't be read before. The load below tries it again, and says so if
            // that fails too.
            selectedSource = collections.folderBefore.map(PhotoSource.folder)
            browserError = nil
        }
        collections.highlightOpenOne()
        if !(error is CancellationError) {
            if let problem = CollectionProblem(error, of: id) {
                show(problem, as: CollectionActionError.notOpened, ofCollection: id)
            } else {
                showCollectionError(.couldNotBeOpened(name: collections.name(of: id), id: id))
            }
        }
        _ = await returnToShownOrder()
        // Whatever changed in the meantime wasn't shown. If no folder is selected, only a load of
        // the whole tree opens one: that from the last session, or else the root folder.
        await loadLibrary(using: environment, refreshing: selectedSource == nil ? .everything : .contents)
    }

    /// Whether the sessions still have the order that is shown, or the window shows a
    /// folder that needs none. Otherwise another one has replaced it without being shown:
    /// it was complete, but gave way to a newer request.
    var isShownOrderCurrent: Bool {
        guard let source = folderContents?.source, orderChoice.plainOrder(of: source) == nil else {
            return true
        }
        guard let shown = shownOrder?.session, let newest = newestOrder?.session else {
            return false
        }
        return newest.order == shown.order && newest.population == shown.population
    }

    /// After a request came to nothing, makes the window and the sessions agree again.
    /// Refreshes only find photos for the order that the sessions have.
    ///
    /// - Returns: False if the sessions had only an order for another folder. Then a
    ///   library load has to start one for what is shown, but not for a smart collection, whose
    ///   photos stay as they are without one. It doesn't have to if there was
    ///   none before either: otherwise an order that fails would be tried again without end.
    private func returnToShownOrder() async -> Bool {
        guard let newest = newestOrder?.session.population else {
            return true
        }
        let hadOrder = shownOrder != nil
        if hadOrder, newest.source == folderContents?.source {
            showNewestOrder()
            return true
        }
        // Nothing shows it, and it may hold millions of IDs.
        await closeOrder()
        return !hadOrder
    }

    // MARK: - Changes to the shown order

    /// Shows a folder whose photos a library load found to be new or changed. The
    /// load doesn't know the order, because that comes from the session. If it didn't look into
    /// the subfolders, `hasPhotosInSubfolders` is nil, and what is shown about them stays.
    func showFolderInSession(
        _ loaded: Folder, hasPhotosInSubfolders: Bool?, refreshing refresh: BrowserRefresh
    ) async {
        let folder = withLabelSetDuringLoad(loaded)
        let source = PhotoSource.folder(folder.id)
        let isShown = folderContents?.source == source
        var refresh = refresh
        if let environment, let shown = folderContents?.folder, isShown,
           orderChoice.plainOrder(of: source) != nil {
            // The folder opened while the load was running, and needs no session. Its photos
            // were read after the load began (`showPlainFolder`), unless indexing has started
            // or ended since.
            guard shown.indexState == folder.indexState else {
                await loadLibrary(using: environment, refreshing: .contents)
                return
            }
            refresh.remove(.contents)
        }
        // If the folder is shown without a session, its order couldn't start again. Polling
        // doesn't try that once more, because it would fail several times per second.
        guard let contents = folderContents, let shown = contents.folder, isShown,
              shownOrder != nil || !refresh.contains(.contents) else {
            if pendingOrder?.source == source {
                if refresh.contains(.contents) {
                    await refreshOrderAfterChanges()?.value
                }
            } else {
                let (seed, wasRandom) = (shownSeed, isShown && folderSortOrder == .random)
                let isOrderShown = await showOrder(
                    of: source, requestedChoice,
                    turnsOnSubfolders: pendingOrder?.turnsOnSubfolders == true)
                if isOrderShown, wasRandom, shownSeed != seed {
                    say(FolderSortText.changed(from: orderChoice, to: orderChoice, isReshuffled: true))
                }
            }
            return
        }
        // With a new spelling of its path, the folder's items have new paths too.
        if refresh.contains(.contents) || !folder.path.hasSameDisplaySpelling(as: shown.path) {
            showFolderContents(
                ReadPhotos(
                    opened: .folder(folder), snapshot: contents.allItems, items: [],
                    hasPhotosInSubfolders: hasPhotosInSubfolders),
                readAfter: nil)
            if refresh.contains(.contents) {
                clearUnavailableThumbnailStates()
            }
            let request = filtering.request
            await refreshOrderAfterChanges()?.value
            if filtering.request == request {
                // The order is the same, but other photos may fit the filter.
                filterAgain()
            }
        } else if folder != shown
            || ![nil, contents.hasPhotosInSubfolders].contains(hasPhotosInSubfolders) {
            folderContents = contents.with(folder, hasPhotosInSubfolders: hasPhotosInSubfolders)
            // The job may go on for hours with other folders. With subfolders
            // included, only its end tells that no more photos come.
            if isIndexing, !contents.snapshot.population.includesSubfolders,
               shown.indexState != .indexed, folder.indexState == .indexed {
                refreshOrder(.indexingEnded)
            }
        }
    }

    /// The view that the ordering sessions keep up to date, or will.
    private var populationInSession: Population? {
        if let pendingOrder, pendingOrder.plainOrder == nil {
            return pendingOrder.population
        }
        return shownOrder?.session.population
    }

    /// Finds what a rescan or anything else changed in the open view.
    @discardableResult
    func refreshOrderAfterChanges() -> Task<Void, Never>? {
        // During a job, the end of it compares everything. If balancing at the end
        // failed, this is the next chance for it.
        let needsBalancing = shownOrder?.session.needsBalancing == true
        return refreshOrder(isIndexing ? .whileIndexing : needsBalancing ? .indexingEnded : .afterChanges)
    }

    /// Brings the order of the session up to date, one refresh after the other. Does
    /// nothing for a sorted folder on its own.
    ///
    /// It doesn't wait, because a refresh waits for an order that is still being
    /// worked out. Progress has to go on meanwhile. Callers that need the result can
    /// wait for the returned task.
    @discardableResult
    func refreshOrder(_ reason: OrderingRefresh) -> Task<Void, Never>? {
        guard populationInSession != nil else {
            return nil
        }
        // Progress is polled several times per second, so many of the same kind
        // would pile up during a slow first order.
        if queuedOrderRefreshes.last != reason {
            queuedOrderRefreshes.append(reason)
        }
        if let orderRefreshTask {
            return orderRefreshTask
        }
        let task = Task {
            while !queuedOrderRefreshes.isEmpty {
                await runOrderRefresh(queuedOrderRefreshes.removeFirst())
            }
            orderRefreshTask = nil
        }
        orderRefreshTask = task
        return task
    }

    private func runOrderRefresh(_ reason: OrderingRefresh) async {
        guard let environment,
              let population = populationInSession else {
            return
        }
        let moment = replacedItems.now
        do {
            // Nil if another view has replaced this one in the meantime.
            if let update = try await environment.shuffle.sessions.refresh(reason, of: population) {
                noteOrder(update, readAfter: moment)
                showNewestOrder()
            }
        } catch {
            // Only the shown view has a place for the message.
            if folderContents?.snapshot.population == population {
                setBrowserError(.loadFailed, folderID: population.source.folderID)
            }
        }
    }

    /// Remembers the newest result, whichever call it came from. Two results can
    /// reach the main actor in the wrong order. The sessions read one after the other, so the one
    /// with the higher revision was read later. One from before `closeOrder` doesn't count anymore.
    ///
    /// - Parameter moment: `ReplacedItems.now` from before it was asked for.
    func noteOrder(_ update: OrderingUpdate, readAfter moment: ReplacedItems.Moment) {
        let revision = max(newestOrder?.revision ?? 0, shownOrderRevision)
        let moment = update.hasReadAll ? moment : .unknown
        if update.revision >= revision {
            let newestMoment = max(moment, newestOrder?.moment ?? moment)
            newestOrder = NotedOrder(update: update, moment: newestMoment)
        }
    }

    /// Shows the newest result of the session, unless a new order is about to come or
    /// it has been overtaken.
    ///
    /// It can be another order than the one shown: one that was complete, but gave way to
    /// a request that the user then canceled. The session has replaced the one before, so
    /// only this one is still kept up to date.
    func showNewestOrder() {
        guard pendingOrder == nil, shownOrder != nil, let newestOrder, let contents = folderContents,
              contents.source == newestOrder.session.population.source else {
            return
        }
        guard newestOrder.revision > shownOrderRevision else {
            // It is the one that is shown, but also what a check reported since is known now.
            replacedItems.orderWasRead(contents.allItems.itemIDs, after: newestOrder.moment)
            return
        }
        if newestOrder.session.order != shownOrder?.session.order
            || newestOrder.session.population != contents.allItems.population {
            let (before, new) = (orderChoice, choice(of: newestOrder.session))
            use(new, isReshuffled: true)
            say(FolderSortText.changed(
                from: before, to: new, isReshuffled: newestOrder.session.seed != shownOrder?.session.seed))
        }
        if !isFiltering {
            collections.comparison.forgetChanges()
        }
        shownSeed = newestOrder.session.seed
        shownOrder = newestOrder.update
        shownOrderRevision = newestOrder.revision
        showFolderContents(
            ReadPhotos(
                opened: contents.opened, snapshot: newestOrder.session.snapshot, items: [],
                hasPhotosInSubfolders: contents.hasPhotosInSubfolders),
            readAfter: newestOrder.moment)
    }

    /// Ends the session, because nothing shows its order.
    func closeOrder() async {
        shownOrder = nil
        newestOrder = nil
        guard let revision = await environment?.shuffle.sessions.close() else {
            return
        }
        // Results that are still on their way have a lower revision than this one. During the
        // `await`, one of them can have come, or one of a newer request, which counts.
        shownOrderRevision = max(shownOrderRevision, revision)
        if let newest = newestOrder, newest.revision < revision {
            newestOrder = nil
        }
    }
}

private extension FolderSortOrder {
    init(_ stored: StoredSortOrder) {
        self = switch stored {
        case .filename: .filename
        case .captureDate: .captureDate
        case .dateModified: .dateModified
        case .dateAdded: .dateAdded
        }
    }
}
