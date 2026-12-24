import Foundation
import ChidoriDomain
import ChidoriServices

/// A random order that is being worked out and isn't shown yet.
struct PendingOrder {
    /// Tells it apart from requests that came before and after it.
    let request: Int
    let folderID: Int64
    let settings: ShuffleSettings
    /// Whether photos may have changed in the catalog since the request began, so
    /// that the details it reads are too old.
    var isOutdated = false

    var population: Population {
        Population(folderID: folderID, includesSubfolders: settings.includesSubfolders)
    }
}

/// What is said about an order that takes longer than a moment.
enum OrderProgress: Equatable {
    case shuffling, sorting
}

/// Showing the open folder in random order (decision 0019).
///
/// `OrderingSessions` works the orders out and decides which request counts. The
/// model asks for them and shows the newest result. Until that is there, the
/// screen, the sort order and the settings stay as they were, so there is nothing
/// to undo if the user cancels or something fails.
extension AppModel {
    /// The folder that is open or about to open.
    var openFolderID: Int64? {
        selectedFolderID ?? folderContents?.folder.id
    }

    /// The shuffle settings that the user chose last, even if their order isn't
    /// there yet.
    var requestedShuffleSettings: ShuffleSettings {
        pendingOrder?.settings ?? shuffleSettings
    }

    /// The sort order that the user chose last, even if it isn't shown yet.
    var requestedSortOrder: FolderSortOrder {
        pendingOrder == nil ? folderSortOrder : .random
    }

    /// Whether the open view shows photos of subfolders, or is about to.
    var includesSubfolders: Bool {
        pendingOrder?.settings.includesSubfolders == true
            || folderContents?.snapshot.population.includesSubfolders == true
    }

    // MARK: - What the user does

    /// Shuffles the open folder with these settings and keeps them for all folders, and
    /// so a new seed.
    func applyShuffleSettings(_ change: ShuffleSettingsChange) async {
        let requestedSeed = await environment?.shuffle.sessions.requestedSeed
        let keepsSeed = change.seed == .kept || change.seed == requestedSeed.map(SeedChoice.given)
        // After the `await`, because the user may do something else during it.
        guard !isUpdatingSort else {
            return
        }
        guard let environment, let openFolderID else {
            // There is no order that has to be complete first.
            if case let .given(seed) = change.seed {
                await environment?.shuffle.sessions.use(seed)
            }
            useRandomOrder(with: change.settings)
            sortError = nil
            return
        }
        guard requestedSortOrder != .random
                || requestedShuffleSettings != change.settings
                || !keepsSeed else {
            sortError = nil
            return
        }
        if await showRandomOrder(of: openFolderID, settings: change.settings, seed: change.seed) {
            say(FolderSortText.changed(to: .random))
        }
    }

    /// Gives the app a new seed and shows the open folder in random order. The others
    /// follow when they are opened.
    func reshuffleCurrentFolder() async {
        guard !isUpdatingSort, let openFolderID else {
            return
        }
        if await showRandomOrder(of: openFolderID, settings: requestedShuffleSettings, seed: .new) {
            say(FolderSortText.changed(to: .random))
        }
    }

    /// Set while an order has been worked out for longer than a moment.
    var orderProgress: OrderProgress? {
        showsShuffleProgress ? .shuffling : nil
    }

    func cancelOrder() async {
        await cancelShuffle()
    }

    /// Gives up the random order that is being worked out. What was shown before
    /// stays, with its seed.
    ///
    /// The request then ends with an error in `showRandomOrder`, which cleans up.
    /// If its order was complete just before, it is shown after all.
    func cancelShuffle() async {
        await environment?.shuffle.sessions.cancel()
    }

    /// A random seed for the shuffle settings. It counts once it is applied.
    func makeShuffleSeed() -> ShuffleSeed {
        environment?.shuffle.makeSeed() ?? ShuffleSeed(rawValue: .random(in: 0 ... .max))
    }

    func saveShufflePresets(_ presets: ShufflePresets) {
        shufflePresets = presets
        shuffleSettingsStore.save(presets)
    }

    /// What the shuffle settings start with: the settings and the seed chosen last, even if
    /// their order isn't there yet. Nil if no folder is open.
    func makeShuffleSettingsDraft() async -> ShuffleSettingsDraft? {
        guard let environment, openFolderID != nil else {
            return nil
        }
        let seed = await environment.shuffle.sessions.requestedSeed
        return ShuffleSettingsDraft(settings: requestedShuffleSettings, seed: seed)
    }

    // MARK: - A new order

