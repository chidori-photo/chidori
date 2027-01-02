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
            guard try environment.chooseIndexScope.executeFailed() != nil else {
                // Nothing to try again, so only reload what is shown.
                throw CancellationError()
            }
            return nil
        }
    }

    /// Queues and runs one folder that couldn't be read, and what was skipped
    /// inside it.
    func retryFolder(_ folderID: Int64) async {
        await runIndexing { environment in
            guard try environment.chooseIndexScope.executeFailed(onlyFolderID: folderID) != nil else {
                // Nothing to try again, so only reload what is shown.
                throw CancellationError()
            }
            return nil
        }
    }

    /// Deletes the queued or paused job, so that another one can be started.
    /// What it has already indexed stays.
    func abandonIndexing() async {
        guard let environment else {
            return
        }
        await makeWayForIndexing {
            // Whatever stopped the job no longer matters.
            indexingError = nil
            do {
                _ = try await environment.indexer.abandonJob()
            } catch {
                indexingError = mapIndexingError(error)
            }
            await loadLibrary(using: environment)
            return true
        }
    }

    /// Queues and runs one job for known folders and everything inside them.
    /// - Parameter again: Whether folders that are indexed already are read again.
    ///   Otherwise only what is left in them is indexed.
    func indexFolders(_ folderIDs: [Int64], again: Bool = false) async {
        await runIndexing { environment in
            let scope = try IndexScope.folders(folderIDs)
            if again {
                _ = try environment.chooseIndexScope.execute(scope)
            } else {
                _ = try environment.chooseIndexScope.executeRemaining(scope)
            }
            return nil
        }
    }

    /// Opens the native multi-folder picker in the root folder, resolves chosen
    /// subfolders under it, and queues them as the explicit scope before
    /// indexing. The one indexed first opens, so its photos appear.
    func chooseFoldersToIndex() async {
        guard let environment, let changeChecks else {
            return
        }
        guard libraryWork.begin(.choosingIndexFolders) else {
            return
        }
        // A check of all folders goes on while the user chooses.
        let paths = await changeChecks.during(.choosingFolders) {
            await askForFoldersToIndex(using: environment)
        }
        libraryWork.end(.choosingIndexFolders)
        guard let paths, !paths.isEmpty else {
            return
        }
        await runIndexing { environment in
            let resolver = environment.folderLocationResolver
            var locations: [FolderLocation] = []
            locations.reserveCapacity(paths.count)
            for path in paths {
                locations.append(try resolver.location(forFolderAtPath: path))
            }
            let plan = try environment.chooseIndexSubtrees.execute(locations)
            let queuedIDs = Set(plan.changes.map(\.folderID))
            return try environment.catalogStore.folders()
                .filter { queuedIDs.contains($0.id) }
                .min { $0.path.isBeforeInTree($1.path) }?.id
        }
    }

    /// Returns the paths that the user chose, or none if they canceled or there is
    /// nothing to choose from.
    private func askForFoldersToIndex(using environment: AppEnvironment) async -> [String] {
        do {
            guard let rootPath = try await environment.getVolumeStatus.rootFolderPath() else {
                indexingError = .volumeUnavailable
                await loadLibrary(using: environment)
                return []
            }
            return folderPicker.chooseFolders(
                inside: URL(fileURLWithPath: rootPath, isDirectory: true)
            ).map(\.path)
        } catch NASReadError.timedOut {
            // Not "isn't mounted", which nobody knows. If the volume was last seen as there, a
            // connection check finds out whether the NAS answers, and the volume message says
            // it. If it was last seen as unmounted, the window says that already, and the check
            // waits until it is mounted.
            suspectNAS()
            return []
        } catch {
            indexingError = mapIndexingError(error)
            return []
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

    /// Starts indexing new folders inside chosen ones, if there are any and
    /// nothing else is going on. It doesn't wait for the job to finish.
    ///
    /// Call it after a rescan. If that failed because of the volume or a missing
    /// tool, indexing would fail too and leave a paused job behind.
    ///
    /// Returns the task that asks for the job and runs it, or nil if there is nothing
    /// to index. Only tests wait for it.
    @discardableResult
    func indexNewChosenFolders(using environment: AppEnvironment) async -> Task<Void, Never>? {
        guard !Task.isCancelled, rescanError == nil || rescanError == .failed else {
            return nil
        }
        // Only a look, so that the window doesn't show indexing for a moment
        // whenever a folder is opened. If it fails, the next rescan tries again.
        let hasNewFolders = try? await environment.indexer.hasNewChosenFolders()
        guard hasNewFolders == true else {
            return nil
        }
        // `Task` starts the work and returns at once. The job is queued only when
        // the work has begun, so if the user is faster, nothing is left behind.
        return Task {
            await changeChecks?.during(.automaticIndexJob) {
                await runJob(using: environment) { environment in
                    try await environment.indexer.queueAutomaticJob() == nil ? .nothing : .queued
                }
            }
        }
    }

    /// Runs the next index job for the user. `choose` queues it first and
    /// returns the folder to open, or nil to stay in the current one.
    private func runIndexing(
        choose: (@Sendable (AppEnvironment) async throws -> Int64?)?
    ) async {
        guard let environment else {
            return
        }
        let hasFinished = await makeWayForIndexing {
            await runJob(using: environment, isUsers: true) { environment in
                guard let choose else {
                    return .queued
                }
                try await environment.indexer.interruptLeftoverAutomaticJob()
                return .chosen(folderToOpen: try await choose(environment))
            }
        }
        if hasFinished {
            forgetOutage()
            // New folders had to wait for this job.
            await indexNewChosenFolders(using: environment)
        }
    }

    /// Does index work of the user's while a check of all folders makes way. Returns
    /// what `work` returned, or false if something else is going on. If that only
    /// started while this was waiting, the action was offered, so the user is told why
    /// nothing happens.
    @discardableResult
    private func makeWayForIndexing(_ work: () async -> Bool) async -> Bool {
        guard let changeChecks, libraryWork.allows(.indexJob) else {
            return false
        }
        let result = await changeChecks.during(.usersIndexJob) {
            guard libraryWork.allows(.indexJob) else {
                indexingError = .busy
                return false
            }
            return await work()
        }
        return result == true
    }

    /// What there is to do after queuing a job.
    private enum QueuedWork {
        case nothing
        /// The active job continues what is known already.
        case queued
        /// The user chose folders, so the window shows them before the job starts.
        case chosen(folderToOpen: Int64?)
    }

    /// Queues a job with `queue` and runs it, unless something else is going on.
    /// Returns whether a job was completed.
    @discardableResult
    private func runJob(
        using environment: AppEnvironment,
        isUsers: Bool = false,
        queue: @escaping @Sendable (AppEnvironment) async throws -> QueuedWork
    ) async -> Bool {
        guard libraryWork.begin(.indexing) else {
            return false
        }
        cancelRequested = false
        let wasDisconnected = indexingError == .volumeDisconnected
        if isUsers {
            indexingError = nil
            finishedIndexing = nil
        }
        var hasFailedUnexpectedly = false
        defer {
            activeIndexTask = nil
            cancelRequested = false
            indexProgress = nil
            if hasFailedUnexpectedly {
                // The job can be resumed, but nobody paused it, and chidori has no reason to
                // call it paused. So its bar goes, and doesn't come back as a paused one.
                dockProgress?.show(.over)
            }
            libraryWork.end(.indexing)
        }

        do {
            let selectionAtStart = selectionGeneration
            let work = try await Task.detached(priority: .userInitiated) {
                try await queue(environment)
            }.value
            switch work {
            case .nothing:
                return false
            case .queued:
                // An automatic job only turned out to exist now.
                finishedIndexing = nil
            case .chosen(let folderToOpen):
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
            // Also after a pause or an error. Balances a random order if most of it is new, and
            // completes a sorted one.
            refreshOrder(.indexingEnded)
            // Only this is an error of the job itself. Whatever else fails, such as choosing
            // folders while it is paused, leaves the job as it was.
            if case .failure(let error) = result, !(error is CancellationError) {
                hasFailedUnexpectedly = [.failed, .interruptionFailed].contains(mapIndexingError(error))
            }
            let report = try result.get()
            await loadLibrary(using: environment)
            // An earlier message can outlast an automatic job, and only one of
            // the two is shown. One about a disconnect no longer applies,
            // because the job couldn't have finished without the volume.
            // `loadLibrary` clears the one about a volume that isn't mounted.
            if report != nil, indexingError == .volumeDisconnected {
                indexingError = nil
            }
            if indexingError == nil {
                finishedIndexing = report
            }
            return report != nil
        } catch is CancellationError {
            await loadLibrary(using: environment)
            return false
        } catch {
            let mapped = mapIndexingError(error)
            if mapped == .volumeDisconnected {
                suspectNAS()
            }
            // Without a volume the job didn't resume, so the message about the
            // earlier disconnect still applies. `.volumeUnavailable` would
            // disappear as soon as the volume is back.
            let shown = wasDisconnected && mapped == .volumeUnavailable
                ? IndexingActionError.volumeDisconnected
                : mapped
            // chidori tries again by itself after every check. The same message is
            // still there then, so it isn't news. A job of the user's removed it above.
            if indexingError != shown {
                indexingError = shown
            }
            await loadLibrary(using: environment)
            return false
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
                self?.refreshOrder(.whileIndexing)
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
            case .interruptionFailed:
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
