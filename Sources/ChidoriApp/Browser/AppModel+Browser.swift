import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Library refresh and folder browser state updates for `AppModel`.
extension AppModel {
    /// Reloads the snapshot and browser, for example after the user remounts
    /// a volume. Preserves the selected folder when it still exists.
    func refreshLibrary() async {
        guard let environment else {
            return
        }
        unavailableItemIDs.removeAll()
        labelError = nil
        sortError = nil
        mediaActionRevision += 1
        mediaActionError = nil
        await loadLibrary(
            using: environment,
            refreshing: .everything,
            clearBrowserError: true
        )
    }

    /// Selects one known folder and loads its current cataloged items.
    ///
    /// The selection is published immediately so a concurrent poll captures
    /// the new folder; a failed selection restores the previous folder and
    /// reports the typed error.
    func selectFolder(_ folderID: Int64) async {
        guard let environment else {
            return
        }
        selectionGeneration += 1
        let generation = selectionGeneration
        labelError = nil
        sortError = nil
        mediaActionRevision += 1
        mediaActionError = nil
        // Restore the folder and contents that are actually displayed, not an
        // earlier optimistic highlight whose load may still be in flight.
        let previousSelection = folderContents?.folder.id ?? selectedFolderID
        let previousContents = folderContents
        let sortOrder = folderSortOrder
        let sortRevisionAtStart = sortRevision
        selectedFolderID = folderID
        do {
            var contents: FolderContents
            var versionAtStart: Int
            // `repeat ... while` runs the body before checking the condition.
            // When the folder was already open, a rescan or a new color label
            // may change what it shows while this read is running. Read again
            // then, because the rescan below finds nothing new and wouldn't
            // replace the older contents.
            repeat {
                versionAtStart = folderContentsVersion
                contents = try await Task.detached(priority: .userInitiated) {
                    try environment.getFolderContentsPage.execute(
                        folderID: folderID,
                        sortOrder: sortOrder
                    )
                }.value
                guard generation == selectionGeneration,
                      sortRevision == sortRevisionAtStart else {
                    return
                }
            } while folderContentsVersion != versionAtStart
                && folderContents?.folder.id == folderID
            let nextContents = preservingLoadedPages(in: contents)
            if folderContents?.folder.id != nextContents.folder.id {
                clearThumbnailState()
            }
            setFolderContents(nextContents)
            browserError = nil
            if nextContents.folder.indexState == .indexed {
                await rescanFolderOnOpen(folderID, using: environment)
            }
            recordBrowserStateChange()
        } catch {
            guard generation == selectionGeneration else {
                return
            }
            selectedFolderID = previousSelection
            setFolderContents(previousContents)
            if let catalogError = error as? CatalogError,
               case .folderNotFound = catalogError {
                browserError = .folderNotFound
            } else {
                browserError = .loadFailed
            }
        }
    }

