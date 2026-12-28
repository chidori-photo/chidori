import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Library refresh and folder browser state updates for `AppModel`.
extension AppModel {
    /// Reloads the snapshot and browser, for example after the user remounts
    /// a volume. Preserves the selected folder when it still exists.
    /// - Parameter isVolumeCheck: Whether the user asks if the volume is there, so that
    ///   VoiceOver answers even if nothing has changed.
    func refreshLibrary(isVolumeCheck: Bool = false) async {
        guard let environment else {
            return
        }
        unavailableItemIDs.removeAll()
        labelError = nil
        folderLabelError = nil
        ratingError = nil
        keywordError = nil
        endKeywordNoticeUnlessAboutMany()
        undoReport = nil
        sortError = nil
        mediaActionRevision += 1
        mediaActionError = nil
        await loadLibrary(
            using: environment,
            refreshing: .everything,
            clearBrowserError: true,
            isVolumeCheck: isVolumeCheck
        )
    }

    /// Looks whether the volume is there again.
    func checkVolume() async {
        await refreshLibrary(isVolumeCheck: true)
    }

    /// Remembers whether the volume is there, and lets VoiceOver say it if that is news
    /// or the answer to a check.
    ///
    /// Every way of noticing that the volume is back comes through here. What it kept from
    /// loading still waits for a connection check (`recoverOnce`).
    private func noteVolume(_ availability: VolumeAvailability?, isAnswer: Bool) {
        guard let availability else {
            return
        }
        // When chidori opens, a volume that is there isn't news.
        let isNews = availability != volumeAvailability
            && !(volumeAvailability == nil && availability == .available)
        volumeAvailability = availability
        if isNews, availability == .available {
            noteVolumeIsBack()
        }
        if isNews || isAnswer {
            volumeNewsSequence += 1
        }
    }

    /// - Parameter folderID: The folder that couldn't be opened or loaded.
    func setBrowserError(_ error: BrowserError, folderID: Int64?) {
        failedFolderID = folderID
        browserError = error
        browserErrorSequence += 1
    }

    /// Opens the folder again that couldn't be loaded.
    func loadFailedFolderAgain() async {
        if let failedFolderID {
            await selectFolder(failedFolderID)
        } else {
            await refreshLibrary()
        }
    }

    /// Opens a folder. The folder tree shows it as selected at once, and the window goes on
    /// showing the photos from before until those of this one are there (`showOrder`).
    ///
    /// The newest call counts. If it fails or is canceled, the folder from before is
    /// selected again.
    /// - Parameter selection: All folders that are selected in the tree then, or nil
    ///   for only this one.
    /// - Parameter seen: A photo to select there, as the user saw it, unless it is gone from the
    ///   folder or its item stands for another one by then.
    func selectFolder(
        _ folderID: Int64, among selection: [Int64]? = nil, activating seen: MediaItem? = nil
    ) async {
        guard let environment else {
            return
        }
        beginOpening()
        selectedFolderIDs = selection ?? [folderID]
        selectedSource = .folder(folderID)
        collections.highlighted = nil
        let turnsOnSubfolders = pendingOrder?.turnsOnSubfolders == true
        if await showOrder(of: .folder(folderID), requestedChoice, turnsOnSubfolders: turnsOnSubfolders) {
            // Before the check of the folder, which can wait for the NAS.
            if let seen, shows(seen.id, as: seen) {
                // Until it is read, what the user saw stands in for it. `showReadItems` then
                // notices if it is another photo.
                openContents?.loadedItems.insertUntilRead(seen)
                selectItem(seen.id)
            }
            await finishOpening(using: environment)
        }
    }

    /// What was said about the photos from before no longer matters, and what still runs for
    /// them doesn't count.
    func beginOpening() {
        selectionGeneration += 1
        labelError = nil
        folderLabelError = nil
        ratingError = nil
        keywordError = nil
        endKeywordNoticeUnlessAboutMany()
        undoReport = nil
        sortError = nil
        collections.error = nil
        mediaActionRevision += 1
        mediaActionError = nil
    }

