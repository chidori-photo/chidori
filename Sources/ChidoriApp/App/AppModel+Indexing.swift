import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Background indexing actions, polling and error mapping for `AppModel`.
extension AppModel {
    /// Queues a whole-root job and runs it in the background.
    func indexEverything() async {
        await runIndexing { environment in
            _ = try environment.chooseIndexScope.execute(.everything)
            return nil
        }
    }

    /// Resumes the active queued or interrupted job without changing its scope.
    func resumeIndexing() async {
        await runIndexing(choose: nil)
    }

    /// Queues and runs only folders that are not indexed yet or are stale.
    func indexRemaining() async {
        await runIndexing { environment in
            _ = try environment.chooseIndexScope.executeRemaining()
            return nil
        }
    }

    /// Queues and runs the folders that couldn't be read.
    func retryFailedFolders() async {
        await runIndexing { environment in
            _ = try environment.chooseIndexScope.executeFailed()
            return nil
        }
    }

    /// Deletes the queued or paused job, so that another one can be started.
    /// What it has already indexed stays.
    func abandonIndexing() async {
        guard !isIndexing, !isChoosingIndexFolders, !isAddingRootFolder, !isRescanning, let environment else {
            return
        }
        // Whatever stopped the job no longer matters.
        indexingError = nil
        do {
            _ = try await environment.indexer.abandonJob()
        } catch {
            indexingError = mapIndexingError(error)
        }
        await loadLibrary(using: environment)
    }

    /// Queues and runs one known folder subtree.
    func indexFolder(_ folderID: Int64) async {
        await runIndexing { environment in
            let scope = try IndexScope.folders([folderID])
            _ = try environment.chooseIndexScope.execute(scope)
            return nil
        }
    }

    /// Opens the native multi-folder picker in the root folder, resolves chosen
    /// subfolders under it, and queues them as the explicit scope before
    /// indexing. The one indexed first opens, so its photos appear.
    func chooseFoldersToIndex() async {
        guard !isIndexing, !isChoosingIndexFolders, !isAddingRootFolder, !isRescanning, let environment else {
            return
        }
        isChoosingIndexFolders = true
        let urls: [URL]
        do {
            // `defer` runs when the `do` block ends, also after an error.
            defer { isChoosingIndexFolders = false }
            guard let rootPath = try await environment.getVolumeStatus.rootFolderPath() else {
                indexingError = .volumeUnavailable
                await loadLibrary(using: environment)
                return
            }
            urls = folderPicker.chooseFolders(
                inside: URL(fileURLWithPath: rootPath, isDirectory: true)
            )
        } catch {
            indexingError = mapIndexingError(error)
            return
        }
        guard !urls.isEmpty else {
            return
        }
        let paths = urls.map(\.path)
        await runIndexing { environment in
            let resolver = environment.folderLocationResolver
            var locations: [FolderLocation] = []
            locations.reserveCapacity(paths.count)
            for path in paths {
                locations.append(try resolver.location(forFolderAtPath: path))
            }
            let plan = try environment.chooseIndexSubtrees.execute(locations)
            // A job starts with the lowest ID.
            return plan.changes.map(\.folderID).min()
        }
    }

    /// Asks the running index job to pause; the catalog interrupts it so it can
    /// resume later.
    ///
    /// If the scope write is still in flight, the queued job is kept and shown
    /// as queued/resumable instead of being started.
    func cancelIndexing() {
        cancelRequested = true
        activeIndexTask?.cancel()
    }

    /// Removes the message about the finished job at the user's request.
    func dismissFinishedIndexing() {
        finishedIndexing = nil
    }

    /// Removes the indexing message at the user's request.
    func dismissIndexingError() {
        indexingError = nil
    }

    /// Runs the next index job. `choose` queues it first and returns the folder
    /// to open, or nil to stay in the current one.
    private func runIndexing(
        choose: (@Sendable (AppEnvironment) throws -> Int64?)?
    ) async {
        guard !isIndexing, !isChoosingIndexFolders, !isAddingRootFolder, !isRescanning, let environment else {
            return
        }
        isIndexing = true
        finishedIndexing = nil
        cancelRequested = false
        let wasDisconnected = indexingError == .volumeDisconnected
        indexingError = nil
        defer {
            activeIndexTask = nil
            cancelRequested = false
            indexProgress = nil
            isIndexing = false
        }

        do {
            if let choose {
                let selectionAtStart = selectionGeneration
                let folderToOpen = try await Task.detached(priority: .userInitiated) {
                    try choose(environment)
                }.value
                // Publish the queued scope before starting so the panel can
                // already show queued coverage and job status.
                await loadLibrary(using: environment)
                // A folder the user opened in the meantime stays open.
                if let folderToOpen, selectionGeneration == selectionAtStart {
                    await selectFolder(folderToOpen)
                }
            }
            // A pause requested while the picker or scope write was in flight
            // must not start the job afterwards.
            if cancelRequested {
                throw CancellationError()
            }
            try Task.checkCancellation()
            let task = Task.detached(priority: .userInitiated) {
                try await environment.indexer.runNextJob()
            }
            activeIndexTask = task
            let poller = startProgressPolling(using: environment)
            // `result` waits like `value`, but doesn't throw, so polling always
            // ends here. A refresh that is still running needs no waiting:
            // `loadLibrary` drops its result once a newer one has started.
            let result = await task.result
            poller.cancel()
            let report = try result.get()
            await loadLibrary(using: environment)
            finishedIndexing = report
        } catch is CancellationError {
            await loadLibrary(using: environment)
        } catch {
            let mapped = mapIndexingError(error)
            // Without a volume the job didn't resume, so the message about the
            // earlier disconnect still applies. `.volumeUnavailable` would
            // disappear as soon as the volume is back.
            indexingError = wasDisconnected && mapped == .volumeUnavailable
                ? .volumeDisconnected
                : mapped
            await loadLibrary(using: environment)
        }
    }

    /// Polls the catalog off the main actor while a job runs so coverage and
    /// folder counts update live without rewalking or blocking the window. The
    /// folder list follows less often; see `folderListInterval`.
    private func startProgressPolling(using environment: AppEnvironment) -> Task<Void, Never> {
        let interval = pollInterval
        return Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    break
                }
                guard !Task.isCancelled else {
                    break
                }
                self?.indexProgress = environment.indexer.progress
                await self?.loadLibrary(using: environment, isProgressPoll: true)
            }
        }
    }

    func mapIndexingError(_ error: Error) -> IndexingActionError {
        if let locationError = error as? FolderLocationError {
            return .folderLocation(locationError)
        }
        if let subtreeError = error as? IndexSubtreeError {
            switch subtreeError {
            case .volumeMismatch:
                return .volumeMismatch
            case .notUnderRoot:
                return .notUnderRoot
            case .noFoldersSelected, .rootFolderSelected:
                return .invalidSelection
            case .folderMissing:
                return .folderMissing
            }
        }
        if let indexing = error as? IndexingError {
            switch indexing {
            case .volumeUnavailable:
                return .volumeUnavailable
            case .volumeDisconnected:
                return .volumeDisconnected
            case .tooManyFolderFailures:
                return .tooManyFolderFailures
            case .imageDecoderUnavailable:
                return .decoderUnavailable
            case .interruptionFailed, .staleUpdateFailed:
                return .interruptionFailed
            case .fileSystemFailure:
                return .failed
            }
        }
        if let catalogError = error as? CatalogError {
            switch catalogError {
            case .indexJobAlreadyActive:
                return .jobAlreadyActive
            default:
                return .failed
            }
        }
        return .failed
    }
}
