// Covers features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func migratingVersionThreeCatalogAddsNonProvisionalFlag() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-provisional-migration-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }
    do {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try CatalogDatabase.migrator.migrate(queue, upTo: "v3_media_item_missing")
        try queue.write { db in
            try insertVolume(db)
            try insertRootFolder(db)
            try insertMediaItem(db)
        }
        try queue.close()
    }

    let migrated = try CatalogDatabase(path: url.path)
    let items = try migrated.mediaItems(inFolder: 1)
    #expect(items.count == 1)
    #expect(!items[0].isProvisional)
    #expect(throws: DatabaseError.self) {
        try migrated.write { db in
            try db.execute(sql: "UPDATE media_items SET is_provisional = 7 WHERE id = 1")
        }
    }
    try migrated.write { db in
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(sql: "UPDATE media_items SET is_provisional = 7 WHERE id = 1")
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try migrated.mediaItems(inFolder: 1)
    }
}

@Test func migratingVersionTwoCatalogAddsPresentMissingFlag() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-missing-migration-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }
    do {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try CatalogDatabase.migrator.migrate(queue, upTo: "v2_index_jobs")
        try queue.write { db in
            try insertVolume(db)
            try insertRootFolder(db)
            try insertMediaItem(db)
        }
        try queue.close()
    }

    let migrated = try CatalogDatabase(path: url.path)
    let items = try migrated.mediaItems(inFolder: 1)
    #expect(items.count == 1)
    #expect(!items[0].isMissing)
    #expect(throws: DatabaseError.self) {
        try migrated.write { db in
            try db.execute(sql: "UPDATE media_items SET is_missing = 7 WHERE id = 1")
        }
    }
}

@Test func upsertMediaItemsRestoresMissingItemAndPreservesIdentity() throws {
    let database = try makeDatabase()
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try database.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let path = try RelativePath("Library/photo.jpg")
    let first = try MediaItemDraft(
        volumeID: root.volumeID,
        folderID: root.id,
        kind: .photo,
        path: path,
        randomKey: try #require(RandomKey(10)),
        metadata: .photo(try PhotoMetadata(width: 10, height: 10)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 2_000
    )
    try database.upsertMediaItems([first])
    let original = try #require(try database.mediaItems(inFolder: root.id).first)
    try database.markMediaItemsMissing(ids: [original.id])
    let missing = try #require(try database.mediaItems(inFolder: root.id).first)
    #expect(missing.isMissing)

    let restoredDraft = try MediaItemDraft(
        volumeID: root.volumeID,
        folderID: root.id,
        kind: .photo,
        path: path,
        randomKey: try #require(RandomKey(99)),
        metadata: .photo(try PhotoMetadata(width: 20, height: 10)),
        fileSize: 150,
        modifiedAt: 1_500,
        dateAdded: 9_999
    )
    try database.upsertMediaItems([restoredDraft])
    let restored = try #require(try database.mediaItems(inFolder: root.id).first)
    #expect(!restored.isMissing)
    #expect(restored.id == original.id)
    #expect(restored.randomKey == original.randomKey)
    #expect(restored.dateAdded == original.dateAdded)
    #expect(restored.metadata == .photo(try PhotoMetadata(width: 20, height: 10)))
    #expect(restored.fileSize == 150)
    #expect(restored.modifiedAt == 1_500)
}

@Test func migratingVersionOneCatalogAddsIndexJobsWithoutLosingData() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-upgrade-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }

    do {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try CatalogDatabase.migrator.migrate(queue, upTo: "v1_catalog_schema")
        try queue.write { db in
            try insertVolume(db)
            try insertRootFolder(db)
            try insertMediaItem(db)
        }
        try queue.close()
    }

    let catalog = try CatalogDatabase(path: url.path)
    #expect(try catalog.folders().count == 1)
    #expect(try catalog.rootFolder()?.indexState == .notIndexed)
    let folders = try catalog.folders()
    let plan = try IndexScope.everything.plan(rootID: 1, folders: folders)
    let job = try catalog.applyIndexScopePlan(plan, scope: .everything)
    #expect(job.status == .queued)
    let mediaCount = try catalog.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM media_items")
    }
    #expect(mediaCount == 1)
    let migratedItems = try catalog.mediaItems(inFolder: 1)
    #expect(migratedItems.count == 1)
    #expect(migratedItems.first?.isMissing == false)
}

