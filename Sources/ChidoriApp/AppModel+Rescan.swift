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
    func rescanIndexedFolders(policy: RescanPolicy) async {
        guard !isRescanning,
              !isIndexing,
              !isChoosingIndexFolders,
              !isAddingRootFolder,
              let environment,
              let snapshot = currentSnapshot,
              snapshot.rootFolder != nil,
              snapshot.volumeStatus?.availability != .unavailable,
              snapshot.coverage?.activeJob == nil else {
            return
        }
        isRescanning = true
        indexingError = nil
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
            indexingError = mapIndexingError(error)
            await loadLibrary(using: environment, forceBrowserRefresh: true)
        }
        isRescanning = false
        await drainPendingFolderOpenRescan(using: environment)
    }

    /// Runs periodic scheduled rescans while the library window is active.
    func runScheduledRescans() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: scheduledRescanInterval)
            } catch {
                return
            }
            guard !Task.isCancelled else {
                return
            }
            await rescanIndexedFolders(policy: .scheduled)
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
            var cancelled = false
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
                    indexingError = mapIndexingError(error)
                }
            } catch {
                indexingError = mapIndexingError(error)
            }
            await loadLibrary(using: environment, forceBrowserRefresh: true)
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
}
