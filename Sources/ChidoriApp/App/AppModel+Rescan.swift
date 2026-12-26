import Foundation
import ChidoriDomain
import ChidoriServices

/// Folder rescans for external changes.
extension AppModel {
    /// Checks every indexed folder for changes, after looking for missing folders
    /// that came back (`CatalogIndexer.rescanScheduledFolders`).
    ///
    /// It hashes files and follows renames, off the main actor. The browser then
    /// shows what it found, without reopening the folder. After that, new folders
    /// inside chosen ones are indexed, without waiting for it. A queued or paused
    /// index job doesn't keep folders from being checked, only a running one.
    ///
    /// Returns once the check has ended, however often it had to make way
    /// (`ChangeChecks`). Returns false if it couldn't start or lost the volume.
    @discardableResult
    func rescanIndexedFolders() async -> Bool {
        guard !isBusyWithIndexing, hasVolumeToCheck, let changeChecks else {
            return false
        }
        switch await changeChecks.runForUser() {
        case nil, .lostVolume: return false
        case .gotThrough, .stopped, .failed: return true
        }
    }

    /// Runs the checks that start by themselves, until its task is canceled.
    func runDueChecks() async {
        guard scheduledRescansEnabled else { return }
        await ChangeChecks.runWhenDue(
            { await self.changeChecks }, if: { await self.findsVolumeToCheck() }, pause: pauseBeforeDueCheck)
    }

    private func findsVolumeToCheck() async -> Bool {
        if let environment, currentSnapshot?.volumeStatus?.availability == .unavailable {
            // It may be back without a report of macOS.
            await loadLibrary(using: environment)
        }
        return hasVolumeToCheck
    }

    /// Whether the window shows a library whose volume isn't away.
    private var hasVolumeToCheck: Bool {
        currentSnapshot?.rootFolder != nil && currentSnapshot?.volumeStatus?.availability != .unavailable
    }

    /// Shows what a check says about itself. One that starts by itself doesn't repeat a
    /// message about an outage.
    ///
    /// The check waits for this, so nothing here may wait for the check, or for work that
    /// it makes way for.
    func showCheck(_ event: ChangeChecks.Event) async {
        guard let environment, let changeChecks else {
            return
        }
        let status = changeChecks.status
        // Setting it updates the window, also to the same value.
        if checkStatus != status {
            checkStatus = status
        }
        switch event {
        case .started(let isAutomatic):
            isCheckAutomatic = isAutomatic
            if !isAutomatic {
                hasDismissedOutage = false
                rescanError = nil
            } else if rescanError?.isVolumeAvailabilityError == false {
                rescanError = nil
            }
        case .statusChanged:
            break
        case .found(let changes):
            await showChanges(changes, using: environment)
        case .ended(.gotThrough):
            forgetOutage()
        case .over(.gotThrough), .over(.failed):
            await indexNewChosenFolders(using: environment)
        case .ended(.stopped), .over(.stopped), .over(.lostVolume):
            break // After an outage, indexing would fail too.
        case .ended(.lostVolume(let error)):
            await loadLibrary(using: environment, refreshing: .everything)
            // Another message would be announced again, although one about this
            // outage is still there or was dismissed.
            if !hasDismissedOutage, rescanError?.isVolumeAvailabilityError != true {
                rescanError = mapRescanError(error)
            }
        case .ended(.failed(let error)):
            await loadLibrary(using: environment, refreshing: .everything)
            rescanError = mapRescanError(error)
        }
    }

    /// Removes the message about a check at the user's request. Checks that start by
    /// themselves don't bring one about an outage back until one got through.
    func dismissRescanError() {
        hasDismissedOutage = rescanError?.isVolumeAvailabilityError == true
        rescanError = nil
    }

    /// The NAS was there long enough for a whole check or index job, so the message
    /// about an outage is no longer true, and the next outage is a new one.
    func forgetOutage() {
        hasDismissedOutage = false
        if rescanError?.isVolumeAvailabilityError == true {
            rescanError = nil
        }
    }

    /// Checks the folder shown at launch like one that the user opens.
    ///
    /// But if the volume isn't there, it waits for it: the rescan would only end with a message
    /// that the user didn't cause.
    func checkFolderShownAtLaunch(using environment: AppEnvironment) async {
        guard let folder = folderContents?.folder, canCheckWhenOpened(folder) else {
            return
        }
        // `currentSnapshot` can be from before a long wait for the first photos.
        guard (try? await environment.getVolumeStatus.execute())?.availability == .available else {
            noteUncheckedFolder(folder.id)
            return
        }
        await rescanFolderOnOpen(folder.id, using: environment)
    }

    /// Whether opening this folder checks it. While a job is paused, a stale one may be waiting
    /// for it, and finding that out takes reading all folders.
    func canCheckWhenOpened(_ folder: Folder) -> Bool {
        folder.canBeRescanned
            && (folder.indexState == .indexed || currentSnapshot?.coverage?.activeJob == nil)
    }

