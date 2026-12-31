import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Resumable index job and explicit scope persistence for `CatalogDatabase`.
///
/// A job can cover all folders. Reading and checking these takes a good part of a second, and so does
/// writing them, but the catalog has one writer, and a label waits for whatever writes before it. So
/// whatever changes a job (decision 0017, section 9):
/// - reads and checks the folder tree first, without the writer. A damaged one stops it there.
/// - then changes a few folders at a time (`changeFolders`), and others can write in between.
/// - saves the job at such a moment that it can go on if chidori quits before the end.
///
/// `jobChanges` lets only one of them run at a time.
extension CatalogDatabase {
    /// The columns `decodeIndexJob` needs, for the `SELECT` of every job query.
    private static let indexJobColumns = "id, scope_kind, status, is_automatic"

    /// Returns the single active (queued, running or interrupted) index job.
    ///
    /// The app asks for it several times per second while a job runs. So this
    /// reads only the job, the IDs of its folders and the root folder's ID, and
    /// not the folder tree. What changes a job checks the whole tree.
    public func activeIndexJob() throws -> IndexJob? {
        try readCatalog { try Self.fetchActiveIndexJob($0) }
    }

    /// Reads the active job inside an existing transaction.
    static func fetchActiveIndexJob(_ db: Database) throws -> IndexJob? {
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
        return try rows.first.map { try decodeIndexJob(db, row: $0) }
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
        do {
            return try IndexJob(id: id, rootID: rootID, scope: scope, status: status, isAutomatic: isAutomatic)
        } catch {
            throw CatalogError.invalidStoredData
        }
    }

    /// The active job, if it is the wanted one, and all folders as they are at the same moment.
    /// Otherwise nil, without reading the folders.
    private func activeIndexJobWithFolders(
        where isWanted: (IndexJob) throws -> Bool
    ) throws -> (job: IndexJob, folders: [Folder])? {
        try readCatalog { db in
            guard let job = try Self.fetchActiveIndexJob(db), try isWanted(job) else {
                return nil
            }
            return (job, try Self.fetchFolders(db))
        }
    }

    /// So few that a label isn't held up, and so many that all of them don't take long.
    private static let foldersPerStep = 500

    /// Changes many folders, a few in each transaction.
    ///
    /// Each folder is read again right before it changes, because somebody else can have changed it
    /// since `folders` were read. If this fails or chidori quits, some of the folders have changed
    /// and the others haven't.
    private func changeFolders(_ changes: FolderChanges, of folders: [Folder]) throws {
        let ids = try changes.folderIDs(changedIn: folders)
        // Knowing the path of the folder that each one is in saves a third of the time.
        let paths = ids.isEmpty ? [:] : Dictionary(uniqueKeysWithValues: folders.lazy.map { ($0.id, $0.path) })
        for start in stride(from: 0, to: ids.count, by: Self.foldersPerStep) {
            let step = Array(ids[start..<min(start + Self.foldersPerStep, ids.count)])
            try writeCatalog { db in
                let rows = try Row.fetchAll(
                    db.cachedStatement(sql: """
                        SELECT \(Self.folderColumns)
                        FROM folders WHERE id IN (SELECT value FROM json_each(?))
                        """),
                    arguments: [try Self.json(step)]
                )
                for row in rows {
                    let parentID: Int64? = row["parent_id"]
                    let folder = try Self.decodeFolder(row, parentPath: parentID.flatMap { paths[$0] })
                    var changed = folder
                    try changes.apply(to: &changed) { try Self.hasItems(db, inFolder: folder.id) }
                    if changed != folder {
                        try Self.saveFolderIndexState(db, changed)
                    }
                }
            }
        }
    }

    private func saveStatus(of job: IndexJob) throws {
        try writeCatalog { db in
            try db.execute(
                sql: "UPDATE index_jobs SET status = ? WHERE id = ?",
                arguments: [job.status.rawValue, job.id]
            )
        }
    }

    /// Applies a domain-planned scope and queues its job.
    public func applyIndexScopePlan(_ plan: IndexScopePlan, scope: IndexScope) throws -> IndexJob {
        try jobChanges.withLock { _ in
            try plan.validateForApplication()
            return try queue(plan, scope: scope, folders: try foldersWithoutActiveJob())
        }
    }