    /// Starts an ordering session for a folder and shows it once its order is
    /// complete. A newer call replaces an older one, which then does nothing more.
    ///
    /// - Returns: Whether the order is shown now.
    @discardableResult
    func showRandomOrder(
        of folderID: Int64,
        settings: ShuffleSettings,
        seed: SeedChoice = .kept
    ) async -> Bool {
        guard let environment else {
            return false
        }
        lastOrderRequest += 1
        let request = lastOrderRequest
        let pending = PendingOrder(request: request, folderID: folderID, settings: settings)
        pendingOrder = pending
        sortError = nil
        let progress = Task { await showShuffleProgress(of: request) }
        // `defer` runs when the function ends, whichever way that is.
        defer { progress.cancel() }

        do {
            // A task of its own isn't canceled together with the caller, such as the
            // polling of progress when a job ends. Only the user cancels an order.
            let update = try await Task {
                try await environment.shuffle.sessions.start(
                    pending.population, configuration: settings.configuration, seed: seed)
            }.value
            noteOrder(update)
            guard pendingOrder?.request == request else {
                return false
            }
            // Labels set from here on may be missing in the page.
            runningPageReads += 1
            defer { runningPageReads -= 1 }
            let page = environment.getFolderContentsPage
            let read = await Task.detached(priority: .userInitiated) {
                Result { try page.execute(showing: update.session.snapshot) }
            }.value
            guard pendingOrder?.request == request else {
                return false
            }
            switch read {
            case .success(let contents):
                showNewOrder(update, page: contents)
            case .failure(let error):
                // The session has replaced the one before and its seed is saved, so
                // the order counts anyway. Cells ask for the photos they need.
                guard let folder = folderRows.first(where: { $0.folder.id == folderID })?.folder else {
                    // Nothing shows this session, and it may hold millions of IDs. A
                    // view that was open starts a new one.
                    await closeRandomOrder()
                    throw error
                }
                showNewOrder(update, page: FolderContents(
                    folder: folder, snapshot: update.session.snapshot, items: []))
            }
            return true
        } catch {
            // Replaced by a newer request, which takes care of everything.
            guard pendingOrder?.request == request else {
                return false
            }
            let hadProgress = endPendingOrder()
            // Another error has its own message.
            if hadProgress, error is CancellationError {
                say(ShuffleText.progressEnded)
            }
            await goBack(from: folderID, after: error, using: environment)
            return false
        }
    }

    /// Shows the progress if the order takes longer than a moment. At launch, the
    /// window waits for the first folder, so it also has to open then.
    private func showShuffleProgress(of request: Int) async {
        do {
            try await Task.sleep(for: shuffleProgressDelay)
        } catch {
            return
        }
        guard pendingOrder?.request == request else {
            return
        }
        showsShuffleProgress = true
        if case .opening = phase, let environment {
            phase = .ready(environment)
        }
    }

    /// Forgets the pending order, so that a result still on its way is dropped.
    ///
    /// - Returns: Whether its progress was shown. VoiceOver said so then, and the caller
    ///   lets it say how that ended.
    func endPendingOrder() -> Bool {
        pendingOrder = nil
        // `defer` runs after the value to return was read.
        defer { showsShuffleProgress = false }
        return showsShuffleProgress
    }

    private func showNewOrder(_ update: OrderingUpdate, page: FolderContents) {
        // A refresh may have added photos while the first page was read.
        let order = newestOrder?.session.population == update.session.population
            ? newestOrder ?? update : update
        let isOutdated = pendingOrder?.isOutdated == true
        if endPendingOrder() {
            // If the user asked for a new order, saying that there is one replaces this.
            say(ShuffleText.progressEnded)
        }
        if case let .shuffled(configuration, _) = order.session.order {
            useRandomOrder(with: ShuffleSettings(
                configuration: configuration,
                includesSubfolders: order.session.population.includesSubfolders))
        }
        // Tells the grid to scroll to the selection, and library loads that are
        // running that they read the order from before.
        sortRevision += 1
        shownOrder = order
        shownOrderRevision = order.revision
        selection.endRange()
        showFolderContents(withLabelsSetDuringLoad(FolderContents(
            folder: page.folder, snapshot: order.session.snapshot, items: page.items)))
        if isOutdated {
            folderContents?.loadedItems.markAllOutdated()
        }
    }

    /// Makes random order with these settings the choice for all folders.
    private func useRandomOrder(with settings: ShuffleSettings) {
        if folderSortOrder != .random {
            folderSortOrder = .random
            sortPreferenceStore.save(.random)
        }
        if shuffleSettings != settings {
            shuffleSettings = settings
            shuffleSettingsStore.save(settings)
        }
    }

