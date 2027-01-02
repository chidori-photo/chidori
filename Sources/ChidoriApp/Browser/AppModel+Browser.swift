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
        if volume.note(availability, isAnswer: isAnswer) {
            noteVolumeIsBack()
        } else if availability == .unavailable {
            noteVolumeIsGone()
        }
        // For the next report of macOS to compare with (`noticeNewMount`).
        if availability == .available, volume.mount == nil {
            Task { [weak self] in await self?.noticeNewMount() }
        }
    }

    /// - Parameter folderID: The folder that couldn't be opened or loaded.
    func setBrowserError(_ error: BrowserError, folderID: Int64?) {
        tryAgain.folderID = folderID
        browserError = error
        browserErrorSequence += 1
    }

    /// Opens the folder again that couldn't be loaded.
    func loadFailedFolderAgain() async {
        if let folderID = tryAgain.folderID {
            await selectFolder(folderID)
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
    /// - Parameter order: The order in which it couldn't be opened before, or nil for the one that the
    ///   user chose last.
    func selectFolder(
        _ folderID: Int64, among selection: [Int64]? = nil, activating seen: MediaItem? = nil,
        again order: TryAgain.Order? = nil
    ) async {
        guard let environment else {
            return
        }
        beginOpening()
        selectedFolderIDs = selection ?? [folderID]
        selectedSource = .folder(folderID)
        collections.highlighted = nil
        let turnsOnSubfolders = order?.turnsOnSubfolders ?? (pendingOrder?.turnsOnSubfolders == true)
        if await showOrder(
            of: .folder(folderID), order?.choice ?? requestedChoice, seed: order?.seed ?? .kept,
            turnsOnSubfolders: turnsOnSubfolders
        ) {
            // Before the check of the folder, which can wait for the NAS.
            if let seen, shows(seen.id, as: seen) {
                // Until it is read, what the user saw stands in for it. `showReadItems` then
                // notices if it is another photo.
                openContents?.loadedItems.insertUntilRead(seen)
                selectItem(seen.id, isLater: true)
            }
            await finishOpening(using: environment)
        }
    }

    /// What was said about the photos from before no longer matters, and what still runs for
    /// them doesn't count.
    func beginOpening() {
        seenPhotos.goneOnCount += 1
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
    /// changed; see `LibraryWorkspaceLoader.load`. What still counts of a result
    /// if a newer load started, or the user did something meanwhile, is in
    /// `LoadBasis`. Color labels set on photos while it was reading are kept.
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
        let basis = loadBasis
        let savedState = savedState ?? (selectedSource == nil ? unfinishedLaunch?.savedState : nil)
        let savedFolder = await runLoad(
            basis, using: environment, refreshing: refresh, clearBrowserError: clearBrowserError,
            restoring: savedState, isProgressPoll: isProgressPoll, isVolumeCheck: isVolumeCheck)
        if basis.loadGeneration == loadGeneration {
            endedLoadGeneration = loadGeneration
            await showFoundVolume()
            // At launch, this may be what the place from the last session waited for.
            await finishLaunch(using: environment)
            updatePhotoCounts()
        }
        return savedFolder
    }

    /// What a library load that began now would begin with.
    private var loadBasis: LoadBasis {
        LoadBasis(
            loadGeneration: loadGeneration, requested: selectedSource, selectionGeneration: selectionGeneration,
            sortRevision: sortRevision, folderList: folderList)
    }

    /// The part of `loadLibrary` that reads and shows. `basis` is from when it began.
    private func runLoad(
        _ basis: LoadBasis,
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
        let moment = replacedItems.now
        do {
            let workspace = try await Task.detached(priority: .userInitiated) {
                try await LibraryWorkspaceLoader.load(
                    using: environment,
                    preferredSelection: basis.requested,
                    previousFolderList: basis.folderList,
                    folderListSnapshot: listSnapshot,
                    postponingFolderList: postponesList,
                    previousContents: previousContents,
                    plainOrder: plainOrder,
                    refreshing: refresh,
                    restoring: savedState
                )
            }.value
            let answer = basis.answer(now: loadBasis, hasFolderList: workspace.folderList != nil)
            switch answer {
            case .nothing:
                return .unknown
            case .startOver:
                // `pendingRefresh` still has what is left to refresh.
                return await loadLibrary(
                    using: environment,
                    clearBrowserError: clearBrowserError,
                    restoring: savedState,
                    isProgressPoll: isProgressPoll,
                    isVolumeCheck: isVolumeCheck
                )
            case .withoutPhotos, .all:
                break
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
                if folderListingError?.reason == .volumeUnavailable {
                    folderListingError = nil
                }
                if mediaActionError == .volumeUnavailable {
                    mediaActionError = nil
                }
            }
            noteVolume(workspace.snapshot.volumeStatus?.availability, isAnswer: isVolumeCheck)
            pendingRefresh = []
            if refresh.contains(.contents) || workspace.snapshot.coverage != currentSnapshot?.coverage {
                collectionMayHaveChanged(byUser: false)
            }
            if savedState != nil, workspace.folderList != nil {
                unfinishedLaunch?.savedFolder = workspace.savedFolder
            }
            showLibrary(of: workspace, reading: reading, using: environment)
            if workspace.snapshot.rootFolder == nil {
                closeSource()
            } else if answer == .all {
                await showPhotos(
                    of: workspace, readAfter: moment, refreshing: refresh, clearBrowserError: clearBrowserError)
            }
            return workspace.savedFolder
        } catch {
            guard basis.loadGeneration == loadGeneration else {
                return .unknown
            }
            currentSnapshot = nil
            libraryState = .failed(.catalogReadFailed)
            folderList = FolderList()
            folderListSnapshot = nil
            closeSource()
            return .unknown
        }
    }

    /// Shows how the library is and, if the load read them, its folders.
    ///
    /// - Parameter reading: The folders that were being indexed when the load began.
    private func showLibrary(
        of workspace: LibraryWorkspaceLoader.LoadedWorkspace, reading: [Int64], using environment: AppEnvironment
    ) {
        let isListCurrent = workspace.folderList != nil || workspace.snapshot == folderListSnapshot
        currentSnapshot = workspace.snapshot
        libraryState = workspace.snapshot.rootFolder == nil
            ? .noRootFolder
            : .ready(workspace.snapshot)
        if readingFolderIDs != reading, isListCurrent || readingFolderIDs.isEmpty {
            readingFolderIDs = reading
        }
        if let loadedList = workspace.folderList {
            // Assigning the same list again would still update the sidebar.
            if loadedList !== folderList {
                folderList = loadedList
            }
            folderListSnapshot = workspace.snapshot
            folderListReadAt = .now
        }
        // A failure has its time before it is in the catalog, so this has it for each one read.
        updateProblems(failureTimes: environment.indexer.failureTimes, isListCurrent: isListCurrent)
    }

    /// Shows the photos that a load read, and selects what it found. Only for a load that nothing
    /// was opened after: otherwise the photos and the message would be about the wrong folder.
    private func showPhotos(
        of workspace: LibraryWorkspaceLoader.LoadedWorkspace,
        readAfter moment: ReplacedItems.Moment,
        refreshing refresh: BrowserRefresh,
        clearBrowserError: Bool
    ) async {
        let hasFolderList = workspace.folderList != nil
        let isAnotherSource = hasFolderList && folderContents?.source != workspace.selection
        if hasFolderList {
            selectedSource = workspace.selection
            // Otherwise a message stays until something opens or the user refreshes.
            if clearBrowserError {
                browserError = nil
            }
        }
        let folderBefore = folderContents?.folder
        switch workspace.contents {
        case .unchanged:
            if isAnotherSource {
                clearThumbnailState()
            }
        case .loaded(let contents):
            showReloadedContents(contents, readAfter: moment, refreshing: refresh)
        case .inSession(let folder, let hasPhotosInSubfolders):
            await showFolderInSession(
                folder, hasPhotosInSubfolders: hasPhotosInSubfolders, refreshing: refresh)
        case .inCollection:
            showCollectionAgain(readAfter: moment, refreshing: refresh)
        case .failed(let error, let folderID):
            // Without the list, only the photos were read again, and those from before stay.
            if hasFolderList {
                closeSource()
            }
            setBrowserError(error, folderID: folderID)
        }
        if let folderBefore { saveNewPath(of: folderBefore) }
    }

    /// Shows no folder and no smart collection, because there is none or it couldn't be read.
    private func closeSource() {
        selectedSource = nil
        setFolderContents(nil)
        browserError = nil
        clearThumbnailState()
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