    /// Registers missing subtree folders and queues the selected scope. An invalid
    /// selection or an active job leaves the folder tree unchanged.
    public func registerSubtreeFoldersAndQueueScope(
        volumeID: Int64,
        rootID: Int64,
        newFolders: [NewFolderPath],
        selectedPaths: [RelativePath]
    ) throws -> SubtreeScopeResult {
        try jobChanges.withLock { _ in
            var folders = try foldersWithoutActiveJob()
            // Checks the folder tree before it gets new folders.
            _ = try IndexScope.everything.coveredFolderIDs(rootID: rootID, folders: folders)
            let selectedIDs = try writeCatalog { db in
                for item in newFolders {
                    guard let parent = try Self.fetchFolder(db, at: item.parentPath, volumeID: volumeID) else {
                        throw CatalogError.invalidStoredData
                    }
                    _ = try Self.upsertFolder(
                        db,
                        volumeID: volumeID,
                        parentID: parent.id,
                        path: item.path,
                        foundBy: .other
                    )
                }
                return try selectedPaths.map { path in
                    guard let folder = try Self.fetchFolder(db, at: path, volumeID: volumeID) else {
                        throw CatalogError.invalidStoredData
                    }
                    return folder.id
                }
            }
            if !newFolders.isEmpty {
                folders = try self.folders()
            }
            let scope = try IndexScope.folders(selectedIDs)
            let plan = try scope.plan(rootID: rootID, folders: folders)
            return SubtreeScopeResult(plan: plan, job: try queue(plan, scope: scope, folders: folders))
        }
    }

    private static func fetchFolder(_ db: Database, at path: RelativePath, volumeID: Int64) throws -> Folder? {
        try Row.fetchOne(
            db,
            sql: "SELECT \(folderColumns) FROM folders WHERE volume_id = ? AND canonical_key = ? LIMIT 1",
            arguments: [volumeID, path.canonicalKey]
        ).map { try decodeFolder($0) }
    }

    private static func hasActiveIndexJob(_ db: Database) throws -> Bool {
        try Row.fetchOne(
            db,
            sql: "SELECT 1 FROM index_jobs WHERE status IN ('queued', 'running', 'interrupted')"
        ) != nil
    }

    /// All folders, unless a job is active.
    private func foldersWithoutActiveJob() throws -> [Folder] {
        try readCatalog { db in
            guard try !Self.hasActiveIndexJob(db) else {
                throw CatalogError.indexJobAlreadyActive
            }
            return try Self.fetchFolders(db)
        }
    }

    /// Stores a queued job and the folders it selects.
    private func insertIndexJob(rootID: Int64, scope: IndexScope, isAutomatic: Bool) throws -> IndexJob {
        try writeCatalog { db in
            try db.execute(
                sql: "INSERT INTO index_jobs (scope_kind, status, is_automatic) VALUES (?, ?, ?)",
                arguments: [
                    scope.isEverything ? "everything" : "folders",
                    IndexJobStatus.queued.rawValue,
                    isAutomatic,
                ]
            )
            let jobID = db.lastInsertedRowID
            let insert = try db.cachedStatement(sql: "INSERT INTO index_job_folders (job_id, folder_id) VALUES (?, ?)")
            for folderID in scope.selectedFolderIDs.sorted() {
                try insert.execute(arguments: [jobID, folderID])
            }
            return try IndexJob(id: jobID, rootID: rootID, scope: scope, status: .queued, isAutomatic: isAutomatic)
        }
    }

    /// Queues the user's own job. No other one may be active.
    ///
    /// The job is saved before its folders start `indexing`, because without a job they would stay so
    /// for good. If chidori quits before all have started, starting the job does the rest.
    private func queue(_ plan: IndexScopePlan, scope: IndexScope, folders: [Folder]) throws -> IndexJob {
        guard let rootID = folders.first(where: \.isRoot)?.id else {
            throw CatalogError.rootFolderNotFound
        }
        // This refuses a plan that doesn't fit the folders. Every folder that the job names exists then.
        let changes = try plan.changesToQueue(for: scope, rootID: rootID, folders: folders)
        try changeFolders(changes.beforeQueuing(folders), of: folders)
        let job = try insertIndexJob(rootID: rootID, scope: scope, isAutomatic: false)
        try changeFolders(changes, of: folders)
        return job
    }

    /// Finds out whether any folder may need an automatic job. This runs whenever
    /// a folder is opened, so it doesn't read all folders. An indexed folder that
    /// was never checked is read as stale (`decodeFolder`).
    static let waitingFoldersSQL = """
        SELECT 1 FROM folders
        WHERE is_chosen = 1 AND is_missing = 0
          AND index_state IN ('notIndexed', 'stale', 'indexed') AND last_checked_at IS NULL
          AND failure IS NULL
        LIMIT 1
        """

