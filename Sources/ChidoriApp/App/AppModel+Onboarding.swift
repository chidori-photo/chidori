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
            // The thumbnail service starts with the limit that was saved when it
            // was created. Apply one chosen in Settings since then. Until
            // `self.environment` is set, Settings only changes
            // `thumbnailCacheSettings`, so check again after every `await`.
            let thumbnailService = environment.thumbnailService
            do {
                while try await thumbnailService.currentBudget
                    != thumbnailCacheSettings.makeBudget() {
                    try await thumbnailService.updateBudget(
                        try thumbnailCacheSettings.makeBudget()
                    )
                }
            } catch {
                thumbnailCacheSettingsError = .updateFailed
            }
            self.environment = environment
            let saved = savedBrowserState
            savedBrowserState = nil
            let validSaved = saved?.isValid == true ? saved : nil
            let selectionAtStart = selectionGeneration
            let savedFolder = await loadLibrary(
                using: environment,
                refreshing: .everything,
                clearBrowserError: true,
                restoring: validSaved
            )
            if saved != nil, validSaved == nil {
                browserStateWriter.clear()
            }
            unfinishedLaunch = UnfinishedLaunch(
                savedState: validSaved, savedFolder: savedFolder, selectionGeneration: selectionAtStart)
            await finishLaunch(using: environment)
            phase = .ready(environment)
        } catch let error as AppStartupError {
            phase = .failed(error)
        } catch {
            phase = .failed(.unexpected)
        }
    }

    /// Goes back to the place from the last session, once its folder is there.
    ///
    /// Working out the order of the first folder can take long, and the window opens
    /// meanwhile. If the user then chooses another order, the first request ends without
    /// photos. That isn't an error: the choice shows the folder, and calls this again. If the
    /// choice comes to nothing as well, a library load shows the folder. So as long as either
    /// is on its way, this waits: whichever ends last calls it.
    func finishLaunch(using environment: AppEnvironment) async {
        guard let launch = unfinishedLaunch else {
            return
        }
        var openedAnotherFolder = selectionGeneration != launch.selectionGeneration
        if case .found(let folderID) = launch.savedFolder, let selectedFolderID, selectedFolderID != folderID {
            // The saved folder is gone by now, so a library load opened the root folder.
            openedAnotherFolder = true
        }
        let isOnItsWay = pendingOrder != nil || endedLoadGeneration != loadGeneration
        if !openedAnotherFolder, folderContents == nil, isOnItsWay {
            return
        }
        // Before the first `await`, so that only one call goes on.
        unfinishedLaunch = nil
        if !openedAnotherFolder, let saved = launch.savedState {
            switch launch.savedFolder {
            case .unknown:
                // A missing root or volume status, or a failed read, can
                // be temporary; keep the saved state.
                savedBrowserState = saved
            case .gone:
                browserStateWriter.clear()
            case .found(let folderID) where folderContents?.folder.id == folderID:
                await applyRestoredBrowserState(saved, folderID: folderID, using: environment)
                openedAnotherFolder = selectionGeneration != launch.selectionGeneration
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
        }
        isBrowserStateReady = true
        if openedAnotherFolder {
            // That one is the place to return to now.
            recordBrowserStateChange()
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
