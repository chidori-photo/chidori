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
        let cacheSettingsAtLaunch = thumbnailCacheSettings
        do {
            let environment = try await Task.detached(priority: .userInitiated) {
                try opener()
            }.value
            self.environment = environment
            // The thumbnail service starts with the saved limit. Only a limit
            // chosen in Settings while the catalog was opening is still missing.
            if thumbnailCacheSettings != cacheSettingsAtLaunch {
                do {
                    try await environment.thumbnailService.updateBudget(
                        try thumbnailCacheSettings.makeBudget()
                    )
                } catch {
                    thumbnailCacheSettingsError = .updateFailed
                }
            }
            let saved = savedBrowserState
            savedBrowserState = nil
            let validSaved = saved?.isValid == true ? saved : nil
            let savedFolder = await loadLibrary(
                using: environment,
                refreshing: .everything,
                clearBrowserError: true,
                restoring: validSaved
            )
            if let validSaved {
                switch savedFolder {
                case .unknown:
                    // A missing root or volume status, or a failed read, can
                    // be temporary; keep the saved state.
                    savedBrowserState = validSaved
                case .gone:
                    browserStateWriter.clear()
                case .found(let folderID) where folderContents?.folder.id == folderID:
                    await applyRestoredBrowserState(
                        validSaved,
                        folderID: folderID,
                        using: environment
                    )
                case .found:
                    // The saved folder is in the tree but failed to load;
                    // fall back to the root silently instead of showing an
                    // error banner for stale saved state.
                    browserError = nil
                    browserStateWriter.clear()
                    if let rootID = currentSnapshot?.rootFolder?.id {
                        await selectFolder(rootID)
                    }
                }
            } else if saved != nil {
                browserStateWriter.clear()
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