    /// Rescans one indexed folder after it is opened, without hashing, and
    /// refreshes only what the rescan changed.
    ///
    /// If another rescan is already running, the newest folder request is
    /// remembered and handled when that rescan finishes. Afterwards, new
    /// folders inside chosen ones are indexed, without waiting for that.
    ///
    /// If the NAS is away, the folder is checked once it is back (`recoverOnce`).
    func rescanFolderOnOpen(_ folderID: Int64, using environment: AppEnvironment) async {
        if currentSnapshot?.volumeStatus?.availability == .unavailable {
            noteUncheckedFolder(folderID)
        }
        guard canRescanOpenedFolder else {
            return
        }
        let hasRescanned = await changeChecks?.during(.openedFolder) {
            // An index job may have started, or the user opened another folder.
            guard canRescanOpenedFolder, selectedFolderID == folderID else {
                return false
            }
            if isRescanning {
                pendingFolderOpenRescanID = folderID
                return false
            }
            await rescanOpenedFolders(from: folderID, using: environment)
            return true
        }
        if hasRescanned == true {
            await indexNewChosenFolders(using: environment)
        }
    }

    /// Rescans the folder, and then the newest one that was opened meanwhile.
    private func rescanOpenedFolders(from folderID: Int64, using environment: AppEnvironment) async {
        isRescanning = true
        var nextFolderID: Int64? = folderID
        while let currentID = nextFolderID {
            nextFolderID = nil
            rescanError = nil
            var cancelled = false
            var mappedError: RescanActionError?
            var report: RescanReport?
            do {
                try Task.checkCancellation()
                report = try await environment.indexer.rescanFolder(
                    currentID,
                    policy: .folderOpen
                )
            } catch is CancellationError {
                cancelled = true
                pendingFolderOpenRescanID = nil
            } catch let error as CatalogError {
                if case .indexStateConflict = error {
                    // The folder changed state while it was opening; refreshing
                    // shows its current state instead of reporting an error.
                } else {
                    mappedError = mapRescanError(error)
                }
            } catch {
                mappedError = mapRescanError(error)
            }
            if mappedError?.isVolumeAvailabilityError == true {
                noteUncheckedFolder(currentID)
            }
            if let report {
                outage.folderTriedAgain = nil
                await showChanges(in: report, using: environment)
            } else {
                // The rescan didn't finish, or ffprobe is missing. The folder may be stale now, and
                // some of its changes may already be in the catalog.
                await loadLibrary(using: environment, refreshing: .everything)
            }
            if let mappedError {
                // Apply the error after the refresh so a volume-disconnect
                // error is not mistaken for already-recovered availability.
                rescanError = mappedError
            }
            if cancelled {
                break
            }
            nextFolderID = pendingFolderOpenRescanID
            pendingFolderOpenRescanID = nil
        }
        isRescanning = false
    }

    private var canRescanOpenedFolder: Bool {
        hasVolumeToCheck && !isIndexing && !isChoosingIndexFolders && !isAddingRootFolder
    }

    /// Shows what a check of all folders found, and the coverage. Only the parts
    /// that changed are read again, because a check can end or make way often.
    private func showChanges(
        _ changes: FoundChanges,
        using environment: AppEnvironment
    ) async {
        for (itemID, other) in changes.replacedItemIDs where selection.contains(itemID) {
            selectionReplacements[itemID] = other
        }
        var refresh: BrowserRefresh = []
        if changes.hasFolderChanges {
            refresh.insert(.folderList)
        }
        let openFolderChanged = dependsOnSubfolders
            ? !changes.isEmpty
            : selectedFolderID.map(changes.itemFolderIDs.contains) ?? false
        if openFolderChanged {
            refresh.insert(.contents)
        } else {
            // The NAS was just reached, so thumbnails that failed may load now.
            clearUnavailableThumbnailStates()
        }
        await loadLibrary(using: environment, refreshing: refresh)
    }

    /// Shows it whenever reading a photo that just got a label or keyword found another photo
    /// in its place than chidori knew (`CatalogIndexer.foundPhotos`).
    ///
    /// The task holds only the stream, which ends with the indexer. So neither this model nor
    /// the catalog stays in memory because of it.
    func showFoundPhotos() {
        foundPhotosTask?.cancel()
        foundPhotosTask = (environment?.indexer.foundPhotos).map { foundPhotos in
            Task { [weak self] in
                for await changes in foundPhotos {
                    guard let self, let environment = self.environment else { return }
                    await self.showChanges(changes, using: environment)
                }
            }
        }
    }

    /// Refreshes the parts of the browser that a finished folder-open rescan
    /// changed. Reading the folder list and reloading the grid are slow in a
    /// large library, so an unchanged folder does neither.
    private func showChanges(
        in report: RescanReport,
        using environment: AppEnvironment
    ) async {
        var refresh: BrowserRefresh = []
        if report.subfoldersChanged || report.becameIndexed {
            refresh.insert(.folderList)
        }
        // A folder the user has since left is read again when it is reopened.
        // The view may also include it as a subfolder. Comparing is cheap, so it
        // doesn't matter if it is another folder's.
        if report.itemsChanged, selectedFolderID == report.folderID || dependsOnSubfolders {
            refresh.insert(.contents)
        }
        if !refresh.contains(.contents), folderContents?.folder.id == report.folderID {
            // The rescan just reached the folder, so thumbnails that failed
            // earlier may load now. Reloading the contents does this as well.
            clearUnavailableThumbnailStates()
        }
        guard !refresh.isEmpty else {
            // The user has left the folder since, but its number is still in the tree.
            if report.itemsChanged {
                updatePhotoCounts()
            }
            return
        }
        await loadLibrary(using: environment, refreshing: refresh)
    }

    private func mapRescanError(_ error: Error) -> RescanActionError {
        switch mapIndexingError(error) {
        case .volumeUnavailable:
            return .volumeUnavailable
        case .volumeDisconnected:
            return .volumeDisconnected
        case .decoderUnavailable:
            return .decoderUnavailable
        default:
            return .failed
        }
    }
}
