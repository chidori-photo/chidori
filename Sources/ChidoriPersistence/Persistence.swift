import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// The local SQLite catalog on the Mac's SSD.
///
/// This adapter owns GRDB so GRDB types stay behind the persistence boundary
/// and never leak into the pure domain or services. `CatalogDatabase` opens a
/// `DatabaseQueue` (one serialized connection) and applies pending schema
/// migrations. The single-writer `CatalogWriter` actor will build on it in M1.
public final class CatalogDatabase: CatalogStore, CatalogWriter, Sendable {
    private let dbQueue: DatabaseQueue

    /// Opens the catalog at `path` and applies pending migrations.
    ///
    /// Use `":memory:"` for an ephemeral test catalog. Opening an existing
    /// file again is idempotent because GRDB records applied migrations.
    public init(path: String) throws {
        var configuration = Configuration()
        // Foreign keys are enabled explicitly so constraint failures are
        // enforced by SQLite, not only by domain checks.
        configuration.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: path, configuration: configuration)
        self.dbQueue = queue
        try Self.migrator.migrate(queue)
    }

    /// Internal adapter-test hooks. Production callers go through the
    /// `CatalogStore` and `CatalogWriter` ports once those land.
    internal func write<T>(_ body: (Database) throws -> T) throws -> T {
        try dbQueue.write(body)
    }

    internal func read<T>(_ body: (Database) throws -> T) throws -> T {
        try dbQueue.read(body)
    }

    /// Reads the catalog's single root folder, if one has been added.
    public func rootFolder() throws -> RootFolder? {
        do {
            return try dbQueue.read { db in
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state
                        FROM folders WHERE parent_id IS NULL LIMIT 1
                        """
                )
                guard let row else {
                    return nil
                }
                let folder = try Self.decodeFolder(row)
                return RootFolder(
                    id: folder.id,
                    volumeID: folder.volumeID,
                    path: folder.path,
                    indexState: folder.indexState
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads every known folder, including the root, ordered by catalog ID.
    public func folders() throws -> [Folder] {
        do {
            return try dbQueue.read { db in
                try Self.fetchFolders(db)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Groups persisted folder index states into counts without loading rows.
    public func folderIndexStateCounts() throws -> [IndexState: Int] {
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT index_state, COUNT(*) AS folder_count
                        FROM folders
                        GROUP BY index_state
                        """
                )
                var counts: [IndexState: Int] = [:]
                for row in rows {
                    let stateValue: DatabaseValue = row["index_state"]
                    let countValue: DatabaseValue = row["folder_count"]
                    guard let rawState = String.fromDatabaseValue(stateValue),
                          let state = IndexState(rawValue: rawState),
                          let count = Int.fromDatabaseValue(countValue),
                          count >= 0,
                          counts[state] == nil else {
                        throw CatalogError.invalidStoredData
                    }
                    counts[state] = count
                }
                return counts
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads all folder rows inside an existing transaction.
    private static func fetchFolders(_ db: Database) throws -> [Folder] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id, volume_id, parent_id, display_name, display_path,
                       canonical_key, index_state
                FROM folders ORDER BY id
                """
        )
        return try rows.map { try decodeFolder($0) }
    }

    /// Persists a folder's already-validated index state inside a transaction.
    private static func saveFolderIndexState(_ db: Database, _ folder: Folder) throws {
        try db.execute(
            sql: "UPDATE folders SET index_state = ? WHERE id = ?",
            arguments: [folder.indexState.rawValue, folder.id]
        )
    }

    /// Validates and decodes one stored folder row.
    private static func decodeFolder(_ row: Row) throws -> Folder {
        let id: Int64 = row["id"]
        let volumeID: Int64 = row["volume_id"]
        let parentID: Int64? = row["parent_id"]
        let displayName: String = row["display_name"]
        let displayPath: String = row["display_path"]
        let canonicalKey: String = row["canonical_key"]
        let stateRaw: String = row["index_state"]

        let path: RelativePath
        do {
            path = try RelativePath(displayPath)
        } catch {
            throw CatalogError.invalidStoredData
        }
        // Stored columns must already be canonical and self-consistent; never
        // silently repair malformed data read from the catalog. Schema v1 fixes
        // the root folder to id 1 with no parent.
        guard id > 0,
              volumeID > 0,
              path.displayPath == displayPath,
              path.canonicalKey == canonicalKey,
              displayName == path.lastComponent,
              (parentID == nil) == (id == 1),
              parentID.map({ $0 > 0 && $0 != id }) ?? true,
              let indexState = IndexState(rawValue: stateRaw) else {
            throw CatalogError.invalidStoredData
        }
        return Folder(
            id: id,
            volumeID: volumeID,
            parentID: parentID,
            path: path,
            indexState: indexState
        )
    }

    /// Returns the single active (queued, running or interrupted) index job.
    public func activeIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, root_id, scope_kind, status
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

    /// Decodes one `index_jobs` row and reconstructs its explicit scope.
    private static func decodeIndexJob(_ db: Database, row: Row) throws -> IndexJob {
        let id: Int64 = row["id"]
        let rootID: Int64 = row["root_id"]
        let scopeKind: String = row["scope_kind"]
        let statusRaw: String = row["status"]
        guard id > 0, rootID > 0, let status = IndexJobStatus(rawValue: statusRaw) else {
            throw CatalogError.invalidStoredData
        }
        let scope: IndexScope
        switch scopeKind {
        case "everything":
            let count = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM index_job_folders WHERE job_id = ?",
                arguments: [id]
            ) ?? 0
            guard count == 0 else {
                throw CatalogError.invalidStoredData
            }
            scope = .everything
        case "folders":
            let folderIDs = try Int64.fetchAll(
                db,
                sql: """
                    SELECT folder_id FROM index_job_folders
                    WHERE job_id = ? ORDER BY folder_id
                    """,
                arguments: [id]
            )
            do {
                scope = try IndexScope.folders(folderIDs)
            } catch {
                throw CatalogError.invalidStoredData
            }
        default:
            throw CatalogError.invalidStoredData
        }
        // Stored job folder references must resolve within the validated root
        // tree; corruption is reported as invalid stored data, not caller input.
        let folders = try Self.fetchFolders(db)
        do {
            _ = try scope.coveredFolderIDs(rootID: rootID, folders: folders)
        } catch {
            throw CatalogError.invalidStoredData
        }
        return IndexJob(id: id, rootID: rootID, scope: scope, status: status)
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
                            SELECT id, volume_id, parent_id, display_name, display_path,
                                   canonical_key, index_state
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
                SELECT id, root_id, scope_kind, status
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
            sql: "INSERT INTO index_jobs (root_id, scope_kind, status) VALUES (?, ?, ?)",
            arguments: [
                rootID,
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
            try db.execute(
                sql: "UPDATE folders SET index_state = ? WHERE id = ?",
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
    /// job moves stale folders in its scope back to `indexing`; already
    /// completed (`indexed`) folders stay untouched.
    public func startNextIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.write { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, root_id, scope_kind, status
                        FROM index_jobs
                        WHERE status IN ('queued', 'interrupted')
                        ORDER BY id
                        LIMIT 1
                        """
                )
                guard let row = rows.first else {
                    return nil
                }
                var job = try Self.decodeIndexJob(db, row: row)
                let folders = try Self.fetchFolders(db)
                let covered = try job.scope.coveredFolderIDs(rootID: job.rootID, folders: folders)
                for folder in folders
                where covered.contains(folder.id)
                    && (folder.indexState == .stale || folder.indexState == .notIndexed) {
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

    /// Interrupts the running job and marks in-progress folders in its scope
    /// stale, keeping already-indexed folders covered.
    public func interruptActiveIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.write { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, root_id, scope_kind, status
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
                var job = try Self.decodeIndexJob(db, row: row)
                let folders = try Self.fetchFolders(db)
                let covered = try job.scope.coveredFolderIDs(rootID: job.rootID, folders: folders)
                for folder in folders where covered.contains(folder.id) && folder.indexState == .indexing {
                    var updated = folder
                    try updated.transitionIndexState(to: .stale)
                    try Self.saveFolderIndexState(db, updated)
                }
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

    /// Completes the running job once every folder in its scope is indexed.
    public func completeActiveIndexJob() throws -> IndexJob? {
        do {
            return try dbQueue.write { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, root_id, scope_kind, status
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
                var job = try Self.decodeIndexJob(db, row: row)
                let folders = try Self.fetchFolders(db)
                let covered = try job.scope.coveredFolderIDs(rootID: job.rootID, folders: folders)
                var states: [Int64: IndexState] = [:]
                for folder in folders {
                    states[folder.id] = folder.indexState
                }
                guard covered.allSatisfy({ states[$0] == .indexed }) else {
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

    /// Marks a folder fully indexed through the legal `indexing -> indexed` move.
    public func markFolderIndexed(folderID: Int64) throws -> Folder {
        try transitionFolder(folderID: folderID, to: .indexed)
    }

    /// Marks a folder stale through the legal state table (for example after
    /// a failed rescan or detected external change).
    public func markFolderStale(folderID: Int64) throws -> Folder {
        try transitionFolder(folderID: folderID, to: .stale)
    }

    private func transitionFolder(folderID: Int64, to state: IndexState) throws -> Folder {
        do {
            return try dbQueue.write { db in
                guard let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state
                        FROM folders WHERE id = ? LIMIT 1
                        """,
                    arguments: [folderID]
                ) else {
                    throw CatalogError.folderNotFound(folderID)
                }
                var folder = try Self.decodeFolder(row)
                try folder.transitionIndexState(to: state)
                try Self.saveFolderIndexState(db, folder)
                return folder
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads the volume with this catalog ID, validating its stored identity.
    public func volume(id: Int64) throws -> Volume? {
        do {
            return try dbQueue.read { db in
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT id, identity_key, kind FROM volumes WHERE id = ? LIMIT 1",
                    arguments: [id]
                ) else {
                    return nil
                }
                let storedID: Int64 = row["id"]
                let key: String = row["identity_key"]
                let kindRaw: String = row["kind"]
                guard storedID > 0 else {
                    throw CatalogError.invalidStoredData
                }
                let identity = try Self.decodeIdentity(kindRaw: kindRaw, key: key)
                return Volume(id: storedID, identity: identity)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads one folder by ID, validating canonical path columns on read-back.
    public func folder(id: Int64) throws -> Folder? {
        do {
            return try dbQueue.read { db in
                guard let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state
                        FROM folders WHERE id = ? LIMIT 1
                        """,
                    arguments: [id]
                ) else {
                    return nil
                }
                return try Self.decodeFolder(row)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads direct child folders of one parent ordered by ID using an indexed
    /// parent lookup, so a rescan does not load the whole folder table.
    public func childFolders(parentID: Int64) throws -> [Folder] {
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state
                        FROM folders WHERE parent_id = ? ORDER BY id
                        """,
                    arguments: [parentID]
                )
                return try rows.map { try Self.decodeFolder($0) }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads every media item in a folder ordered by stable ID, validating
    /// stored metadata/path consistency instead of repairing corrupt rows.
    public func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        do {
            return try dbQueue.read { db in
                guard let folderRow = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state
                        FROM folders WHERE id = ? LIMIT 1
                        """,
                    arguments: [folderID]
                ) else {
                    return []
                }
                let folder = try Self.decodeFolder(folderRow)
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, volume_id, folder_id, kind, display_name, display_path,
                               canonical_key, random_key, capture_date, width, height,
                               orientation, duration_ms, codec, file_size, modified_at,
                               date_added, quick_hash, is_missing, is_provisional
                        FROM media_items WHERE folder_id = ? ORDER BY id
                        """,
                    arguments: [folderID]
                )
                return try rows.map { row in
                    let item = try Self.decodeMediaItem(row)
                    // Stored items must still belong to this exact folder path;
                    // a mismatched parent folder is corrupt stored data.
                    guard item.folderID == folderID,
                          item.path.isDirectChild(of: folder.path) else {
                        throw CatalogError.invalidStoredData
                    }
                    return item
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Registers a discovered child folder idempotently.
    ///
    /// If `(volume, canonical path)` already exists, returns it unchanged so
    /// indexing never resets a folder's state; otherwise inserts a new child
    /// with `indexState`. Parent existence, same-volume membership and direct
    /// child path shape are validated before inserting.
    public func upsertFolder(
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        indexState: IndexState
    ) throws -> Folder {
        do {
            return try dbQueue.write { db in
                try Self.upsertFolder(
                    db,
                    volumeID: volumeID,
                    parentID: parentID,
                    path: path,
                    indexState: indexState
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    private static func upsertFolder(
        _ db: Database,
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        indexState: IndexState
    ) throws -> Folder {
        if let row = try Row.fetchOne(
            db,
            sql: """
                SELECT id, volume_id, parent_id, display_name, display_path,
                       canonical_key, index_state
                FROM folders WHERE volume_id = ? AND canonical_key = ? LIMIT 1
                """,
            arguments: [volumeID, path.canonicalKey]
        ) {
            let existing = try decodeFolder(row)
            guard existing.path.hasSameDisplaySpelling(as: path) else {
                throw CatalogError.pathCollision(
                    volumeID: volumeID,
                    canonicalKey: path.canonicalKey
                )
            }
            guard existing.parentID == parentID else {
                throw CatalogError.invalidFolder
            }
            return existing
        }

        guard let parentID else {
            throw CatalogError.invalidFolder
        }
        guard let parentRow = try Row.fetchOne(
            db,
            sql: """
                SELECT id, volume_id, parent_id, display_name, display_path,
                       canonical_key, index_state
                FROM folders WHERE id = ? LIMIT 1
                """,
            arguments: [parentID]
        ) else {
            throw CatalogError.folderNotFound(parentID)
        }
        let parent = try decodeFolder(parentRow)
        guard parent.volumeID == volumeID,
              path.isDirectChild(of: parent.path) else {
            throw CatalogError.invalidFolder
        }

        try db.execute(
            sql: """
                INSERT INTO folders
                    (root_id, volume_id, parent_id, display_name, display_path,
                     canonical_key, index_state)
                VALUES (1, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                volumeID,
                parentID,
                path.lastComponent,
                path.displayPath,
                path.canonicalKey,
                indexState.rawValue,
            ]
        )
        return Folder(
            id: db.lastInsertedRowID,
            volumeID: volumeID,
            parentID: parentID,
            path: path,
            indexState: indexState
        )
    }

    /// Marks existing media items missing in one transaction.
    ///
    /// Every ID must resolve before any change is kept; an unknown ID throws
    /// `CatalogError.mediaItemNotFound` and rolls back the whole batch.
    public func markMediaItemsMissing(ids: [Int64]) throws {
        guard !ids.isEmpty else {
            return
        }
        do {
            try dbQueue.write { db in
                for id in ids {
                    guard try Bool.fetchOne(
                        db,
                        sql: "SELECT EXISTS(SELECT 1 FROM media_items WHERE id = ?)",
                        arguments: [id]
                    ) ?? false else {
                        throw CatalogError.mediaItemNotFound(id)
                    }
                }
                for id in ids {
                    try db.execute(
                        sql: "UPDATE media_items SET is_missing = 1 WHERE id = ?",
                        arguments: [id]
                    )
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Replaces a missing item's path, metadata and fingerprint while keeping
    /// its ID, random key, date added and volume.
    public func adoptMissingMediaItem(_ item: MediaItem) throws -> MediaItem {
        do {
            return try dbQueue.write { db in
                try Self.applyMissingMediaItemAdoption(
                    db: db,
                    item: item,
                    removingProvisionalID: nil
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Atomically marks items missing, removes matched provisional rows and
    /// adopts missing items at their new paths. Any validation failure rolls
    /// back every change in the call.
    public func applyRenameMoveAdoptions(
        markingMissingIDs: [Int64],
        adoptions: [RenameMoveAdoption]
    ) throws -> [MediaItem] {
        do {
            return try dbQueue.write { db in
                for id in markingMissingIDs {
                    guard try Bool.fetchOne(
                        db,
                        sql: "SELECT EXISTS(SELECT 1 FROM media_items WHERE id = ?)",
                        arguments: [id]
                    ) ?? false else {
                        throw CatalogError.mediaItemNotFound(id)
                    }
                }
                for id in markingMissingIDs {
                    try db.execute(
                        sql: "UPDATE media_items SET is_missing = 1 WHERE id = ?",
                        arguments: [id]
                    )
                }
                var results: [MediaItem] = []
                results.reserveCapacity(adoptions.count)
                for adoption in adoptions {
                    results.append(try Self.applyMissingMediaItemAdoption(
                        db: db,
                        item: adoption.item,
                        removingProvisionalID: adoption.removeProvisionalID
                    ))
                }
                return results
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    private static func applyMissingMediaItemAdoption(
        db: Database,
        item: MediaItem,
        removingProvisionalID: Int64?
    ) throws -> MediaItem {
        guard !item.isMissing, !item.isProvisional else {
            throw CatalogError.invalidMediaItem
        }
        guard let existingRow = try Row.fetchOne(
            db,
            sql: """
                SELECT id, volume_id, folder_id, kind, display_name, display_path,
                       canonical_key, random_key, capture_date, width, height,
                       orientation, duration_ms, codec, file_size, modified_at,
                       date_added, quick_hash, is_missing, is_provisional
                FROM media_items WHERE id = ? LIMIT 1
                """,
            arguments: [item.id]
        ) else {
            throw CatalogError.mediaItemNotFound(item.id)
        }
        let existing = try Self.decodeMediaItem(existingRow)
        guard existing.isMissing else {
            throw CatalogError.mediaItemNotMissing(item.id)
        }
        guard item.volumeID == existing.volumeID,
              item.randomKey == existing.randomKey,
              item.dateAdded == existing.dateAdded else {
            throw CatalogError.invalidMediaItem
        }
        guard let folderRow = try Row.fetchOne(
            db,
            sql: """
                SELECT id, volume_id, parent_id, display_name, display_path,
                       canonical_key, index_state
                FROM folders WHERE id = ? LIMIT 1
                """,
            arguments: [item.folderID]
        ) else {
            throw CatalogError.folderNotFound(item.folderID)
        }
        let folder = try Self.decodeFolder(folderRow)
        guard folder.volumeID == item.volumeID,
              item.path.isDirectChild(of: folder.path) else {
            throw CatalogError.invalidMediaItem
        }
        if let removingProvisionalID {
            guard removingProvisionalID != item.id else {
                throw CatalogError.invalidMediaItem
            }
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT id, volume_id, folder_id, kind, display_name, display_path,
                           canonical_key, random_key, capture_date, width, height,
                           orientation, duration_ms, codec, file_size, modified_at,
                           date_added, quick_hash, is_missing, is_provisional
                    FROM media_items WHERE id = ? LIMIT 1
                    """,
                arguments: [removingProvisionalID]
            ) else {
                throw CatalogError.mediaItemNotFound(removingProvisionalID)
            }
            let provisional = try Self.decodeMediaItem(row)
            // A provisional row may itself have been marked missing when a
            // later folder-open rescan found the path absent; reappearance and
            // scheduled adoption may still remove it. Only the display
            // spelling must agree, matching D4 canonical collision rules.
            guard provisional.isProvisional,
                  provisional.volumeID == item.volumeID,
                  provisional.path.canonicalKey == item.path.canonicalKey else {
                throw CatalogError.invalidMediaItem
            }
            guard provisional.path.hasSameDisplaySpelling(as: item.path) else {
                throw CatalogError.pathCollision(
                    volumeID: item.volumeID,
                    canonicalKey: item.path.canonicalKey
                )
            }
        }
        let excludedProvisionalID = removingProvisionalID ?? -1
        if try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS(
                    SELECT 1 FROM media_items
                    WHERE volume_id = ? AND canonical_key = ?
                      AND id <> ? AND id <> ?
                )
                """,
            arguments: [item.volumeID, item.path.canonicalKey, item.id, excludedProvisionalID]
        ) ?? false {
            throw CatalogError.pathCollision(
                volumeID: item.volumeID,
                canonicalKey: item.path.canonicalKey
            )
        }
        if let removingProvisionalID {
            try db.execute(
                sql: "DELETE FROM media_items WHERE id = ?",
                arguments: [removingProvisionalID]
            )
        }

        let columns = Self.metadataColumns(for: item.metadata)
        try db.execute(
            sql: """
                UPDATE media_items SET
                    folder_id = ?,
                    kind = ?,
                    display_name = ?,
                    display_path = ?,
                    canonical_key = ?,
                    capture_date = ?,
                    width = ?,
                    height = ?,
                    orientation = ?,
                    duration_ms = ?,
                    codec = ?,
                    file_size = ?,
                    modified_at = ?,
                    quick_hash = ?,
                    is_missing = 0,
                    is_provisional = 0
                WHERE id = ?
                """,
            arguments: [
                item.folderID,
                item.kind.rawValue,
                item.displayName,
                item.path.displayPath,
                item.path.canonicalKey,
                columns.captureDate,
                columns.width,
                columns.height,
                columns.orientation,
                columns.durationMilliseconds,
                columns.codec,
                item.fileSize,
                item.modifiedAt,
                item.contentFingerprint?.sha256,
                item.id,
            ]
        )
        return item
    }

    private static func metadataColumns(
        for metadata: TechnicalMetadata
    ) -> (
        captureDate: Int64?,
        width: Int?,
        height: Int?,
        orientation: Int?,
        durationMilliseconds: Int64?,
        codec: String?
    ) {
        switch metadata {
        case .photo(let photo):
            return (
                photo.captureDate,
                photo.width,
                photo.height,
                photo.orientation?.rawValue,
                nil,
                nil
            )
        case .video(let video):
            return (
                video.captureDate,
                video.width,
                video.height,
                nil,
                video.durationMilliseconds,
                video.codec
            )
        case .unsupported:
            return (nil, nil, nil, nil, nil, nil)
        }
    }

    /// Upserts a batch of media item drafts in one transaction.
    ///
    /// New canonical paths get fresh IDs. Existing paths update technical
    /// fields and preserve ID, random key, date added and (while size and
    /// modification time are unchanged) the cached quick fingerprint. A
    /// canonical path collision with a different display spelling is rejected
    /// instead of silently merging two files.
    public func upsertMediaItems(_ drafts: [MediaItemDraft]) throws {
        guard !drafts.isEmpty else {
            return
        }
        do {
            try dbQueue.write { db in
                var checkedFolders: [Int64: Folder] = [:]
                for draft in drafts {
                    let folder: Folder
                    if let cached = checkedFolders[draft.folderID] {
                        folder = cached
                    } else {
                        guard let row = try Row.fetchOne(
                            db,
                            sql: """
                                SELECT id, volume_id, parent_id, display_name, display_path,
                                       canonical_key, index_state
                                FROM folders WHERE id = ? LIMIT 1
                                """,
                            arguments: [draft.folderID]
                        ) else {
                            throw CatalogError.folderNotFound(draft.folderID)
                        }
                        let decoded = try Self.decodeFolder(row)
                        checkedFolders[draft.folderID] = decoded
                        folder = decoded
                    }
                    guard folder.volumeID == draft.volumeID else {
                        throw CatalogError.invalidFolder
                    }
                    guard draft.path.isDirectChild(of: folder.path) else {
                        throw CatalogError.invalidMediaItem
                    }
                }

                // Preload existing display spellings for canonical keys in this
                // batch so a case/Unicode collision is rejected with a typed
                // pathCollision error instead of rewriting an existing row.
                var knownDisplayPaths: [CanonicalPathKey: [Unicode.Scalar]] = [:]
                var keysByVolume: [Int64: Set<String>] = [:]
                for draft in drafts {
                    keysByVolume[draft.volumeID, default: []].insert(draft.path.canonicalKey)
                }
                for (volumeID, keys) in keysByVolume {
                    let sortedKeys = keys.sorted()
                    var offset = 0
                    while offset < sortedKeys.count {
                        let chunk = Array(sortedKeys[offset..<min(offset + 400, sortedKeys.count)])
                        let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                        var arguments: [(any DatabaseValueConvertible)?] = [volumeID]
                        arguments.append(contentsOf: chunk)
                        let rows = try Row.fetchAll(
                            db,
                            sql: """
                                SELECT canonical_key, display_path FROM media_items
                                WHERE volume_id = ? AND canonical_key IN (\(placeholders))
                                """,
                            arguments: StatementArguments(arguments)
                        )
                        for row in rows {
                            let canonicalKey: String = row["canonical_key"]
                            let displayPath: String = row["display_path"]
                            knownDisplayPaths[
                                CanonicalPathKey(volumeID: volumeID, canonicalKey: canonicalKey)
                            ] = Array(displayPath.unicodeScalars)
                        }
                        offset += chunk.count
                    }
                }

                for draft in drafts {
                    let key = CanonicalPathKey(
                        volumeID: draft.volumeID,
                        canonicalKey: draft.path.canonicalKey
                    )
                    let draftScalars = Array(draft.path.displayPath.unicodeScalars)
                    if let existingDisplayScalars = knownDisplayPaths[key] {
                        guard existingDisplayScalars == draftScalars else {
                            throw CatalogError.pathCollision(
                                volumeID: draft.volumeID,
                                canonicalKey: draft.path.canonicalKey
                            )
                        }
                    } else {
                        knownDisplayPaths[key] = draftScalars
                    }
                    let columns = Self.metadataColumns(for: draft.metadata)
                    try db.execute(
                        sql: """
                            INSERT INTO media_items (
                                root_id, volume_id, folder_id, kind, display_name,
                                display_path, canonical_key, random_key, capture_date,
                                width, height, orientation, duration_ms, codec,
                                file_size, modified_at, date_added, is_provisional, quick_hash
                            ) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            ON CONFLICT (volume_id, canonical_key) DO UPDATE SET
                                quick_hash = CASE
                                    WHEN media_items.file_size <> excluded.file_size
                                        OR media_items.modified_at <> excluded.modified_at
                                    THEN excluded.quick_hash
                                    WHEN excluded.quick_hash IS NOT NULL
                                    THEN excluded.quick_hash
                                    ELSE media_items.quick_hash
                                END,
                                folder_id = excluded.folder_id,
                                kind = excluded.kind,
                                capture_date = excluded.capture_date,
                                width = excluded.width,
                                height = excluded.height,
                                orientation = excluded.orientation,
                                duration_ms = excluded.duration_ms,
                                codec = excluded.codec,
                                file_size = excluded.file_size,
                                modified_at = excluded.modified_at,
                                is_missing = 0,
                                is_provisional = excluded.is_provisional
                            """,
                        arguments: [
                            draft.volumeID,
                            draft.folderID,
                            draft.kind.rawValue,
                            draft.displayName,
                            draft.path.displayPath,
                            draft.path.canonicalKey,
                            draft.randomKey.rawValue,
                            columns.captureDate,
                            columns.width,
                            columns.height,
                            columns.orientation,
                            columns.durationMilliseconds,
                            columns.codec,
                            draft.fileSize,
                            draft.modifiedAt,
                            draft.dateAdded,
                            draft.isProvisional,
                            draft.contentFingerprint?.sha256,
                        ]
                    )
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    private struct CanonicalPathKey: Hashable {
        let volumeID: Int64
        let canonicalKey: String
    }

    /// Validates and decodes one stored media item row.
    private static func decodeMediaItem(_ row: Row) throws -> MediaItem {
        let id: Int64 = row["id"]
        let volumeID: Int64 = row["volume_id"]
        let folderID: Int64 = row["folder_id"]
        let kindRaw: String = row["kind"]
        let displayName: String = row["display_name"]
        let displayPath: String = row["display_path"]
        let canonicalKey: String = row["canonical_key"]
        let randomRaw: Int64 = row["random_key"]
        let captureDate: Int64? = row["capture_date"]
        let width: Int? = row["width"]
        let height: Int? = row["height"]
        let orientationRaw: Int? = row["orientation"]
        let durationMilliseconds: Int64? = row["duration_ms"]
        let codec: String? = row["codec"]
        let fileSize: Int64 = row["file_size"]
        let modifiedAt: Int64 = row["modified_at"]
        let dateAdded: Int64 = row["date_added"]
        let quickHash: String? = row["quick_hash"]
        let isMissingValue: DatabaseValue = row["is_missing"]
        guard let isMissingRaw = Int.fromDatabaseValue(isMissingValue),
              isMissingRaw == 0 || isMissingRaw == 1 else {
            throw CatalogError.invalidStoredData
        }
        let isProvisionalValue: DatabaseValue = row["is_provisional"]
        guard let isProvisionalRaw = Int.fromDatabaseValue(isProvisionalValue),
              isProvisionalRaw == 0 || isProvisionalRaw == 1 else {
            throw CatalogError.invalidStoredData
        }

        let path: RelativePath
        do {
            path = try RelativePath(displayPath)
        } catch {
            throw CatalogError.invalidStoredData
        }
        guard id > 0,
              volumeID > 0,
              folderID > 0,
              fileSize >= 0,
              path.displayPath == displayPath,
              path.canonicalKey == canonicalKey,
              displayName == path.lastComponent,
              let kind = MediaKind(rawValue: kindRaw),
              let randomKey = RandomKey(randomRaw) else {
            throw CatalogError.invalidStoredData
        }

        let metadata: TechnicalMetadata
        switch kind {
        case .photo:
            guard durationMilliseconds == nil, codec == nil else {
                throw CatalogError.invalidStoredData
            }
            let orientation: PhotoOrientation?
            if let orientationRaw {
                guard let decoded = PhotoOrientation(rawValue: orientationRaw) else {
                    throw CatalogError.invalidStoredData
                }
                orientation = decoded
            } else {
                orientation = nil
            }
            do {
                metadata = .photo(try PhotoMetadata(
                    captureDate: captureDate,
                    width: width,
                    height: height,
                    orientation: orientation
                ))
            } catch {
                throw CatalogError.invalidStoredData
            }
        case .video:
            guard orientationRaw == nil else {
                throw CatalogError.invalidStoredData
            }
            do {
                metadata = .video(try VideoMetadata(
                    captureDate: captureDate,
                    width: width,
                    height: height,
                    durationMilliseconds: durationMilliseconds,
                    codec: codec
                ))
            } catch {
                throw CatalogError.invalidStoredData
            }
        case .unsupported:
            guard captureDate == nil,
                  width == nil,
                  height == nil,
                  orientationRaw == nil,
                  durationMilliseconds == nil,
                  codec == nil else {
                throw CatalogError.invalidStoredData
            }
            metadata = .unsupported
        }

        let fingerprint: ContentFingerprint?
        if let quickHash {
            do {
                fingerprint = try ContentFingerprint(fileSize: fileSize, sha256: quickHash)
            } catch {
                throw CatalogError.invalidStoredData
            }
        } else {
            fingerprint = nil
        }

        do {
            return try MediaItem(
                id: id,
                volumeID: volumeID,
                folderID: folderID,
                kind: kind,
                path: path,
                randomKey: randomKey,
                metadata: metadata,
                fileSize: fileSize,
                modifiedAt: modifiedAt,
                dateAdded: dateAdded,
                contentFingerprint: fingerprint,
                isMissing: isMissingRaw == 1,
                isProvisional: isProvisionalRaw == 1
            )
        } catch {
            throw CatalogError.invalidStoredData
        }
    }

    /// Finds a volume by its normalized identity, matching across case and
    /// Unicode spelling variants because both sides are canonical keys.
    public func volume(matching identity: VolumeIdentity) throws -> Volume? {
        do {
            return try dbQueue.read { db in
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT id, identity_key, kind FROM volumes WHERE identity_key = ? LIMIT 1",
                    arguments: [identity.canonicalKey]
                )
                guard let row else {
                    return nil
                }
                let id: Int64 = row["id"]
                let key: String = row["identity_key"]
                let kindRaw: String = row["kind"]
                let storedIdentity = try Self.decodeIdentity(kindRaw: kindRaw, key: key)
                return Volume(id: id, identity: storedIdentity)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Adds the single root folder atomically: reuses a matching volume or
    /// creates it, then inserts the root folder in `notIndexed` state.
    public func addRootFolder(_ command: AddRootFolderCommand) throws -> RootFolder {
        do {
            return try dbQueue.write { db in
                let existingRootID = try Int64.fetchOne(
                    db,
                    sql: "SELECT id FROM folders WHERE parent_id IS NULL LIMIT 1"
                )
                if existingRootID != nil {
                    throw CatalogError.rootFolderAlreadyExists
                }

                let volumeID: Int64
                if let existingVolumeID = try Int64.fetchOne(
                    db,
                    sql: "SELECT id FROM volumes WHERE identity_key = ? LIMIT 1",
                    arguments: [command.volumeIdentity.canonicalKey]
                ) {
                    volumeID = existingVolumeID
                } else {
                    try db.execute(
                        sql: "INSERT INTO volumes (identity_key, kind) VALUES (?, ?)",
                        arguments: [
                            command.volumeIdentity.canonicalKey,
                            command.volumeIdentity.kind.rawValue,
                        ]
                    )
                    volumeID = db.lastInsertedRowID
                }

                try db.execute(
                    sql: """
                        INSERT INTO folders
                            (root_id, volume_id, parent_id, display_name, display_path,
                             canonical_key, index_state)
                        VALUES (1, ?, NULL, ?, ?, ?, ?)
                        """,
                    arguments: [
                        volumeID,
                        command.rootPath.lastComponent,
                        command.rootPath.displayPath,
                        command.rootPath.canonicalKey,
                        IndexState.notIndexed.rawValue,
                    ]
                )
                let rootID = db.lastInsertedRowID
                return RootFolder(
                    id: rootID,
                    volumeID: volumeID,
                    path: command.rootPath,
                    indexState: .notIndexed
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    private static func decodeIdentity(kindRaw: String, key: String) throws -> VolumeIdentity {
        guard let kind = VolumeIdentity.Kind(rawValue: kindRaw) else {
            throw CatalogError.invalidStoredData
        }
        let identity: VolumeIdentity
        switch kind {
        case .network:
            guard let parts = splitNetworkKey(key),
                  let decoded = VolumeIdentity(networkServer: parts.server, share: parts.share) else {
                throw CatalogError.invalidStoredData
            }
            identity = decoded
        case .local:
            guard let decoded = VolumeIdentity(localUUID: key) else {
                throw CatalogError.invalidStoredData
            }
            identity = decoded
        }
        // Stored keys must already be in canonical form (decision 0007/0013).
        guard identity.canonicalKey == key else {
            throw CatalogError.invalidStoredData
        }
        return identity
    }

    /// Splits `server/share` on the `/` scalar without grapheme clustering.
    private static func splitNetworkKey(_ key: String) -> (server: String, share: String)? {
        let slash: Unicode.Scalar = "/"
        var server = ""
        var share = ""
        var seenSlash = false
        for scalar in key.unicodeScalars {
            if scalar == slash {
                if seenSlash {
                    return nil
                }
                seenSlash = true
            } else if seenSlash {
                share.unicodeScalars.append(scalar)
            } else {
                server.unicodeScalars.append(scalar)
            }
        }
        guard seenSlash, !server.isEmpty, !share.isEmpty else {
            return nil
        }
        return (server, share)
    }

    /// Schema migrations in order. GRDB records each migration identifier in
    /// its own table, so only new migrations run on an existing catalog.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_catalog_schema") { db in
            // All tables are STRICT: SQLite rejects a TEXT or REAL value in an
            // INTEGER column instead of silently storing a mixed storage class,
            // which keeps random-key ordering and Int64 decoding sound.
            //
            // Volumes: stable catalog ID plus normalized logical identity.
            // Mount path, fsid and volumeIdentifier are session-only and are
            // intentionally not persisted (decision 0013). The adapter writes
            // canonical keys from VolumeIdentity; SQLite cannot apply Unicode
            // case folding, but NOCASE catches ASCII case variants and CHECK
            // enforces that kind and key shape agree.
            try db.execute(sql: """
                CREATE TABLE volumes (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    identity_key TEXT NOT NULL COLLATE NOCASE UNIQUE
                        CHECK (length(identity_key) > 0),
                    kind TEXT NOT NULL CHECK (kind IN ('network', 'local')),
                    CHECK (
                        (kind = 'network' AND instr(identity_key, '/') > 0)
                        OR (kind = 'local' AND instr(identity_key, '/') = 0)
                    )
                ) STRICT
                """)

            // Folders form the root-folder tree. The root folder is the single
            // row with parent_id IS NULL; the MVP fixes it to id 1 so every
            // folder and media item can carry root_id = 1 (decisions 0003,
            // 0015). Index state values match ChidoriDomain.IndexState.
            //
            // The composite FK (parent_id, volume_id) -> folders(id, volume_id)
            // makes every subfolder share its parent's volume, so the one root
            // decides the catalog volume. The delete trigger refuses removing
            // the root; a catalog always keeps its single root (D2).
            try db.execute(sql: """
                CREATE TABLE folders (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    root_id INTEGER NOT NULL DEFAULT 1 REFERENCES folders(id) ON DELETE RESTRICT,
                    volume_id INTEGER NOT NULL REFERENCES volumes(id) ON DELETE RESTRICT,
                    parent_id INTEGER,
                    display_name TEXT NOT NULL CHECK (length(display_name) > 0),
                    display_path TEXT NOT NULL,
                    canonical_key TEXT NOT NULL,
                    index_state TEXT NOT NULL DEFAULT 'notIndexed'
                        CHECK (index_state IN ('notIndexed', 'indexing', 'indexed', 'stale')),
                    UNIQUE (volume_id, canonical_key),
                    UNIQUE (id, volume_id),
                    CHECK ((parent_id IS NULL AND id = 1) OR (parent_id IS NOT NULL AND id <> 1)),
                    CHECK (root_id = 1),
                    FOREIGN KEY (parent_id, volume_id)
                        REFERENCES folders(id, volume_id) ON DELETE RESTRICT
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE UNIQUE INDEX idx_folders_single_root
                ON folders((1)) WHERE parent_id IS NULL
                """)
            try db.execute(sql: """
                CREATE TRIGGER prevent_root_folder_delete
                BEFORE DELETE ON folders
                WHEN OLD.parent_id IS NULL
                BEGIN
                    SELECT RAISE(ABORT, 'root folder cannot be deleted');
                END
                """)

            // Media items keep technical metadata only, a nullable non-unique
            // quick fingerprint (decision 0009), a 63-bit non-negative random
            // key (decision 0008), and stable AUTOINCREMENT IDs that are not
            // reused after deletion (domain invariant D5).
            //
            // The two composite FKs tie both the root and the containing folder
            // to the media item's volume, so a cross-volume item is rejected
            // (D1 / decision 0003).
            try db.execute(sql: """
                CREATE TABLE media_items (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    root_id INTEGER NOT NULL CHECK (root_id = 1),
                    volume_id INTEGER NOT NULL REFERENCES volumes(id) ON DELETE RESTRICT,
                    folder_id INTEGER NOT NULL,
                    kind TEXT NOT NULL CHECK (kind IN ('photo', 'video', 'unsupported')),
                    display_name TEXT NOT NULL CHECK (length(display_name) > 0),
                    display_path TEXT NOT NULL,
                    canonical_key TEXT NOT NULL,
                    random_key INTEGER NOT NULL CHECK (random_key >= 0),
                    capture_date INTEGER,
                    width INTEGER CHECK (width IS NULL OR width >= 0),
                    height INTEGER CHECK (height IS NULL OR height >= 0),
                    orientation INTEGER CHECK (orientation IS NULL OR orientation BETWEEN 1 AND 8),
                    duration_ms INTEGER CHECK (duration_ms IS NULL OR duration_ms >= 0),
                    codec TEXT,
                    file_size INTEGER NOT NULL CHECK (file_size >= 0),
                    modified_at INTEGER NOT NULL,
                    date_added INTEGER NOT NULL,
                    quick_hash TEXT,
                    UNIQUE (volume_id, canonical_key),
                    FOREIGN KEY (root_id, volume_id)
                        REFERENCES folders(id, volume_id) ON DELETE RESTRICT,
                    FOREIGN KEY (folder_id, volume_id)
                        REFERENCES folders(id, volume_id) ON DELETE RESTRICT
                ) STRICT
                """)
            // Covering indexes for the two M1 random-order pages: catalog-wide
            // and within one folder. Keeping id in the index lets SQLite answer
            // SELECT id ... ORDER BY random_key, id without reading table rows.
            try db.execute(sql: """
                CREATE INDEX idx_media_items_random_key_id
                ON media_items (random_key, id)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_media_items_folder_random_key_id
                ON media_items (folder_id, random_key, id)
                """)
        }
        migrator.registerMigration("v2_index_jobs") { db in
            // Persisted resumable indexing jobs (D19 / decision 0015). At most
            // one job may be active at a time; completed jobs stay as history.
            try db.execute(sql: """
                CREATE TABLE index_jobs (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    root_id INTEGER NOT NULL CHECK (root_id = 1)
                        REFERENCES folders(id) ON DELETE RESTRICT,
                    scope_kind TEXT NOT NULL CHECK (scope_kind IN ('everything', 'folders')),
                    status TEXT NOT NULL
                        CHECK (status IN ('queued', 'running', 'interrupted', 'completed'))
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE TABLE index_job_folders (
                    job_id INTEGER NOT NULL REFERENCES index_jobs(id) ON DELETE CASCADE,
                    folder_id INTEGER NOT NULL REFERENCES folders(id) ON DELETE RESTRICT,
                    PRIMARY KEY (job_id, folder_id)
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE UNIQUE INDEX idx_index_jobs_single_active
                ON index_jobs((1)) WHERE status IN ('queued', 'running', 'interrupted')
                """)
        }
        migrator.registerMigration("v3_media_item_missing") { db in
            // Existing rows stay present; rescans mark items missing when their
            // file disappears instead of deleting identity (decision 0009).
            try db.execute(sql: """
                ALTER TABLE media_items
                ADD COLUMN is_missing INTEGER NOT NULL DEFAULT 0
                    CHECK (is_missing IN (0, 1))
                """)
        }
        migrator.registerMigration("v4_media_item_provisional") { db in
            // Items created by a folder-open rescan or a failed hash remain
            // eligible for later scheduled rename/move reconciliation.
            try db.execute(sql: """
                ALTER TABLE media_items
                ADD COLUMN is_provisional INTEGER NOT NULL DEFAULT 0
                    CHECK (is_provisional IN (0, 1))
                """)
            // Rescans look up direct child folders by parent; without this
            // index a per-folder rescan would scan the whole folder table.
            try db.execute(sql: """
                CREATE INDEX idx_folders_parent_id_id
                ON folders(parent_id, id)
                """)
        }
        return migrator
    }
}
