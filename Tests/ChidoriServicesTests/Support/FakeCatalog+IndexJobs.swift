import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

// Test-only fake: single-threaded use in tests; the real adapter uses GRDB's

extension FakeCatalog {
    func activeIndexJob() throws -> IndexJob? {
        let active = jobs.values.filter { $0.status != .completed }.sorted { $0.id < $1.id }
        guard active.count <= 1 else {
            throw CatalogError.invalidStoredData
        }
        return active.first
    }

    func applyIndexScopePlan(_ plan: IndexScopePlan, scope: IndexScope) throws -> IndexJob {
        try plan.validateForApplication()
        guard try activeIndexJob() == nil else {
            throw CatalogError.indexJobAlreadyActive
        }
        guard let root = storedFolders.values.first(where: { $0.parentID == nil }) else {
            throw CatalogError.rootFolderNotFound
        }
        let folders = storedFolders.values.sorted { $0.id < $1.id }
        try plan.validate(for: scope, rootID: root.id, folders: folders)

        var updated = storedFolders
        for change in plan.changes {
            guard let current = updated[change.folderID] else {
                throw CatalogError.folderNotFound(change.folderID)
            }
            guard current.indexState == change.from else {
                throw CatalogError.indexStateConflict(
                    folderID: change.folderID,
                    expected: change.from,
                    actual: current.indexState
                )
            }
            var folder = current
            try folder.transitionIndexState(to: change.to)
            updated[change.folderID] = folder
        }

        for id in try scope.folderIDsWithMissing(rootID: root.id, folders: folders) {
            updated[id]?.choose()
        }

        let job = IndexJob(id: nextJobID, rootID: root.id, scope: scope, status: .queued)
        nextJobID += 1
        storedFolders = updated
        jobs[job.id] = job
        return job
    }

    func registerSubtreeFoldersAndQueueScope(
        volumeID: Int64,
        rootID: Int64,
        newFolders: [NewFolderPath],
        selectedPaths: [RelativePath]
    ) throws -> SubtreeScopeResult {
        let savedFolders = storedFolders
        let savedNextFolderID = nextFolderID
        let savedJobs = jobs
        let savedNextJobID = nextJobID
        do {
            guard try activeIndexJob() == nil else {
                throw CatalogError.indexJobAlreadyActive
            }
            for item in newFolders {
                guard let parent = storedFolders.values.first(where: {
                    $0.volumeID == volumeID && $0.path.canonicalKey == item.parentPath.canonicalKey
                }) else {
                    throw CatalogError.invalidStoredData
                }
                _ = try upsertFolder(
                    volumeID: volumeID,
                    parentID: parent.id,
                    path: item.path,
                    indexState: .notIndexed
                )
            }
            var ids: [Int64] = []
            for selected in selectedPaths {
                guard let folder = storedFolders.values.first(where: {
                    $0.volumeID == volumeID && $0.path.canonicalKey == selected.canonicalKey
                }) else {
                    throw CatalogError.invalidStoredData
                }
                ids.append(folder.id)
            }
            let scope = try IndexScope.folders(ids)
            let folders = storedFolders.values.sorted { $0.id < $1.id }
            let plan = try scope.plan(rootID: rootID, folders: folders)
            let job = try applyIndexScopePlan(plan, scope: scope)
            return SubtreeScopeResult(plan: plan, job: job)
        } catch {
            storedFolders = savedFolders
            nextFolderID = savedNextFolderID
            jobs = savedJobs
            nextJobID = savedNextJobID
            throw error
        }
    }

    func queueAutomaticIndexJob() throws -> IndexJob? {
        guard try activeIndexJob() == nil, let scope = try automaticIndexScope() else {
            return nil
        }
        let job = IndexJob(id: nextJobID, rootID: 1, scope: scope, status: .queued, isAutomatic: true)
        nextJobID += 1
        for id in try job.folderIDsToResume(in: folders()) {
            try storedFolders[id]?.transitionIndexState(to: .indexing)
        }
        jobs[job.id] = job
        return job
    }

    func discardAutomaticIndexJob() throws -> Bool {
        guard let job = try activeIndexJob(), job.canBeReplaced else {
            return false
        }
        storedFolders = try foldersAfterStopping(job, isAbandoned: false)
        jobs[job.id] = nil
        return true
    }

    func startNextIndexJob() throws -> IndexJob? {
        guard let job = jobs.values
            .filter({ $0.status == .queued || $0.status == .interrupted })
            .sorted(by: { $0.id < $1.id })
            .first
        else {
            return nil
        }
        var updatedJob = job
        let folders = storedFolders.values.sorted { $0.id < $1.id }
        let resumed = try job.folderIDsToResume(in: folders)
        var updatedFolders = storedFolders
        for folder in folders where resumed.contains(folder.id) {
            var changed = folder
            try changed.transitionIndexState(to: .indexing)
            updatedFolders[folder.id] = changed
        }
        try updatedJob.transitionStatus(to: .running)
        storedFolders = updatedFolders
        jobs[job.id] = updatedJob
        return updatedJob
    }

