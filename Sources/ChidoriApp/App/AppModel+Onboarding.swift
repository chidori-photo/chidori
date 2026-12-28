import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Startup and root-folder onboarding actions for `AppModel`.
extension AppModel {
    /// Opens the library and looks again and again for checks and backups that are due, until
    /// its task is canceled. The app calls this once (`LibraryAppDelegate`), and no view does:
    /// the work goes on whatever the window does.
    func work() async {
        // `async let` runs the three side by side.
        async let library: Void = start()
        async let checks: Void = runDueChecks()
        async let backups: Void = runScheduledCatalogBackups()
        _ = await (library, checks, backups)
    }

    /// Starts the one-time catalog open; later calls are no-ops.
    ///
    /// The window is ready before this returns. If its folder is there by then, this also
    /// waits until that has been checked for changes. Otherwise, the check comes later.
    func start() async {
        guard !hasStarted else {
            return
        }
        hasStarted = true
        // Before the first `await`, because the user can choose another order during the launch.
        let wasInRandomOrder = sortPreferenceStore.load() == .random
        Task {
            await pauseBeforeOpeningText()
            // By now the window can show the library, or why it couldn't be opened.
            if case .opening = phase {
                openingText = isUpgradingCatalog ? .updatingCatalog : .openingLibrary
            }
        }
        do {
            let environment = try await openCatalog()
            problems.open(catalog: environment.catalogFileID)
            await environment.catalogBackups?.rememberLibrary()
            hadBackupPlaceAtLaunch = await environment.catalogBackups?.status().hasPlace ?? false
            await readLabelNames(using: environment)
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
                savedState: validSaved, wasInRandomOrder: wasInRandomOrder, savedFolder: savedFolder,
                selectionGeneration: selectionAtStart)
            await finishLaunch(using: environment)
            await showKnownDamage()
            phase = .ready(environment)
            // A task of its own, because the first folder needn't wait for it.
            catalogCheck = Task { await checkCatalog() }
            await launchCheck?.value
        } catch let error as AppStartupError {
            await findBackups(after: error)
            phase = .failed(error)
        } catch {
            phase = .failed(.unexpected)
        }
    }

    /// Starts with a new, empty catalog in the place of the one that is missing or empty. Only
    /// the user can want that.
    func startAnew() async {
        guard case .failed(let error) = phase, error.offersStartingAnew else {
            return
        }
        // Before the first `await`, so that a second click does nothing.
        phase = .opening
        openingText = nil
        // That was about the backups of the earlier catalog.
        backupsWithoutCatalog = nil
        catalogBackupStatus = nil
        backupsNotShown = nil
        let makeNewCatalog = self.makeNewCatalog
        do {
            try await Task.detached(priority: .userInitiated) { try makeNewCatalog() }.value
        } catch {
            let error = error as? AppStartupError ?? .unexpected
            await findBackups(after: error)
            phase = .failed(error)
            return
        }
        hasStarted = false
        await start()
    }

    /// Opens the catalog on another thread, so that the window reacts meanwhile.
    private func openCatalog() async throws -> AppEnvironment {
        let opener = openEnvironment
        // Brings the news from that thread to this one. The loop ends with `finish`, so no
        // news can come after the catalog is open.
        let (upgrades, news) = AsyncStream.makeStream(of: Void.self)
        let opening = Task.detached(priority: .userInitiated) {
            defer { news.finish() }
            return try opener { news.yield() }
        }
        for await _ in upgrades {
            isUpgradingCatalog = true
            // It stays after the upgrade, because a text that changes back looks restless.
            if openingText != nil {
                openingText = .updatingCatalog
            }
        }
        isUpgradingCatalog = false
        return try await opening.value
    }

    /// Goes back to the place from the last session, once its folder is there.
    ///
    /// Working out the order of the first folder can take long, and the window opens
    /// meanwhile. If the user then chooses another order, the first request ends without
    /// photos. That isn't an error: the choice shows the folder, and calls this again. If the
    /// choice comes to nothing as well, a library load shows the folder. So as long as either
    /// is on its way, this waits: whichever ends last calls it.
    ///
    /// If the library or the folder couldn't be read, that may only be temporary. Then the
    /// place stays saved, and this waits until a folder opens: that one after all, or
    /// another one that the user chose.
    ///
    /// The folder is then checked for changes, unless the user opened one, which does that.
    func finishLaunch(using environment: AppEnvironment) async {
        guard let launch = unfinishedLaunch else {
            return
        }
        var openedAnotherFolder = selectionGeneration != launch.selectionGeneration
        if case .found(let folderID) = launch.savedFolder, let selectedSource {
            // The user can also have opened the saved folder itself, for example with Try
            // Again. If it is gone by now, a library load opened the root folder.
            openedAnotherFolder = selectedSource != .folder(folderID)
        }
        let isOnItsWay = pendingOrder != nil || endedLoadGeneration != loadGeneration
        let couldNotBeRead = folderListSnapshot == nil || browserError == .loadFailed
        if !openedAnotherFolder, folderContents == nil, isOnItsWay || couldNotBeRead {
            return
        }
        // Before the first `await`, so that only one call goes on.
        unfinishedLaunch = nil
        if !openedAnotherFolder, let saved = launch.savedState {
            switch launch.savedFolder {
            case .unknown:
                // A missing root or volume status can be temporary; keep the
                // saved state.
                savedBrowserState = saved
            case .gone:
                browserStateWriter.clear()
            case .found(let folderID) where folderContents?.source == .folder(folderID):
                if failedFolderID == folderID {
                    // It couldn't be read before, but is there now. A message about another
                    // folder, which the user tried to open, stays.
                    browserError = nil
                }
                await applyRestoredBrowserState(
                    saved, wasInRandomOrder: launch.wasInRandomOrder, folderID: folderID, using: environment)
                openedAnotherFolder = selectionGeneration != launch.selectionGeneration
            case .found:
                // The saved folder was in the tree, but is gone by now; fall
                // back to the root silently instead of showing an error
                // banner for stale saved state.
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
        if selectionGeneration == launch.selectionGeneration, checkedSelectionGeneration != selectionGeneration {
            // A task of its own: a check of all folders may be waiting for this library load.
            checkedSelectionGeneration = selectionGeneration
            launchCheck = Task { await checkFolderShownAtLaunch(using: environment) }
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
            await environment.catalogBackups?.rememberLibrary()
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
