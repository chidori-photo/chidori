import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Startup and root-folder onboarding actions for `AppModel`.
extension AppModel {
    /// Starts the one-time catalog open; later calls are no-ops.
    func start() async {
        guard !hasStarted else {
            return
        }
        hasStarted = true
        let opener = openEnvironment
        do {
            let environment = try await Task.detached(priority: .userInitiated) {
                try opener()
            }.value
            self.environment = environment
            do {
                try await environment.thumbnailService.updateBudget(
                    try thumbnailCacheSettings.makeBudget()
                )
            } catch {
                thumbnailCacheSettingsError = .updateFailed
            }
            let saved = savedBrowserState
            savedBrowserState = nil
            var preferredFolderID: Int64?
            var restoreState: PersistedBrowserState?
            var shouldClearSaved = false
            var preserveSaved = false
            if let saved, saved.isValid {
                do {
                    let validation = try await Task.detached(priority: .userInitiated) {
                        (
                            try environment.getLibrarySnapshot.execute(),
                            try environment.getLibraryFolders.execute()
                        )
                    }.value
                    let snapshot = validation.0
                    let rows = validation.1
                    if let root = snapshot.rootFolder, let status = snapshot.volumeStatus {
                        if saved.volumeIdentityKey == status.identity.canonicalKey,
                           saved.rootCanonicalKey == root.path.canonicalKey {
                            if let row = rows.first(where: {
                                $0.folder.path.canonicalKey == saved.folderCanonicalKey
                            }) {
                                preferredFolderID = row.folder.id
                                restoreState = saved
                            } else {
                                shouldClearSaved = true
                            }
                        } else {
                            shouldClearSaved = true
                        }
                    } else {
                        // A missing root or volume status can be transient
                        // (startup failure or onboarding); keep saved state.
                        preserveSaved = true
                    }
                } catch {
                    preserveSaved = true
                }
            } else if saved != nil {
                shouldClearSaved = true
            }
            if let preferredFolderID {
                selectedFolderID = preferredFolderID
            }
            await loadLibrary(
                using: environment,
                forceBrowserRefresh: true,
                clearBrowserError: true
            )
            if let restoreState, let folderID = preferredFolderID {
                if currentSnapshot == nil || currentSnapshot?.rootFolder == nil {
                    savedBrowserState = restoreState
                } else if folderContents?.folder.id == folderID {
                    await applyRestoredBrowserState(
                        restoreState,
                        folderID: folderID,
                        using: environment
                    )
                } else {
                    // The saved folder is in the tree but failed to load;
                    // fall back to the root silently instead of showing an
                    // error banner for stale saved state.
                    browserError = nil
                    await browserStateWriter.clear()
                    if let rootID = currentSnapshot?.rootFolder?.id {
                        await selectFolder(rootID)
                    }
                }
            } else {
                if shouldClearSaved {
                    await browserStateWriter.clear()
                }
                if preserveSaved {
                    savedBrowserState = saved
                }
            }
            isBrowserStateReady = true
            phase = .ready(environment)
        } catch let error as AppStartupError {
            phase = .failed(error)
        } catch {
            phase = .failed(.unexpected)
        }
    }

    /// Opens the native folder picker, resolves the selected folder, and adds
    /// it as the catalog's single root folder.
    ///
    /// The busy flag is set before showing the picker so a queued second click
    /// cannot open a second panel or start a parallel add. Cancelling leaves
    /// any prior error untouched.
    func addRootFolder() async {
        guard !isAddingRootFolder, !isIndexing, !isChoosingIndexFolders, !isRescanning, let environment else {
            return
        }
        isAddingRootFolder = true
        defer { isAddingRootFolder = false }
        guard let selectedURL = folderPicker.chooseFolder() else {
            return
        }
        rootFolderError = nil

        let path = selectedURL.path
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                let location = try environment.folderLocationResolver.location(
                    forFolderAtPath: path
                )
                return try environment.addRootFolder.execute(
                    AddRootFolderCommand(
                        volumeIdentity: location.volumeIdentity,
                        rootPath: location.relativePath
                    )
                )
            }.value
            await loadLibrary(using: environment)
        } catch let error as FolderLocationError {
            rootFolderError = .folderLocation(error)
        } catch CatalogError.rootFolderAlreadyExists {
            rootFolderError = .rootAlreadyExists
            await loadLibrary(using: environment)
        } catch {
            rootFolderError = .failed
        }
    }
}