    /// Brings a folder up to date that has just opened. A smart collection can have photos of
    /// thousands of folders, so none is checked for it.
    func finishOpening(using environment: AppEnvironment) async {
        browserError = nil
        // At launch, this may be the first folder that could be read.
        await finishLaunch(using: environment)
        if checkedSelectionGeneration != selectionGeneration,
           let folder = folderContents?.folder, canCheckWhenOpened(folder) {
            checkedSelectionGeneration = selectionGeneration
            await rescanFolderOnOpen(folder.id, using: environment)
        }
        recordBrowserStateChange()
    }

    /// Takes over the folders selected in the tree, from top to bottom.
    ///
    /// The grid shows only one of them. The open folder stays open as long as it
    /// is selected, so adding others to the selection never moves the photos
    /// away. Otherwise the topmost one opens.
    func selectFolders(_ folderIDs: [Int64]) async {
        guard let first = folderIDs.first else {
            return
        }
        if let selectedFolderID, folderIDs.contains(selectedFolderID) {
            selectedFolderIDs = folderIDs
        } else {
            await selectFolder(first, among: folderIDs)
        }
    }

    /// Reloads the library snapshot plus the parts of the browser in `refresh`.
    ///
    /// Parts that aren't requested still reload when the snapshot shows they
    /// changed; see `LibraryWorkspaceLoader.load`. A result is dropped when a
    /// newer load started, its contents are dropped when the user opened
    /// another folder, and a changed sort order or folder label starts the load
    /// over. Color labels set on photos while it was reading are kept.
    ///
    /// A progress poll doesn't reload a changed folder list more often than every
    /// `folderListInterval`.
    ///
    /// `start` passes the state saved by the last session as `savedState` so
    /// the same load selects its folder. The returned value says whether that
    /// folder was found; it is `.unknown` when the load failed or was dropped.
    /// `@discardableResult` lets every other caller ignore it.
    ///
    /// If that folder couldn't be read, later loads look for it too, as long as no
    /// folder is selected (`finishLaunch`).
    @discardableResult
    func loadLibrary(
        using environment: AppEnvironment,
        refreshing refresh: BrowserRefresh = [],
        clearBrowserError: Bool = false,
        restoring savedState: PersistedBrowserState? = nil,
        isProgressPoll: Bool = false,
        isVolumeCheck: Bool = false
    ) async -> LibraryWorkspaceLoader.SavedFolderMatch {
        loadGeneration += 1
        let generation = loadGeneration
        let savedState = savedState ?? (selectedSource == nil ? unfinishedLaunch?.savedState : nil)
        let savedFolder = await runLoad(
            generation, using: environment, refreshing: refresh, clearBrowserError: clearBrowserError,
            restoring: savedState, isProgressPoll: isProgressPoll, isVolumeCheck: isVolumeCheck)
        if generation == loadGeneration {
            endedLoadGeneration = generation
            await showFoundVolume()
            // At launch, this may be what the place from the last session waited for.
            await finishLaunch(using: environment)
            updatePhotoCounts()
        }
        return savedFolder
    }

