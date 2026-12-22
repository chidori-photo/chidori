import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Resumable index job and explicit scope persistence for `CatalogDatabase`.
extension CatalogDatabase {
    /// Returns the single active (queued, running or interrupted) index job.
    ///
    /// The app asks for it several times per second while a job runs. So this
    /// reads only the job, the IDs of its folders and the root folder's ID, and
    /// not the folder tree. The writes that change a job check the whole tree.
    public func activeIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, scope_kind, status
                        FROM index_jobs
                        WHERE status IN ('queued', 'running', 'interrupted')
                        ORDER BY id
                        """
                )
                guard rows.count <= 1 else {
                    throw CatalogError.invalidStoredData
                }
                guard let row = rows.first else {
                    return nil
                }
                return try Self.decodeIndexJob(db, row: row)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Decodes one `index_jobs` row and reconstructs its explicit scope. The
    /// folders it refers to must exist, but the folder tree isn't checked.
    private static func decodeIndexJob(_ db: Database, row: Row) throws -> IndexJob {
        let id: Int64 = row["id"]
        let scopeKind: String = row["scope_kind"]
        let statusRaw: String = row["status"]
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
        return IndexJob(id: id, rootID: rootID, scope: scope, status: status)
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

    private static func requireNoActiveIndexJob(_ db: Database) throws {
        let activeRows = try Row.fetchAll(
            db,
            sql: """
                SELECT id, scope_kind, status
                FROM index_jobs
                WHERE status IN ('queued', 'running', 'interrupted')
                LIMIT 2
                """
        )
        guard activeRows.isEmpty else {
            throw CatalogError.indexJobAlreadyActive
        }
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

        try db.execute(
            sql: "INSERT INTO index_jobs (scope_kind, status) VALUES (?, ?)",
            arguments: [
                scope.isEverything ? "everything" : "folders",
                IndexJobStatus.queued.rawValue,
            ]
        )
        let jobID = db.lastInsertedRowID
        if !scope.isEverything {
            for folderID in scope.selectedFolderIDs.sorted() {
                guard try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM folders WHERE id = ?)",
                    arguments: [folderID]
                ) ?? false else {
                    throw CatalogError.folderNotFound(folderID)
                }
                try db.execute(
                    sql: "INSERT INTO index_job_folders (job_id, folder_id) VALUES (?, ?)",
                    arguments: [jobID, folderID]
                )
            }
        }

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

        return IndexJob(
            id: jobID,
            rootID: rootID,
            scope: scope,
            status: .queued
        )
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
                        SELECT id, scope_kind, status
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
                let resumed = try job.scope.folderIDsToResume(rootID: job.rootID, folders: folders)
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
                        SELECT id, scope_kind, status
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
                try Self.stopIndexingFolders(db, of: job)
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
    /// the folders in its scope. The folders it selected are deleted with it
    /// (`ON DELETE CASCADE`).
    public func abandonActiveIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.write { db in
                guard let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, scope_kind, status
                        FROM index_jobs
                        WHERE status IN ('queued', 'running', 'interrupted')
                        """
                ) else {
                    return nil
                }
                let job = try Self.decodeValidatedIndexJob(db, row: row)
                guard job.status.canBeAbandoned else {
                    throw CatalogError.indexJobAlreadyActive
                }
                try Self.stopIndexingFolders(db, of: job)
                try db.execute(sql: "DELETE FROM index_jobs WHERE id = ?", arguments: [job.id])
                return job
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Applies the stop rule to every folder a job was still indexing.
    private static func stopIndexingFolders(_ db: Database, of job: IndexJob) throws {
        let folders = try fetchFolders(db)
        let covered = try job.scope.coveredFolderIDs(rootID: job.rootID, folders: folders)
        for folder in folders where covered.contains(folder.id) && folder.indexState == .indexing {
            try stopIndexing(db, folder)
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
                        SELECT id, scope_kind, status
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
                let covered = try job.scope.coveredFolderIDs(rootID: job.rootID, folders: folders)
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
