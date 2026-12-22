import Foundation
import ChidoriDomain
import ChidoriServices

/// Folder rescans for external changes.
extension AppModel {
    /// Rescans every currently indexed folder with the requested policy, after
    /// looking for missing folders that came back and rescanning stale ones.
    ///
    /// Scheduled rescans may hash files and reconcile renames; folder-open
    /// rescans never hash. Rescan work runs through the actor service, off the
    /// main actor, and the browser refreshes afterward so additions, renames
    /// and missing items appear without reopening the folder.
    ///
    /// Then new folders inside chosen ones are indexed, without waiting for
    /// that. A queued or paused index job doesn't keep folders from being
    /// checked, only one that is running.
    @discardableResult
    func rescanIndexedFolders(policy: RescanPolicy) async -> Bool {
        guard !isRescanning,
              !isIndexing,
              !isChoosingIndexFolders,
              !isAddingRootFolder,
              let environment,
              let snapshot = currentSnapshot,
              snapshot.rootFolder != nil,
              snapshot.volumeStatus?.availability != .unavailable else {
            return false
        }
        if policy == .scheduled {
            return await runScheduledRescan(using: environment)
        }
        return await runFolderOpenIndexedRescan(using: environment, policy: policy)
    }

    /// Runs one scheduled pass in a task of its own, so that Stop, a folder
    /// open, or starting an index job can cancel it and wait for it to finish.
    private func runScheduledRescan(using environment: AppEnvironment) async -> Bool {
        isRescanning = true
        isScheduledRescanning = true
        rescanError = nil
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else {
                return false
            }
            var failedForVolume = false
            do {
                try await environment.indexer.rescanScheduledFolders()
                await self.loadLibrary(using: environment, refreshing: .everything)
            } catch is CancellationError {
                await self.loadLibrary(using: environment, refreshing: .everything)
            } catch {
                let mapped = self.mapRescanError(error)
                failedForVolume = mapped.isVolumeAvailabilityError
                await self.loadLibrary(using: environment, refreshing: .everything)
                self.rescanError = mapped
            }
            self.scheduledRescanTask = nil
            self.isScheduledRescanning = false
            self.isRescanning = false
            if !Task.isCancelled {
                await self.indexNewChosenFolders(using: environment)
            }
            return !failedForVolume
        }
        scheduledRescanTask = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Stops the scheduled rescan at its next safe point, keeping hashes that
    /// were already saved and leaving folder states unchanged.
    func stopScheduledRescan() async {
        guard let task = scheduledRescanTask else {
            return
        }
        task.cancel()
        _ = await task.value
    }

    /// The folder-open path for checking all indexed folders, kept separate
    /// from the scheduled pass that resets its own hashing allowance.
    private func runFolderOpenIndexedRescan(
        using environment: AppEnvironment,
        policy: RescanPolicy
    ) async -> Bool {
        isRescanning = true
        rescanError = nil
        var failedForVolume = false
        do {
            let rows = try await Task.detached(priority: .userInitiated) {
                try environment.getLibraryFolders.execute()
            }.value
            let indexedFolderIDs = rows
                .filter { $0.folder.indexState == .indexed }
                .map(\.folder.id)
            // This rescans what comes back and what is stale. Neither is in the
            // list above, because such folders aren't `indexed`.
            try await environment.indexer.rescanMissingAndStaleFolders(policy: policy)
            for folderID in indexedFolderIDs {
                try Task.checkCancellation()
                do {
                    _ = try await environment.indexer.rescanFolder(folderID, policy: policy)
                } catch CatalogError.indexStateConflict {
                    // It went missing together with a folder above it, which
                    // was rescanned first.
                    continue
                }
            }
            await loadLibrary(using: environment, refreshing: .everything)
        } catch is CancellationError {
            await loadLibrary(using: environment, refreshing: .everything)
        } catch {
            let mapped = mapRescanError(error)
            failedForVolume = mapped.isVolumeAvailabilityError
            await loadLibrary(using: environment, refreshing: .everything)
            rescanError = mapped
        }
        isRescanning = false
        await drainPendingFolderOpenRescan(using: environment)
        await indexNewChosenFolders(using: environment)
        return !failedForVolume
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
                let ran = await rescanIndexedFolders(policy: .scheduled)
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
        guard let snapshot = currentSnapshot,
              snapshot.rootFolder != nil,
              snapshot.volumeStatus?.availability != .unavailable,
              !isIndexing,
              !isChoosingIndexFolders,
              !isAddingRootFolder else {
            return
        }
        if isScheduledRescanning {
            // Opening a folder gives way ahead of the scheduled pass. The
            // hashes it already saved stay, and its folder states stay as they
            // were.
            await stopScheduledRescan()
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

    private func drainPendingFolderOpenRescan(using environment: AppEnvironment) async {
        guard let pending = pendingFolderOpenRescanID else {
            return
        }
        pendingFolderOpenRescanID = nil
        await rescanFolderOnOpen(pending, using: environment)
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
