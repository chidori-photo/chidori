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
            phase = .ready(environment)
            await loadLibrary(
                using: environment,
                forceBrowserRefresh: true,
                clearBrowserError: true
            )
            await restoreBrowserStateIfNeeded(using: environment)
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