    /// Returns to what was shown before, because an order was canceled or failed.
    private func goBack(
        from folderID: Int64,
        after error: any Error,
        using environment: AppEnvironment
    ) async {
        let isCanceled = error is CancellationError
        var isFolderGone = false
        if case CatalogError.folderNotFound = error {
            isFolderGone = true
        }
        if folderContents?.folder.id == folderID {
            if !isCanceled {
                sortError = isFolderGone ? .folderNotFound : .notShuffled
            }
            // A refresh may have ended while the order was pending.
            showNewestOrder()
            return
        }

        // The folder was about to open.
        if isFolderGone {
            setBrowserError(.folderNotFound, folderID: folderID)
        } else if !isCanceled {
            sortError = folderContents == nil ? .shownByFilename : .folderNotShuffled
        }
        if let previous = folderContents {
            selectedFolderID = previous.folder.id
        } else {
            // There is nothing to go back to, and an empty window would have no menu
            // to choose another order. The saved choice stays, for the next launch.
            folderSortOrder = .filename
            sortRevision += 1
        }
        // Whatever changed in the meantime wasn't shown.
        await loadLibrary(using: environment, refreshing: .contents)
    }

    // MARK: - Changes to the shown order

    /// Shows a folder whose photos a library load found to be new or changed. The
    /// load doesn't know the order, because that comes from the session.
    func showShuffledFolder(_ loaded: Folder, refreshing refresh: BrowserRefresh) async {
        let folder = withLabelSetDuringLoad(loaded)
        guard shownOrder != nil, let contents = folderContents, contents.folder.id == folder.id else {
            if pendingOrder?.folderID == folder.id {
                if refresh.contains(.contents) {
                    await refreshOrderAfterChanges()?.value
                }
            } else {
                await showRandomOrder(of: folder.id, settings: requestedShuffleSettings)
            }
            return
        }
        // With a new spelling of its path, the folder's items have new paths too.
        if refresh.contains(.contents) || !folder.path.hasSameDisplaySpelling(as: contents.folder.path) {
            showFolderContents(FolderContents(
                folder: folder, snapshot: contents.allItems, items: []))
            if refresh.contains(.contents) {
                clearUnavailableThumbnailStates()
            }
            await refreshOrderAfterChanges()?.value
        } else if folder != contents.folder {
            folderContents = contents.with(folder)
            // The job may go on for hours with other folders. With subfolders
            // included, only its end tells that no more photos come.
            if isIndexing, !contents.snapshot.population.includesSubfolders,
               contents.folder.indexState != .indexed, folder.indexState == .indexed {
                refreshOrder(.indexingEnded)
            }
        }
    }

    /// Finds what a rescan or anything else changed in the open view.
    @discardableResult
    func refreshOrderAfterChanges() -> Task<Void, Never>? {
        pendingOrder?.isOutdated = true
        // During a job, the end of it compares everything. If balancing at the end
        // failed, this is the next chance for it.
        let needsBalancing = shownOrder?.session.needsBalancing == true
        return refreshOrder(isIndexing ? .whileIndexing : needsBalancing ? .indexingEnded : .afterChanges)
    }

    /// Brings the random order up to date, one refresh after the other. Does nothing
    /// for other sort orders.
    ///
    /// It doesn't wait, because a refresh waits for an order that is still being
    /// worked out. Progress has to go on meanwhile. Callers that need the result can
    /// wait for the returned task.
    @discardableResult
    func refreshOrder(_ reason: OrderingRefresh) -> Task<Void, Never>? {
        guard pendingOrder != nil || shownOrder != nil else {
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
              let population = pendingOrder?.population ?? shownOrder?.session.population else {
            return
        }
        do {
            // Nil if another view has replaced this one in the meantime.
            if let update = try await environment.shuffle.sessions.refresh(reason, of: population) {
                noteOrder(update)
                showNewestOrder()
            }
        } catch {
            // Only the shown view has a place for the message.
            if folderContents?.snapshot.population == population {
                setBrowserError(.loadFailed, folderID: population.folderID)
            }
        }
    }

    /// Remembers the newest result, whichever call it came from. Two results can
    /// reach the main actor in the wrong order.
    func noteOrder(_ update: OrderingUpdate) {
        if update.revision > newestOrder?.revision ?? 0 {
            newestOrder = update
        }
    }

    /// Shows the newest result of a refresh, unless a new order is about to come or
    /// it has been overtaken.
    func showNewestOrder() {
        guard pendingOrder == nil, shownOrder != nil,
              let newestOrder, newestOrder.revision > shownOrderRevision,
              let contents = folderContents,
              contents.snapshot.population == newestOrder.session.population else {
            return
        }
        shownOrder = newestOrder
        shownOrderRevision = newestOrder.revision
        showFolderContents(FolderContents(
            folder: contents.folder, snapshot: newestOrder.session.snapshot, items: []))
    }

    /// Ends the session, because nothing shows its order.
    func closeRandomOrder() async {
        shownOrder = nil
        newestOrder = nil
        // Results that are still on their way have a lower revision than this one.
        if let revision = await environment?.shuffle.sessions.close() {
            shownOrderRevision = revision
        }
    }
}