@Test func reopeningCatalogPreservesFolderScopeAndInterruptedState() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-folder-job-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }

    var childID: Int64 = 0
    do {
        let catalog = try CatalogDatabase(path: url.path)
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        let root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
        childID = try catalog.write { db in
            let path = try RelativePath("Library/2024")
            try db.execute(
                sql: """
                    INSERT INTO folders
                        (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
                    VALUES (1, 1, ?, ?, ?, 'notIndexed')
                    """,
                arguments: [path.lastComponent, path.displayPath, path.canonicalKey]
            )
            return db.lastInsertedRowID
        }
        let scope = try IndexScope.folders([childID])
        let plan = try scope.plan(rootID: root.id, folders: try catalog.folders())
        _ = try catalog.applyIndexScopePlan(plan, scope: scope)
        _ = try catalog.startNextIndexJob()
        _ = try catalog.interruptActiveIndexJob()
    }

    let reopened = try CatalogDatabase(path: url.path)
    let active = try #require(try reopened.activeIndexJob())
    #expect(active.status == .interrupted)
    #expect(active.scope == (try IndexScope.folders([childID])))
    #expect(try reopened.folders().first(where: { $0.id == childID })?.indexState == .notIndexed)

    let resumed = try #require(try reopened.startNextIndexJob())
    #expect(resumed.status == .running)
    #expect(try reopened.folders().first(where: { $0.id == childID })?.indexState == .indexing)
    _ = try reopened.markFolderIndexed(folderID: childID, checkedAt: 1_000)
    #expect(try reopened.completeActiveIndexJob()?.status == .completed)
}

@Test func storedJobWithMissingFolderReferenceIsInvalidStoredData() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-corrupt-job-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }

    do {
        let catalog = try CatalogDatabase(path: url.path)
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        _ = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
    }

    do {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = false
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try queue.write { db in
            let jobID = try insertIndexJob(db, scopeKind: "folders", status: "queued")
            try db.execute(
                sql: "INSERT INTO index_job_folders (job_id, folder_id) VALUES (?, 999999)",
                arguments: [jobID]
            )
        }
        try queue.close()
    }

    let reopened = try CatalogDatabase(path: url.path)
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try reopened.activeIndexJob()
    }
}

@Test func reopeningCatalogPersistsIndexJobsAndFolderStates() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-jobs-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }

    do {
        let catalog = try CatalogDatabase(path: url.path)
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        let root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
        let firstPlan = try IndexScope.everything.plan(rootID: root.id, folders: try catalog.folders())
        let firstJob = try catalog.applyIndexScopePlan(firstPlan, scope: .everything)
        #expect(firstJob.status == .queued)
        _ = try catalog.startNextIndexJob()
        _ = try catalog.markFolderIndexed(folderID: root.id, checkedAt: 1_000)
        #expect(try catalog.completeActiveIndexJob()?.status == .completed)

        let secondPlan = try IndexScope.everything.plan(rootID: root.id, folders: try catalog.folders())
        let secondJob = try catalog.applyIndexScopePlan(secondPlan, scope: .everything)
        #expect(secondJob.status == .queued)
    }

    let reopened = try CatalogDatabase(path: url.path)
    let active = try #require(try reopened.activeIndexJob())
    #expect(active.status == .queued)
    #expect(active.scope == .everything)
    #expect(try reopened.folders().first(where: { $0.id == active.rootID })?.indexState == .indexing)
    let jobCount = try reopened.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM index_jobs")
    }
    #expect(jobCount == 2)
}

@Test func upsertMediaItemsPreservesQuickHashOnlyWhenIdentityStays() throws {
    let database = try makeDatabase()
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try database.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let folder = try database.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/2024"),
        indexState: .notIndexed
    )
    let path = try RelativePath("Library/2024/photo.jpg")
    let hash = String(repeating: "a", count: 64)

    func draft(
        width: Int,
        fileSize: Int64,
        modifiedAt: Int64,
        dateAdded: Int64 = 2_000,
        randomKey: Int64 = 10
    ) throws -> MediaItemDraft {
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: folder.id,
            kind: .photo,
            path: path,
            randomKey: try #require(RandomKey(randomKey)),
            metadata: .photo(try PhotoMetadata(width: width, height: 10)),
            fileSize: fileSize,
            modifiedAt: modifiedAt,
            dateAdded: dateAdded
        )
    }

    try database.upsertMediaItems([try draft(width: 10, fileSize: 100, modifiedAt: 1_000)])
    try database.write { db in
        try db.execute(
            sql: "UPDATE media_items SET quick_hash = ? WHERE canonical_key = ?",
            arguments: [hash, path.canonicalKey]
        )
    }
    let fingerprint = try ContentFingerprint(fileSize: 100, sha256: hash)
    #expect(try database.mediaItems(inFolder: folder.id).first?.contentFingerprint == fingerprint)

    // Same size and modification time keeps the cached fingerprint.
    try database.upsertMediaItems([
        try draft(width: 20, fileSize: 100, modifiedAt: 1_000, dateAdded: 9_999, randomKey: 99),
    ])
    let preserved = try #require(try database.mediaItems(inFolder: folder.id).first)
    #expect(preserved.contentFingerprint == fingerprint)
    #expect(preserved.metadata == .photo(try PhotoMetadata(width: 20, height: 10)))
    #expect(preserved.dateAdded == 2_000)
    #expect(preserved.randomKey.rawValue == 10)

    // A changed modification time alone clears the stale fingerprint.
    try database.upsertMediaItems([try draft(width: 20, fileSize: 100, modifiedAt: 1_001)])
    #expect(try database.mediaItems(inFolder: folder.id).first?.contentFingerprint == nil)

    // A changed size alone also clears the fingerprint.
    try database.write { db in
        try db.execute(
            sql: "UPDATE media_items SET quick_hash = ? WHERE canonical_key = ?",
            arguments: [hash, path.canonicalKey]
        )
    }
    try database.upsertMediaItems([try draft(width: 20, fileSize: 101, modifiedAt: 1_001)])
    #expect(try database.mediaItems(inFolder: folder.id).first?.contentFingerprint == nil)
}