    /// The part of `loadLibrary` that reads and shows. A newer load has another `generation`.
    private func runLoad(
        _ generation: Int,
        using environment: AppEnvironment,
        refreshing refresh: BrowserRefresh,
        clearBrowserError: Bool,
        restoring savedState: PersistedBrowserState?,
        isProgressPoll: Bool,
        isVolumeCheck: Bool
    ) async -> LibraryWorkspaceLoader.SavedFolderMatch {
        if refresh.contains(.contents) {
            // What changed is in the catalog by now. A request that is reading the folder may
            // have missed it. One that starts later finds it, however long this load takes.
            pendingOrder?.isOutdated = true
        }
        // A load that this one replaces may not have shown its part yet.
        pendingRefresh.formUnion(refresh)
        let refresh = pendingRefresh
        // Labels set until now are in the catalog, so this load reads them.
        if runningPageReads == 0 {
            labelsSetDuringLoad.removeAll()
            ratingsSetDuringLoad.removeAll()
            keywordsChangedDuringLoad.forgetAll()
            foldersLabeledDuringLoad.removeAll()
        }
        let preferredSelection = selectedSource
        let selectionGenerationAtStart = selectionGeneration
        let previousList = folderList
        let listSnapshot = folderListSnapshot
        let postponesList = isProgressPoll
            && ContinuousClock.now - folderListReadAt < folderListInterval
        // Before anything is read. A folder that is done by then isn't `indexing` in the
        // list anymore. Later, the next folder could be in here and this one still wait.
        let reading = environment.indexer.progress?.readingFolderIDs ?? []
        let previousContents = folderContents
        // While a folder opens whose order takes a while, what is shown is another folder.
        let choice = folderContents?.source == selectedSource ? orderChoice : requestedChoice
        // Its own request reads its photos, and again if they change (`showPlainFolder`).
        // For a smart collection, the load reads no photos.
        let plainOrder = pendingOrder?.isOpening == true || choice.showsSubfolders ? nil : choice.sortOrder.stored
        let sortRevisionAtStart = sortRevision
        let moment = replacedItems.now
        do {
            let workspace = try await Task.detached(priority: .userInitiated) {
                try await LibraryWorkspaceLoader.load(
                    using: environment,
                    preferredSelection: preferredSelection,
                    previousFolderList: previousList,
                    folderListSnapshot: listSnapshot,
                    postponingFolderList: postponesList,
                    previousContents: previousContents,
                    plainOrder: plainOrder,
                    refreshing: refresh,
                    restoring: savedState
                )
            }.value
            guard generation == loadGeneration else {
                return .unknown
            }
            guard sortRevision == sortRevisionAtStart,
                  workspace.folderList == nil || folderList === previousList else {
                // The items are in an order the user just changed, or the folder
                // list may lack a label the user just set. Load again instead of
                // dropping the result: a later rescan finds nothing new, so it
                // wouldn't bring back what this refresh had to show.
                // `pendingRefresh` still has what is left to refresh.
                return await loadLibrary(
                    using: environment,
                    clearBrowserError: clearBrowserError,
                    restoring: savedState,
                    isProgressPoll: isProgressPoll,
                    isVolumeCheck: isVolumeCheck
                )
            }
            if workspace.snapshot.volumeStatus?.availability == .available {
                // `.volumeDisconnected` stays: it explains why indexing or a check
                // stopped, which is still true after the volume comes back. It goes
                // when the user dismisses it, or when a job or check has finished.
                if indexingError == .volumeUnavailable {
                    indexingError = nil
                }
                if rescanError == .volumeUnavailable {
                    rescanError = nil
                }
            }
            noteVolume(workspace.snapshot.volumeStatus?.availability, isAnswer: isVolumeCheck)
            pendingRefresh = []
            if refresh.contains(.contents) || workspace.snapshot.coverage != currentSnapshot?.coverage {
                collectionMayHaveChanged(byUser: false)
            }
            currentSnapshot = workspace.snapshot
            if savedState != nil, workspace.folderList != nil {
                unfinishedLaunch?.savedFolder = workspace.savedFolder
            }
            libraryState = workspace.snapshot.rootFolder == nil
                ? .noRootFolder
                : .ready(workspace.snapshot)
            let isListCurrent = workspace.folderList != nil || workspace.snapshot == folderListSnapshot
            if readingFolderIDs != reading, isListCurrent || readingFolderIDs.isEmpty {
                readingFolderIDs = reading
            }
            let selectionStillCurrent = selectedSource == preferredSelection
                && selectionGeneration == selectionGenerationAtStart
            // A failure has its time before it is in the catalog, so this has it for each one read.
            let failureTimes = environment.indexer.failureTimes
            guard let loadedList = workspace.folderList else {
                updateProblems(failureTimes: failureTimes, isListCurrent: isListCurrent)
                // The folder list wasn't read: nothing changed, only the
                // selected folder's contents were reloaded, or a poll left the
                // list for later.
                if selectionStillCurrent {
                    if let loadedError = workspace.browserError {
                        setBrowserError(loadedError, folderID: workspace.failedSelection)
                    } else if case .loaded(let contents) = workspace.contents {
                        // Keep any selection error banner visible until a
                        // successful selection or explicit refresh clears it.
                        showReloadedContents(contents, readAfter: moment, refreshing: refresh)
                    } else if case .inSession(let folder, let hasPhotosInSubfolders) = workspace.contents {
                        await showFolderInSession(
                            folder, hasPhotosInSubfolders: hasPhotosInSubfolders, refreshing: refresh)
                    } else if case .inCollection = workspace.contents {
                        showCollectionAgain(readAfter: moment, refreshing: refresh)
                    }
                }
                return workspace.savedFolder
            }
            // Assigning the same list again would still update the sidebar.
            if loadedList !== folderList {
                folderList = loadedList
            }
            folderListSnapshot = workspace.snapshot
            updateProblems(failureTimes: failureTimes, isListCurrent: true)
            folderListReadAt = .now
            if workspace.snapshot.rootFolder == nil {
                selectedSource = nil
                setFolderContents(nil)
                browserError = nil
                clearThumbnailState()
                return workspace.savedFolder
            }
            if let loadedError = workspace.browserError {
                // Attach an error only to the selection it was loaded for; a
                // stale read for an earlier folder must not mark a newer one.
                if selectionStillCurrent {
                    setBrowserError(loadedError, folderID: workspace.failedSelection)
                    selectedSource = workspace.selection
                    setFolderContents(nil)
                    clearThumbnailState()
                }
                return workspace.savedFolder
            }
            // A selection made while this workspace read was in flight owns
            // the detail pane; apply the newer snapshot and rows but keep it.
            if selectionStillCurrent {
                let targetSelection = workspace.selection
                let folderChanged = folderContents?.source != targetSelection
                selectedSource = targetSelection
                if clearBrowserError {
                    browserError = nil
                }
                switch workspace.contents {
                case .unchanged:
                    if folderChanged {
                        clearThumbnailState()
                    }
                case .loaded(let loadedContents):
                    showReloadedContents(loadedContents, readAfter: moment, refreshing: refresh)
                case .inSession(let folder, let hasPhotosInSubfolders):
                    await showFolderInSession(
                        folder, hasPhotosInSubfolders: hasPhotosInSubfolders, refreshing: refresh)
                case .inCollection:
                    showCollectionAgain(readAfter: moment, refreshing: refresh)
                }
            }
            return workspace.savedFolder
        } catch {
            guard generation == loadGeneration else {
                return .unknown
            }
            currentSnapshot = nil
            libraryState = .failed(.catalogReadFailed)
            folderList = FolderList()
            folderListSnapshot = nil
            selectedSource = nil
            setFolderContents(nil)
            browserError = nil
            clearThumbnailState()
            return .unknown
        }
    }

    /// Shows contents loaded for the selected folder. A requested contents
    /// refresh also lets thumbnails that failed earlier load again.
    private func showReloadedContents(
        _ loaded: FolderContents?,
        readAfter moment: ReplacedItems.Moment,
        refreshing refresh: BrowserRefresh
    ) {
        guard let loaded else {
            clearThumbnailState()
            setFolderContents(nil)
            return
        }
        showFolderContents(withLabelsSetDuringLoad(ReadPhotos(loaded)), readAfter: moment)
        if refresh.contains(.contents) {
            clearUnavailableThumbnailStates()
            // The sessions may have read the catalog before.
            refreshOrderAfterChanges()
        }
    }

    /// Reads the details of the open smart collection again after a check, indexing or a
    /// refusal. The photos stay as they are, also those that no longer fit its rules.
    ///
    /// One that is still opening reads its photos itself.
    private func showCollectionAgain(readAfter moment: ReplacedItems.Moment, refreshing refresh: BrowserRefresh) {
        guard refresh.contains(.contents), let contents = openContents else {
            return
        }
        showFolderContents(
            ReadPhotos(opened: contents.opened, snapshot: contents.allItems, items: []), readAfter: moment)
        clearUnavailableThumbnailStates()
    }
}