    /// Reloads the library snapshot plus the parts of the browser in `refresh`.
    ///
    /// Parts that aren't requested still reload when the snapshot shows they
    /// changed; see `LibraryWorkspaceLoader.load`. A result is dropped when a
    /// newer load started, its contents are dropped when the user opened
    /// another folder, and a changed sort order starts the load over.
    ///
    /// `start` passes the state saved by the last session as `savedState` so
    /// the same load selects its folder. The returned value says whether that
    /// folder was found; it is `.unknown` when the load failed or was dropped.
    /// `@discardableResult` lets every other caller ignore it.
    @discardableResult
    func loadLibrary(
        using environment: AppEnvironment,
        refreshing refresh: BrowserRefresh = [],
        clearBrowserError: Bool = false,
        restoring savedState: PersistedBrowserState? = nil
    ) async -> LibraryWorkspaceLoader.SavedFolderMatch {
        loadGeneration += 1
        let generation = loadGeneration
        let preferredSelection = selectedFolderID
        let selectionGenerationAtStart = selectionGeneration
        let previousSnapshot = currentSnapshot
        let previousContents = folderContents
        let sortOrder = folderSortOrder
        let sortRevisionAtStart = sortRevision
        do {
            let workspace = try await Task.detached(priority: .userInitiated) {
                try LibraryWorkspaceLoader.load(
                    using: environment,
                    preferredSelection: preferredSelection,
                    previousSnapshot: previousSnapshot,
                    previousContents: previousContents,
                    sortOrder: sortOrder,
                    refreshing: refresh,
                    restoring: savedState
                )
            }.value
            guard generation == loadGeneration else {
                return .unknown
            }
            guard sortRevision == sortRevisionAtStart else {
                // The items are in an order the user just changed. Load again
                // instead of dropping the result: a later rescan finds nothing
                // new, so it wouldn't bring back what this refresh had to show.
                return await loadLibrary(
                    using: environment,
                    refreshing: refresh,
                    clearBrowserError: clearBrowserError,
                    restoring: savedState
                )
            }
            if workspace.snapshot.volumeStatus?.availability == .available {
                // `.volumeDisconnected` stays: it explains why indexing stopped,
                // which is still true after the volume comes back.
                if indexingError == .volumeUnavailable {
                    indexingError = nil
                }
                if let error = rescanError, error.isVolumeAvailabilityError {
                    rescanError = nil
                }
            }
            currentSnapshot = workspace.snapshot
            libraryState = workspace.snapshot.rootFolder == nil
                ? .noRootFolder
                : .ready(workspace.snapshot)
            let selectionStillCurrent = selectedFolderID == preferredSelection
                && selectionGeneration == selectionGenerationAtStart
            guard let rows = workspace.rows else {
                // The folder list is unchanged: either nothing changed, or
                // only the selected folder's contents were reloaded.
                if selectionStillCurrent {
                    if let loadedError = workspace.browserError {
                        browserError = loadedError
                    } else if case .loaded(let contents) = workspace.contents {
                        // Keep any selection error banner visible until a
                        // successful selection or explicit refresh clears it.
                        showReloadedContents(contents, refreshing: refresh)
                    }
                }
                return workspace.savedFolder
            }
            folderRows = rows
            if workspace.snapshot.rootFolder == nil {
                selectedFolderID = nil
                setFolderContents(nil)
                browserError = nil
                clearThumbnailState()
                return workspace.savedFolder
            }
            if let loadedError = workspace.browserError {
                // Attach an error only to the selection it was loaded for; a
                // stale read for an earlier folder must not mark a newer one.
                if selectionStillCurrent {
                    browserError = loadedError
                    selectedFolderID = workspace.selection
                    setFolderContents(nil)
                    clearThumbnailState()
                }
                return workspace.savedFolder
            }
            // A selection made while this workspace read was in flight owns
            // the detail pane; apply the newer snapshot and rows but keep it.
            if selectionStillCurrent {
                let targetSelection = workspace.selection
                let folderChanged = folderContents?.folder.id != targetSelection
                selectedFolderID = targetSelection
                switch workspace.contents {
                case .unchanged:
                    if folderChanged {
                        clearThumbnailState()
                    }
                case .loaded(let loadedContents):
                    showReloadedContents(loadedContents, refreshing: refresh)
                }
                if clearBrowserError {
                    browserError = nil
                }
            }
            return workspace.savedFolder
        } catch {
            guard generation == loadGeneration else {
                return .unknown
            }
            currentSnapshot = nil
            libraryState = .failed(.catalogReadFailed)
            folderRows = []
            selectedFolderID = nil
            setFolderContents(nil)
            browserError = nil
            clearThumbnailState()
            return .unknown
        }
    }

    /// Shows contents loaded for the selected folder. Thumbnails of unchanged
    /// items stay when the same folder was already open; a requested contents
    /// refresh also lets failed ones load again.
    private func showReloadedContents(
        _ loaded: FolderContents?,
        refreshing refresh: BrowserRefresh
    ) {
        guard let loaded else {
            clearThumbnailState()
            setFolderContents(nil)
            return
        }
        let nextContents = preservingLoadedPages(in: loaded)
        if let previous = folderContents {
            if previous.folder.id != nextContents.folder.id {
                clearThumbnailState()
            } else {
                invalidateChangedThumbnails(
                    previousItems: previous.items,
                    newItems: nextContents.items
                )
                if refresh.contains(.contents) {
                    clearUnavailableThumbnailStates()
                }
            }
        } else if refresh.contains(.contents) {
            clearThumbnailState()
        }
        setFolderContents(nextContents)
    }
}