@Test func addRootFolderRollsBackVolumeWhenRootInsertFails() throws {
    let database = try makeDatabase()
    try database.write { db in
        try db.execute(
            sql: """
                CREATE TRIGGER fail_root_insert
                BEFORE INSERT ON folders
                BEGIN
                    SELECT RAISE(ABORT, 'forced failure');
                END
                """
        )
    }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let command = AddRootFolderCommand(
        volumeIdentity: identity,
        rootPath: try RelativePath("Library")
    )

    #expect(throws: CatalogError.storageFailure) {
        _ = try database.addRootFolder(command)
    }
    let volumeCount = try database.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM volumes")
    }
    #expect(volumeCount == 0)
    #expect(try database.rootFolder() == nil)
}

@Test func addRootFolderReusesExistingNormalizedVolume() throws {
    let database = try makeDatabase()
    try database.write { db in
        try db.execute(
            sql: "INSERT INTO volumes (id, identity_key, kind) VALUES (7, 'nas.local/photos', 'network')"
        )
    }
    let identity = try #require(VolumeIdentity(networkServer: "NAS.LOCAL", share: "Photos"))
    let root = try database.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    #expect(root.volumeID == 7)
    let volumeCount = try database.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM volumes")
    }
    #expect(volumeCount == 1)
    #expect(try database.volume(matching: identity)?.id == 7)
}

@Test func addRootFolderHandlesCombiningMarkInShareAndRootName() throws {
    let database = try makeDatabase()
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "\u{0301}share"))
    let rootPath = try RelativePath("Photos/\u{0301}album")
    let root = try database.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: rootPath)
    )
    #expect(root.displayName == "\u{0301}album")
    #expect(try database.rootFolder() == root)
    #expect(try database.volume(matching: identity)?.identity == identity)
    let storedName = try database.read { db in
        try String.fetchOne(db, sql: "SELECT display_name FROM folders WHERE id = 1")
    }
    #expect(storedName == "\u{0301}album")
}

@Test func migratingVersionFourCatalogAddsFolderCanonicalIndexAndKeepsItems() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-id-snapshot-migration-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }
    do {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try CatalogDatabase.migrator.migrate(queue, upTo: "v4_media_item_provisional")
        try queue.write { db in
            try insertVolume(db)
            try insertRootFolder(db)
            try insertMediaItem(db, displayName: "z.jpg", displayPath: "Library/z.jpg", canonicalKey: "library/z.jpg")
            try insertMediaItem(db, displayName: "a.jpg", displayPath: "Library/a.jpg", canonicalKey: "library/a.jpg")
        }
        try queue.close()
    }

    let migrated = try CatalogDatabase(path: url.path)
    #expect(try migrated.mediaItemIDs(inFolder: 1) == [2, 1])
}

@Test func folderIDSnapshotQueryUsesCoveringCanonicalIndex() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let details: [String] = try catalog.write { db in
        let rows = try Row.fetchAll(
            db,
            sql: """
                EXPLAIN QUERY PLAN
                SELECT id FROM media_items
                WHERE folder_id = ? ORDER BY canonical_key, id
                """,
            arguments: [1]
        )
        return rows.map { $0["detail"] as String }
    }
    #expect(details.contains { $0.contains("idx_media_items_folder_canonical_key_id") })
    #expect(!details.contains { $0.contains("TEMP B-TREE") })
}
