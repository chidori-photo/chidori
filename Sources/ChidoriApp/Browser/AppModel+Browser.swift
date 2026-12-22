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
            forceBrowserRefresh: true,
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
            let contents = try await Task.detached(priority: .userInitiated) {
                try environment.getFolderContentsPage.execute(
                    folderID: folderID,
                    sortOrder: sortOrder
                )
            }.value
            guard generation == selectionGeneration,
                  sortRevision == sortRevisionAtStart else {
                return
            }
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

    func loadLibrary(
        using environment: AppEnvironment,
        forceBrowserRefresh: Bool = false,
        clearBrowserError: Bool = false
    ) async {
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
                    forceBrowserRefresh: forceBrowserRefresh
                )
            }.value
            guard generation == loadGeneration,
                  sortRevision == sortRevisionAtStart else {
                return
            }
            if workspace.snapshot.volumeStatus?.availability == .available {
                if let error = indexingError, error.isVolumeAvailabilityError {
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
                // Snapshot-only poll: either nothing changed, or the selected
                // indexing folder's contents refreshed live.
                if selectionStillCurrent {
                    if let loadedError = workspace.browserError {
                        browserError = loadedError
                    } else if case .loaded(let contents) = workspace.contents {
                        // Keep any selection error banner visible until a
                        // successful selection or explicit refresh clears it.
                        if let contents {
                            let nextContents = preservingLoadedPages(in: contents)
                            if let previous = folderContents,
                               previous.folder.id == nextContents.folder.id {
                                invalidateChangedThumbnails(
                                    previousItems: previous.items,
                                    newItems: nextContents.items
                                )
                                if forceBrowserRefresh {
                                    clearUnavailableThumbnailStates()
                                }
                            }
                            setFolderContents(nextContents)
                        } else {
                            setFolderContents(nil)
                        }
                    }
                }
                return
            }
            folderRows = rows
            if workspace.snapshot.rootFolder == nil {
                selectedFolderID = nil
                setFolderContents(nil)
                browserError = nil
                clearThumbnailState()
                return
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
                return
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
                    if let loadedContents {
                        let nextContents = preservingLoadedPages(in: loadedContents)
                        if let previous = folderContents {
                            if previous.folder.id != nextContents.folder.id {
                                clearThumbnailState()
                            } else {
                                invalidateChangedThumbnails(
                                    previousItems: previous.items,
                                    newItems: nextContents.items
                                )
                                if forceBrowserRefresh {
                                    clearUnavailableThumbnailStates()
                                }
                            }
                        } else if forceBrowserRefresh {
                            clearThumbnailState()
                        }
                        setFolderContents(nextContents)
                    } else {
                        clearThumbnailState()
                        setFolderContents(nil)
                    }
                }
                if clearBrowserError {
                    browserError = nil
                }
            }
        } catch {
            guard generation == loadGeneration else {
                return
            }
            currentSnapshot = nil
            libraryState = .failed(.catalogReadFailed)
            folderRows = []
            selectedFolderID = nil
            setFolderContents(nil)
            browserError = nil
            clearThumbnailState()
        }
    }
}