    /// Returns the folders that chidori should index by itself, or nil if there
    /// are none.
    public func automaticIndexScope() throws -> IndexScope? {
        try readCatalog { db in
            guard try Row.fetchOne(db, sql: Self.waitingFoldersSQL) != nil else {
                return nil
            }
            let folders = try Self.fetchFolders(db)
            return try folders.first(where: \.isRoot).flatMap {
                try IndexScope.automatic(rootID: $0.id, folders: folders)
            }
        }
    }

    /// Queues an automatic job, unless another job is active or no folder needs
    /// one.
    public func queueAutomaticIndexJob() throws -> IndexJob? {
        try jobChanges.withLock { _ in
            let folders = try readCatalog { try Self.hasActiveIndexJob($0) ? [] : Self.fetchFolders($0) }
            guard let rootID = folders.first(where: \.isRoot)?.id,
                  let scope = try IndexScope.automatic(rootID: rootID, folders: folders) else {
                return nil
            }
            // None of its folders is `indexed` or failed, so starting the job finds all of them.
            let job = try insertIndexJob(rootID: rootID, scope: scope, isAutomatic: true)
            try changeFolders(job.changesToStart(in: folders), of: folders)
            return job
        }
    }

    /// Deletes an automatic job that is queued or interrupted, after applying
    /// the stop rule to its folders.
    public func discardAutomaticIndexJob() throws -> Bool {
        try jobChanges.withLock { _ in
            guard let (job, folders) = try activeIndexJobWithFolders(where: \.canBeReplaced) else {
                return false
            }
            try delete(job, folders: folders, isAbandoned: false)
            return true
        }
    }

    /// Starts the queued or interrupted job. Resuming an interrupted
    /// job moves the folders it still has to index back to `indexing`; folders
    /// that are already `indexed`, failed or inside a failed one stay untouched.
    public func startNextIndexJob() throws -> IndexJob? {
        try jobChanges.withLock { _ in
            guard case (var job, let folders)? = try activeIndexJobWithFolders(where: { $0.status != .running }) else {
                return nil
            }
            // Only then the job itself: until all its folders have started, it can start again.
            try changeFolders(job.changesToStart(in: folders), of: folders)
            try job.start()
            try saveStatus(of: job)
            return job
        }
    }

    /// Interrupts the running job and applies the stop rule to the folders in
    /// its scope that are still `indexing`.
    public func interruptActiveIndexJob() throws -> IndexJob? {
        try jobChanges.withLock { _ in
            guard case (var job, let folders)? = try activeIndexJobWithFolders(where: { $0.status == .running }) else {
                return nil
            }
            // A job that is still running after a new start is interrupted once more, which does the rest.
            try changeFolders(job.changesToStop(in: folders), of: folders)
            try job.interrupt()
            try saveStatus(of: job)
            return job
        }
    }

    /// Deletes the queued or interrupted job after applying the stop rule to
    /// the folders in its scope. Those it never finished are no longer chosen.
    public func abandonActiveIndexJob() throws -> IndexJob? {
        try jobChanges.withLock { _ in
            let active = try activeIndexJobWithFolders { job in
                guard job.status.canBeAbandoned else {
                    throw CatalogError.indexJobAlreadyActive
                }
                return true
            }
            guard let (job, folders) = active else {
                return nil
            }
            try delete(job, folders: folders, isAbandoned: true)
            return job
        }
    }

    /// Deletes a job, once its folders have stopped. The list of folders it selected is deleted with it
    /// (`ON DELETE CASCADE`), but not the folders.
    private func delete(_ job: IndexJob, folders: [Folder], isAbandoned: Bool) throws {
        try changeFolders(job.changesToStop(in: folders, isAbandoned: isAbandoned), of: folders)
        try writeCatalog { db in
            try db.execute(sql: "DELETE FROM index_jobs WHERE id = ?", arguments: [job.id])
        }
    }

    /// Completes the running job once no folder in its scope is still
    /// `indexing`. Folders that failed don't hold it up.
    ///
    /// None can start `indexing` after the folders were read: only this job does that, and whoever
    /// runs it is waiting for this.
    public func completeActiveIndexJob() throws -> IndexJob? {
        try jobChanges.withLock { _ in
            guard case (var job, let folders)? = try activeIndexJobWithFolders(where: { $0.status == .running }) else {
                return nil
            }
            try job.complete(in: folders)
            try saveStatus(of: job)
            return job
        }
    }
}
