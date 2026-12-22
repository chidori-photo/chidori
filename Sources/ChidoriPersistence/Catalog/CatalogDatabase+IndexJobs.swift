import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Resumable index job and explicit scope persistence for `CatalogDatabase`.
extension CatalogDatabase {
    /// The columns `decodeIndexJob` needs, for the `SELECT` of every job query.
    private static let indexJobColumns = "id, scope_kind, status, is_automatic"

    /// Returns the single active (queued, running or interrupted) index job.
    ///
    /// The app asks for it several times per second while a job runs. So this
    /// reads only the job, the IDs of its folders and the root folder's ID, and
    /// not the folder tree. The writes that change a job check the whole tree.
    public func activeIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.read { try Self.fetchActiveIndexJob($0) }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads the active job inside an existing transaction. A write that changes
    /// the job also checks the folder tree.
    private static func fetchActiveIndexJob(
        _ db: Database,
        isChanging: Bool = false
    ) throws -> IndexJob? {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT \(indexJobColumns)
                FROM index_jobs
                WHERE status IN ('queued', 'running', 'interrupted')
                ORDER BY id
                """
        )
        guard rows.count <= 1 else {
            throw CatalogError.invalidStoredData
        }
        return try rows.first.map { row in
            try isChanging ? decodeValidatedIndexJob(db, row: row) : decodeIndexJob(db, row: row)
        }
    }

    /// Decodes one `index_jobs` row and reconstructs its explicit scope. The
    /// folders it refers to must exist, but the folder tree isn't checked.
    private static func decodeIndexJob(_ db: Database, row: Row) throws -> IndexJob {
        let id: Int64 = row["id"]
        let scopeKind: String = row["scope_kind"]
        let statusRaw: String = row["status"]
        let isAutomatic: Bool = row["is_automatic"]
        guard id > 0, let status = IndexJobStatus(rawValue: statusRaw) else {
            throw CatalogError.invalidStoredData
        }
        // `LEFT JOIN` keeps a job folder that isn't in `folders`, with NULL as
        // its ID, which `Int64?` turns into nil.
        let folderIDs = try Int64?.fetchAll(
            db,
            sql: """
                SELECT folders.id
                FROM index_job_folders LEFT JOIN folders ON folders.id = index_job_folders.folder_id
                WHERE index_job_folders.job_id = ?
                """,
            arguments: [id]
        )
        let knownIDs = folderIDs.compactMap { $0 }
        guard knownIDs.count == folderIDs.count,
              // Every job belongs to the catalog's only root folder.
              let rootID = try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE parent_id IS NULL")
        else {
            throw CatalogError.invalidStoredData
        }
        let scope: IndexScope
        switch scopeKind {
        case "everything":
            guard knownIDs.isEmpty else {
                throw CatalogError.invalidStoredData
            }
            scope = .everything
        case "folders":
            do {
                scope = try IndexScope.folders(knownIDs)
            } catch {
                throw CatalogError.invalidStoredData
            }
        default:
            throw CatalogError.invalidStoredData
        }
        return IndexJob(id: id, rootID: rootID, scope: scope, status: status, isAutomatic: isAutomatic)
    }

    /// Decodes a job that is about to change, and checks that its scope resolves
    /// within a valid folder tree. Corruption is reported as invalid stored
    /// data, not as the caller's mistake.
    private static func decodeValidatedIndexJob(_ db: Database, row: Row) throws -> IndexJob {
        let job = try decodeIndexJob(db, row: row)
        do {
            _ = try job.scope.coveredFolderIDs(rootID: job.rootID, folders: try fetchFolders(db))
        } catch {
            throw CatalogError.invalidStoredData
        }
        return job
    }

    /// Applies a domain-planned scope and queues its job in one transaction.
    public func applyIndexScopePlan(_ plan: IndexScopePlan, scope: IndexScope) throws -> IndexJob {
        do {
            return try dbQueue.write { db in
                try Self.applyIndexScopePlan(db, plan: plan, scope: scope)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Registers missing subtree folders and queues the selected scope in one
    /// transaction, so a failure or active job leaves the folder tree
    /// unchanged.
    public func registerSubtreeFoldersAndQueueScope(
        volumeID: Int64,
        rootID: Int64,
        newFolders: [NewFolderPath],
        selectedPaths: [RelativePath]
    ) throws -> SubtreeScopeResult {
        do {
            return try dbQueue.write { db in
                try Self.requireNoActiveIndexJob(db)
                for item in newFolders {
                    guard let parentRow = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT \(Self.folderColumns)
                            FROM folders WHERE volume_id = ? AND canonical_key = ? LIMIT 1
                            """,
                        arguments: [volumeID, item.parentPath.canonicalKey]
                    ) else {
                        throw CatalogError.invalidStoredData
                    }
                    let parent = try Self.decodeFolder(parentRow)
                    guard parent.volumeID == volumeID else {
                        throw CatalogError.invalidFolder
                    }
                    _ = try Self.upsertFolder(
                        db,
                        volumeID: volumeID,
                        parentID: parent.id,
                        path: item.path,
                        indexState: .notIndexed
                    )
                }
                let folders = try Self.fetchFolders(db)
                var selectedIDs: [Int64] = []
                for selected in selectedPaths {
                    guard let folder = folders.first(where: {
                        $0.volumeID == volumeID && $0.path.canonicalKey == selected.canonicalKey
                    }) else {
                        throw CatalogError.invalidStoredData
                    }
                    selectedIDs.append(folder.id)
                }
                let scope = try IndexScope.folders(selectedIDs)
                let plan = try scope.plan(rootID: rootID, folders: folders)
                let job = try Self.applyIndexScopePlan(db, plan: plan, scope: scope)
                return SubtreeScopeResult(plan: plan, job: job)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    private static func hasActiveIndexJob(_ db: Database) throws -> Bool {
        try Row.fetchOne(
            db,
            sql: "SELECT 1 FROM index_jobs WHERE status IN ('queued', 'running', 'interrupted')"
        ) != nil
    }

    private static func requireNoActiveIndexJob(_ db: Database) throws {
        guard try !hasActiveIndexJob(db) else {
            throw CatalogError.indexJobAlreadyActive
        }
    }

    /// Stores a queued job and the folders it selects.
    private static func insertIndexJob(
        _ db: Database,
        rootID: Int64,
        scope: IndexScope,
        isAutomatic: Bool
    ) throws -> IndexJob {
        try db.execute(
            sql: "INSERT INTO index_jobs (scope_kind, status, is_automatic) VALUES (?, ?, ?)",
            arguments: [
                scope.isEverything ? "everything" : "folders",
                IndexJobStatus.queued.rawValue,
                isAutomatic,
            ]
        )
        let jobID = db.lastInsertedRowID
        for folderID in scope.selectedFolderIDs.sorted() {
            try db.execute(
                sql: "INSERT INTO index_job_folders (job_id, folder_id) VALUES (?, ?)",
                arguments: [jobID, folderID]
            )
        }
        return IndexJob(id: jobID, rootID: rootID, scope: scope, status: .queued, isAutomatic: isAutomatic)
    }

    /// Applies a validated plan and queues its job inside an existing transaction.
    private static func applyIndexScopePlan(
        _ db: Database,
        plan: IndexScopePlan,
        scope: IndexScope
    ) throws -> IndexJob {
        try plan.validateForApplication()
        try requireNoActiveIndexJob(db)
        guard let rootID = try Int64.fetchOne(
            db,
            sql: "SELECT id FROM folders WHERE parent_id IS NULL LIMIT 1"
        ) else {
            throw CatalogError.rootFolderNotFound
        }
        // Recompute scope coverage from the transaction's folder tree and
        // reject any plan that does not match it exactly.
        let folders = try fetchFolders(db)
        try plan.validate(for: scope, rootID: rootID, folders: folders)

        // `validate` has checked that every selected folder exists.
        let job = try insertIndexJob(db, rootID: rootID, scope: scope, isAutomatic: false)

        for change in plan.changes {
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT index_state FROM folders WHERE id = ? LIMIT 1",
                arguments: [change.folderID]
            ) else {
                throw CatalogError.folderNotFound(change.folderID)
            }
            let currentRaw: String = row["index_state"]
            guard let current = IndexState(rawValue: currentRaw) else {
                throw CatalogError.invalidStoredData
            }
            guard current == change.from else {
                throw CatalogError.indexStateConflict(
                    folderID: change.folderID,
                    expected: change.from,
                    actual: current
                )
            }
            // A new job tries every folder again, so an earlier failure goes.
            try db.execute(
                sql: "UPDATE folders SET index_state = ?, failure = NULL WHERE id = ?",
                arguments: [change.to.rawValue, change.folderID]
            )
        }
        // The job leaves out missing folders, but they are chosen too.
        let chosen = try scope.folderIDsWithMissing(rootID: rootID, folders: folders)
        for folder in folders where chosen.contains(folder.id) && !folder.isChosen {
            try db.execute(sql: "UPDATE folders SET is_chosen = 1 WHERE id = ?", arguments: [folder.id])
        }
        return job
    }

    /// Finds out whether any folder may need an automatic job. This runs whenever
    /// a folder is opened, so it doesn't read all folders.
    static let waitingFoldersSQL = """
        SELECT 1 FROM folders
        WHERE is_chosen = 1 AND is_missing = 0
          AND index_state IN ('notIndexed', 'stale') AND last_checked_at IS NULL
          AND failure IS NULL
        LIMIT 1
        """

    /// Returns the folders that chidori should index by itself, or nil if there
    /// are none.
    public func automaticIndexScope() throws -> IndexScope? {
        do {
            return try dbQueue.read { db in
                guard try Row.fetchOne(db, sql: Self.waitingFoldersSQL) != nil else {
                    return nil
                }
                let folders = try Self.fetchFolders(db)
                return try folders.first(where: \.isRoot).flatMap {
                    try IndexScope.automatic(rootID: $0.id, folders: folders)
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Queues an automatic job, unless another job is active or no folder needs
    /// one.
    public func queueAutomaticIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.write { db in
                let folders = try Self.fetchFolders(db)
                guard try !Self.hasActiveIndexJob(db),
                      let rootID = folders.first(where: \.isRoot)?.id,
                      let scope = try IndexScope.automatic(rootID: rootID, folders: folders) else {
                    return nil
                }
                let job = try Self.insertIndexJob(db, rootID: rootID, scope: scope, isAutomatic: true)
                let queued = try job.folderIDsToResume(in: folders)
                for var folder in folders where queued.contains(folder.id) {
                    try folder.transitionIndexState(to: .indexing)
                    try Self.saveFolderIndexState(db, folder)
                }
                return job
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Deletes an automatic job that is queued or interrupted, after applying
    /// the stop rule to its folders.
    public func discardAutomaticIndexJob() throws -> Bool {
        do {
            return try dbQueue.write { db in
                guard let job = try Self.fetchActiveIndexJob(db, isChanging: true), job.canBeReplaced else {
                    return false
                }
                try Self.deleteIndexJob(db, job, isAbandoned: false)
                return true
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Starts the earliest queued or interrupted job. Resuming an interrupted
    /// job moves the folders it still has to index back to `indexing`; folders
    /// that are already `indexed`, failed or inside a failed one stay untouched.
    public func startNextIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.write { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT \(Self.indexJobColumns)
                        FROM index_jobs
                        WHERE status IN ('queued', 'interrupted')
                        ORDER BY id
                        LIMIT 1
                        """
                )
                guard let row = rows.first else {
                    return nil
                }
                var job = try Self.decodeValidatedIndexJob(db, row: row)
                let folders = try Self.fetchFolders(db)
                let resumed = try job.folderIDsToResume(in: folders)
                for folder in folders where resumed.contains(folder.id) {
                    var updated = folder
                    try updated.transitionIndexState(to: .indexing)
                    try Self.saveFolderIndexState(db, updated)
                }
                try job.transitionStatus(to: .running)
                try db.execute(
                    sql: "UPDATE index_jobs SET status = ? WHERE id = ?",
                    arguments: [job.status.rawValue, job.id]
                )
                return job
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Interrupts the running job and applies the stop rule to the folders in
    /// its scope that are still `indexing`.
    public func interruptActiveIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.write { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT \(Self.indexJobColumns)
                        FROM index_jobs
                        WHERE status = 'running'
                        ORDER BY id
                        LIMIT 2
                        """
                )
                guard rows.count <= 1 else {
                    throw CatalogError.invalidStoredData
                }
                guard let row = rows.first else {
                    return nil
                }
                var job = try Self.decodeValidatedIndexJob(db, row: row)
                try Self.stopIndexingFolders(db, of: job, isAbandoned: false)
                try job.transitionStatus(to: .interrupted)
                try db.execute(
                    sql: "UPDATE index_jobs SET status = ? WHERE id = ?",
                    arguments: [job.status.rawValue, job.id]
                )
                return job
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Deletes the queued or interrupted job after applying the stop rule to
    /// the folders in its scope. Those it never finished are no longer chosen.
    public func abandonActiveIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.write { db in
                guard let job = try Self.fetchActiveIndexJob(db, isChanging: true) else {
                    return nil
                }
                guard job.status.canBeAbandoned else {
                    throw CatalogError.indexJobAlreadyActive
                }
                try Self.deleteIndexJob(db, job, isAbandoned: true)
                return job
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Deletes a job. The list of folders it selected is deleted with it
    /// (`ON DELETE CASCADE`), but not the folders.
    private static func deleteIndexJob(_ db: Database, _ job: IndexJob, isAbandoned: Bool) throws {
        try stopIndexingFolders(db, of: job, isAbandoned: isAbandoned)
        try db.execute(sql: "DELETE FROM index_jobs WHERE id = ?", arguments: [job.id])
    }

    /// Applies the stop rule to every folder a job was still indexing.
    private static func stopIndexingFolders(_ db: Database, of job: IndexJob, isAbandoned: Bool) throws {
        let stopped = try job.foldersAfterStopping(in: fetchFolders(db), isAbandoned: isAbandoned) {
            try hasItems(db, inFolder: $0)
        }
        for folder in stopped {
            try saveFolderIndexState(db, folder)
        }
    }

    /// Completes the running job once no folder in its scope is still
    /// `indexing`. Folders that failed don't hold it up.
    public func completeActiveIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.write { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT \(Self.indexJobColumns)
                        FROM index_jobs
                        WHERE status = 'running'
                        ORDER BY id
                        LIMIT 2
                        """
                )
                guard rows.count <= 1 else {
                    throw CatalogError.invalidStoredData
                }
                guard let row = rows.first else {
                    return nil
                }
                var job = try Self.decodeValidatedIndexJob(db, row: row)
                let folders = try Self.fetchFolders(db)
                let covered = try job.coveredFolderIDs(in: folders)
                var states: [Int64: IndexState] = [:]
                for folder in folders {
                    states[folder.id] = folder.indexState
                }
                guard !covered.contains(where: { states[$0] == .indexing }) else {
                    throw CatalogError.indexScopeIncomplete
                }
                try job.transitionStatus(to: .completed)
                try db.execute(
                    sql: "UPDATE index_jobs SET status = ? WHERE id = ?",
                    arguments: [job.status.rawValue, job.id]
                )
                return job
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

}
