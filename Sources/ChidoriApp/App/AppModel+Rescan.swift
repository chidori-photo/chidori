import Foundation
import ChidoriDomain
import ChidoriServices

/// Folder rescans for external changes.
extension AppModel {
    /// Rescans every currently indexed folder with the requested policy.
    ///
    /// Scheduled rescans may hash files and reconcile renames; folder-open
    /// rescans never hash. Rescan work runs through the actor service, off the
    /// main actor, and the browser refreshes afterward so additions, renames
    /// and missing items appear without reopening the folder.
    @discardableResult
    func rescanIndexedFolders(policy: RescanPolicy) async -> Bool {
        guard !isRescanning,
              !isIndexing,
              !isChoosingIndexFolders,
              !isAddingRootFolder,
              let environment,
              let snapshot = currentSnapshot,
              snapshot.rootFolder != nil,
              snapshot.volumeStatus?.availability != .unavailable,
              snapshot.coverage?.activeJob == nil else {
            return false
        }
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
            for folderID in indexedFolderIDs {
                try Task.checkCancellation()
                _ = try await environment.indexer.rescanFolder(folderID, policy: policy)
            }
            await loadLibrary(using: environment, forceBrowserRefresh: true)
        } catch is CancellationError {
            await loadLibrary(using: environment, forceBrowserRefresh: true)
        } catch {
            let mapped = mapRescanError(error)
            failedForVolume = mapped.isVolumeAvailabilityError
            await loadLibrary(using: environment, forceBrowserRefresh: true)
            rescanError = mapped
        }
        isRescanning = false
        await drainPendingFolderOpenRescan(using: environment)
        return !failedForVolume
    }

    /// Runs periodic scheduled rescans while the library window is active.
    ///
    /// A due rescan that is skipped because a folder-open rescan, an index job
    /// or an unavailable volume is blocking it retries shortly instead of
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

    /// Refreshes one indexed folder after it is opened, without hashing.
    ///
    /// If another rescan is already running, the newest folder request is
    /// remembered and handled when that rescan finishes.
    func rescanFolderOnOpen(_ folderID: Int64, using environment: AppEnvironment) async {
        guard let snapshot = currentSnapshot,
              snapshot.rootFolder != nil,
              snapshot.volumeStatus?.availability != .unavailable,
              snapshot.coverage?.activeJob == nil,
              !isIndexing,
              !isChoosingIndexFolders,
              !isAddingRootFolder else {
            return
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
            do {
                try Task.checkCancellation()
                _ = try await environment.indexer.rescanFolder(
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
            await loadLibrary(using: environment, forceBrowserRefresh: true)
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
