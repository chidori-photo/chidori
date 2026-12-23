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
    /// (`checkIndexedFolders`). Returns false if it should be tried again soon,
    /// because it couldn't start or lost the volume.
    @discardableResult
    func rescanIndexedFolders() async -> Bool {
        guard !isCheckingFolders,
              !isBusyWithIndexing,
              let environment,
              let snapshot = currentSnapshot,
              snapshot.rootFolder != nil,
              snapshot.volumeStatus?.availability != .unavailable else {
            return false
        }
        isCheckingFolders = true
        rescanError = nil
        // A task of its own, so that Stop can cancel it whoever started it.
        // `Task` would start it a moment later, when something else may run already.
        // `Task.immediate` starts it now and returns at its first real `await`.
        let check = Task.immediate {
            let hasEnded = await checkIndexedFolders(using: environment)
            isCheckingFolders = false
            folderCheckTask = nil
            if !Task.isCancelled {
                await indexNewChosenFolders(using: environment)
            }
            return hasEnded
        }
        folderCheckTask = check
        return await withTaskCancellationHandler {
            await check.value
        } onCancel: {
            check.cancel()
        }
    }

    /// Runs one check to its end. Whenever it had to make way for the user's
    /// work, it goes on by itself with the folders it didn't reach.
    ///
    /// Two things can cancel it, and they must not be mixed up: `makeWay` cancels
    /// only the rescan that is running, `scheduledRescanTask`. Stop and quitting
    /// cancel the whole check, `folderCheckTask`, which runs this function.
    private func checkIndexedFolders(using environment: AppEnvironment) async -> Bool {
        var rescan = ScheduledRescan()
        repeat {
            do {
                try await runScheduledRescan(&rescan, using: environment)
                break
            } catch is CancellationError {
                // It made way or was stopped, which `waitToContinue` tells apart.
            } catch {
                let mapped = mapRescanError(error)
                await loadLibrary(using: environment, refreshing: .everything)
                rescanError = mapped
                return !mapped.isVolumeAvailabilityError
            }
        } while await waitToContinue(&rescan, using: environment)
        await showChanges(rescan.takeChanges(), using: environment)
        return true
    }

    /// Runs `rescan`, or what is left of it, in a task that `makeWay` can cancel.
    ///
    /// What matching finds at its start is shown at once: until then, a label for a
    /// moved photo is refused, and the rest can take hours.
    private func runScheduledRescan(
        _ rescan: inout ScheduledRescan,
        using environment: AppEnvironment
    ) async throws {
        isRescanning = true
        isScheduledRescanning = true
        // A task can't change a local variable of its creator, so it works on a
        // copy and returns it.
        let task = Task { [rescan] in
            var rescan = rescan
            var failure: (any Error)?
            do {
                try await environment.indexer.matchLeftovers(&rescan)
                let matched = rescan.takeChanges()
                if !matched.isEmpty {
                    // Neither the check nor a folder the user opens waits for this.
                    Task { await showChanges(matched, using: environment) }
                }
                try await environment.indexer.rescanScheduledFolders(&rescan)
            } catch {
                failure = error
            }
            // Here and not below, because `makeWay` may continue first.
            isScheduledRescanning = false
            isRescanning = false
            scheduledRescanTask = nil
            return (rescan, failure)
        }
        scheduledRescanTask = task
        let (result, failure) = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        rescan = result
        if let failure {
            throw failure
        }
    }

    /// Waits until a check that made way may go on, and meanwhile shows what it
    /// has found. Returns false if the check was stopped.
    ///
    /// It waits until no other rescan or index job runs. While the user opens one
    /// folder after the other, it also waits for a pause between them, so that not
    /// every click has to interrupt it again. After `maxPausesForClicks` it goes on
    /// anyway, so clicking can't hold it up forever.
    private func waitToContinue(
        _ rescan: inout ScheduledRescan,
        using environment: AppEnvironment
    ) async -> Bool {
        var pauses = 0
        var requests: Int
        repeat {
            requests = makeWayRequests
            do {
                try await pauseBeforeContinuing()
            } catch {
                return false
            }
            pauses += 1
            // Not before the opened folder is up to date, which is what the user
            // waits for.
            if !isRescanning, !rescan.changes.isEmpty {
                await showChanges(rescan.takeChanges(), using: environment)
            }
        } while isBusyWithIndexing
            || (requests != makeWayRequests && pauses < Self.maxPausesForClicks)
        return !Task.isCancelled
    }

    private static let maxPausesForClicks = 10

    /// Interrupts a scheduled rescan for something the user wants now, and returns
    /// once it has ended. The check goes on later by itself. Hashes that were
    /// already made are kept, and no folder changes its state.
    ///
    /// Returns whether it had to wait. Everything may have changed meanwhile, so
    /// the caller must then look again at what it checked before.
    func makeWay() async -> Bool {
        makeWayRequests += 1
        guard let task = scheduledRescanTask else {
            return false
        }
        task.cancel()
        _ = await task.value
        return true
    }

    /// Ends the check of all folders for good, also while it waits to go on.
    func stopScheduledRescan() async {
        guard let check = folderCheckTask else {
            return
        }
        check.cancel()
        _ = await check.value
    }

    /// Runs periodic scheduled rescans while the library window is active.
    ///
    /// A due rescan that is skipped because a folder-open rescan, a running
    /// index job or an unavailable volume is blocking it retries shortly instead of
    /// waiting another full interval.
    func runScheduledRescans() async {
        guard scheduledRescansEnabled else {
            return
        }
        let retryDelay = min(scheduledRescanInterval, scheduledRescanRetryInterval)
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: scheduledRescanInterval)
            } catch {
                return
            }
            guard !Task.isCancelled else {
                return
            }
            while !Task.isCancelled {
                scheduledRescanAttempts += 1
                let ran = await rescanIndexedFolders()
                if ran {
                    break
                }
                if let environment {
                    // Refreshing volume status must not clear the disconnect
                    // error that caused this retry before the retry runs.
                    let retainedError = rescanError
                    await loadLibrary(using: environment)
                    if rescanError == nil, let retainedError {
                        rescanError = retainedError
                    }
                }
                guard !Task.isCancelled else {
                    return
                }
                do {
                    try await Task.sleep(for: retryDelay)
                } catch {
                    return
                }
            }
        }
    }

    /// Rescans one indexed folder after it is opened, without hashing, and
    /// refreshes only what the rescan changed.
    ///
    /// If another rescan is already running, the newest folder request is
    /// remembered and handled when that rescan finishes. Afterwards, new
    /// folders inside chosen ones are indexed, without waiting for that.
    func rescanFolderOnOpen(_ folderID: Int64, using environment: AppEnvironment) async {
        guard canRescanOpenedFolder else {
            return
        }
        if await makeWay() {
            // An index job may have started, or the user opened another folder.
            guard canRescanOpenedFolder, selectedFolderID == folderID else {
                return
            }
        }
        if isRescanning {
            pendingFolderOpenRescanID = folderID
            return
        }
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
            if let report {
                await showChanges(in: report, using: environment)
            } else {
                // The rescan didn't finish, so the folder may be stale and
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
        await indexNewChosenFolders(using: environment)
    }

    private var canRescanOpenedFolder: Bool {
        guard let snapshot = currentSnapshot else {
            return false
        }
        return snapshot.rootFolder != nil
            && snapshot.volumeStatus?.availability != .unavailable
            && !isIndexing
            && !isChoosingIndexFolders
            && !isAddingRootFolder
    }

    /// Shows what a check of all folders found, and the coverage. Only the parts
    /// that changed are read again, because a check can end or make way often.
    private func showChanges(
        _ changes: ScheduledRescan.Changes,
        using environment: AppEnvironment
    ) async {
        for (itemID, other) in changes.replacedItemIDs where selection.contains(itemID) {
            selectionReplacements[itemID] = other
            if changes.replacedItemIDs[other] == itemID {
                swappedItemIDs.insert(itemID)
            }
        }
        var refresh: BrowserRefresh = []
        if changes.hasFolderChanges {
            refresh.insert(.folderList)
        }
        let openFolderChanged = includesSubfolders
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

    /// Refreshes the parts of the browser that a finished folder-open rescan
    /// changed. Reading the folder list and reloading the grid are slow in a
    /// large library, so an unchanged folder does neither.
    private func showChanges(
        in report: RescanReport,
        using environment: AppEnvironment
    ) async {
        var refresh: BrowserRefresh = []
        if report.subfoldersChanged {
            refresh.insert(.folderList)
        }
        // A folder the user has since left is read again when it is reopened.
        // The view may also include it as a subfolder. Comparing is cheap, so it
        // doesn't matter if it is another folder's.
        if report.itemsChanged, selectedFolderID == report.folderID || includesSubfolders {
            refresh.insert(.contents)
        }
        if !refresh.contains(.contents), folderContents?.folder.id == report.folderID {
            // The rescan just reached the folder, so thumbnails that failed
            // earlier may load now. Reloading the contents does this as well.
            clearUnavailableThumbnailStates()
        }
        guard !refresh.isEmpty else {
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