    func interruptActiveIndexJob() throws -> IndexJob? {
        let running = jobs.values.filter { $0.status == .running }.sorted { $0.id < $1.id }
        guard running.count <= 1 else {
            throw CatalogError.invalidStoredData
        }
        guard let job = running.first else {
            return nil
        }
        let updatedFolders = try foldersAfterStopping(job, isAbandoned: false)
        var updatedJob = job
        try updatedJob.transitionStatus(to: .interrupted)
        storedFolders = updatedFolders
        jobs[job.id] = updatedJob
        return updatedJob
    }

    func abandonActiveIndexJob() throws -> IndexJob? {
        guard let job = try activeIndexJob() else {
            return nil
        }
        guard job.status.canBeAbandoned else {
            throw CatalogError.indexJobAlreadyActive
        }
        storedFolders = try foldersAfterStopping(job, isAbandoned: true)
        jobs[job.id] = nil
        return job
    }

    private func foldersAfterStopping(_ job: IndexJob, isAbandoned: Bool) throws -> [Int64: Folder] {
        var updatedFolders = storedFolders
        for folder in try job.foldersAfterStopping(
            in: folders(),
            isAbandoned: isAbandoned,
            hasItems: hasItems
        ) {
            updatedFolders[folder.id] = folder
        }
        return updatedFolders
    }

    func hasItems(inFolder folderID: Int64) -> Bool {
        storedMediaItems.values.contains { $0.folderID == folderID }
    }

    func completeActiveIndexJob() throws -> IndexJob? {
        let running = jobs.values.filter { $0.status == .running }.sorted { $0.id < $1.id }
        guard running.count <= 1 else {
            throw CatalogError.invalidStoredData
        }
        guard let job = running.first else {
            return nil
        }
        let folders = storedFolders.values.sorted { $0.id < $1.id }
        let covered = try job.coveredFolderIDs(in: folders)
        var states: [Int64: IndexState] = [:]
        for folder in folders {
            states[folder.id] = folder.indexState
        }
        guard !covered.contains(where: { states[$0] == .indexing }) else {
            throw CatalogError.indexScopeIncomplete
        }
        var updatedJob = job
        try updatedJob.transitionStatus(to: .completed)
        jobs[job.id] = updatedJob
        return updatedJob
    }

    func markFolderIndexed(folderID: Int64, checkedAt: Int64) throws -> Folder {
        guard var folder = storedFolders[folderID] else {
            throw CatalogError.folderNotFound(folderID)
        }
        try folder.finishIndexing(at: checkedAt)
        storedFolders[folderID] = folder
        return folder
    }

    func recordFolderCheck(folderID: Int64, checkedAt: Int64) throws -> Folder {
        guard var folder = storedFolders[folderID] else {
            throw CatalogError.folderNotFound(folderID)
        }
        try folder.recordRescan(at: checkedAt)
        storedFolders[folderID] = folder
        return folder
    }

    func recordScheduledRescan(volumeID: Int64, at time: Int64, isComplete: Bool) throws {
        lastRescanAt[volumeID] = time
        if isComplete { followedMissingIDs = Set(storedMediaItems.values.filter(\.isMissing).map(\.id)) }
    }

    func missingItemIDsToFollow(inFolders folderIDs: [Int64]) throws -> [Int64] {
        storedMediaItems.values.filter { item in
            folderIDs.contains(item.folderID) && item.isMissing && item.isAnnotated && item.contentFingerprint != nil
                && !followedMissingIDs.contains(item.id)
        }.map(\.id)
    }

    func lastScheduledRescanAt(volumeID: Int64) throws -> Int64? {
        lastRescanAt[volumeID]
    }

    func recordFolderFailure(folderID: Int64, failure: FolderFailure) throws -> Set<Int64> {
        guard var folder = storedFolders[folderID] else {
            throw CatalogError.folderNotFound(folderID)
        }
        try folder.failIndexing(failure, hasItems: hasItems(inFolder: folderID))
        let inside = storedFolders.values.filter {
            $0.path.isInside(folder.path) && $0.indexState == .indexing
        }
        storedFolders[folderID] = folder
        for subfolder in inside {
            var stopped = subfolder
            try stopped.stopIndexing(hasItems: hasItems(inFolder: subfolder.id))
            storedFolders[subfolder.id] = stopped
        }
        return Set(inside.map(\.id))
    }
}
