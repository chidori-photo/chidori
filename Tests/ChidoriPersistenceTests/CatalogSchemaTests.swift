import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func makeDatabase() throws -> CatalogDatabase {
    try CatalogDatabase(path: ":memory:")
}

private func insertVolume(
    _ db: Database,
    id: Int64 = 1,
    key: String = "nas.local/photos",
    kind: String = "network"
) throws {
    try db.execute(
        sql: "INSERT INTO volumes (id, identity_key, kind) VALUES (?, ?, ?)",
        arguments: [id, key, kind]
    )
}

private func insertRootFolder(
    _ db: Database,
    volumeID: Int64 = 1,
    indexState: String = "notIndexed"
) throws {
    try db.execute(
        sql: """
            INSERT INTO folders
                (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
            VALUES (?, NULL, 'Library', 'Library', 'library', ?)
            """,
        arguments: [volumeID, indexState]
    )
}

private func insertMediaItem(
    _ db: Database,
    volumeID: Int64 = 1,
    folderID: Int64 = 1,
    kind: String = "photo",
    displayName: String = "IMG_0001.JPG",
    displayPath: String = "Library/IMG_0001.JPG",
    canonicalKey: String = "library/img_0001.jpg",
    randomKey: Int64 = 42,
    quickHash: String? = nil
) throws {
    try db.execute(
        sql: """
            INSERT INTO media_items
                (root_id, volume_id, folder_id, kind, display_name, display_path,
                 canonical_key, random_key, capture_date, width, height, orientation,
                 duration_ms, codec, file_size, modified_at, date_added, quick_hash)
            VALUES (1, ?, ?, ?, ?, ?, ?, ?, NULL, NULL, NULL, NULL, NULL, NULL,
                    1234, 1000, 1000, ?)
            """,
        arguments: [
            volumeID, folderID, kind, displayName, displayPath, canonicalKey, randomKey, quickHash
        ]
    )
}

@Test func reopeningCatalogKeepsSchemaAndData() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-schema-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }

    do {
        let first = try CatalogDatabase(path: url.path)
        try first.write { db in
            try insertVolume(db)
            try insertRootFolder(db)
        }
    }

    let reopened = try CatalogDatabase(path: url.path)
    let volumeCount = try reopened.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM volumes")
    }
    let folderCount = try reopened.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM folders")
    }
    #expect(volumeCount == 1)
    #expect(folderCount == 1)
}

@Test func volumesEnforceUniqueIdentityAndKind() throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try insertVolume(db, id: 2)
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try insertVolume(db, id: 2, key: "other.local/photos", kind: "bogus")
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try insertVolume(db, id: 2, key: "NAS.LOCAL/Photos")
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try insertVolume(db, id: 2, key: "nas.local/photos", kind: "local")
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try insertVolume(db, id: 2, key: "not-a-network-key", kind: "network")
        }
    }
}

@Test func rootFolderCannotBeDeleted() throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "DELETE FROM folders WHERE id = 1")
        }
    }
    let folderCount = try database.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM folders")
    }
    #expect(folderCount == 1)
}

@Test func foldersAndMediaItemsMustShareTheRootVolume() throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertVolume(db, id: 2, key: "other.local/photos")
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO folders
                        (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
                    VALUES (2, 1, 'Other', 'Other', 'other', 'notIndexed')
                    """
            )
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try insertMediaItem(
                db,
                volumeID: 2,
                displayName: "other.jpg",
                displayPath: "Other/other.jpg",
                canonicalKey: "other/other.jpg"
            )
        }
    }
}

@Test func catalogAllowsOneRootFolderAndTracksIndexStateAndCanonicalPaths() throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try insertRootFolder(db)
        }
    }

    try database.write { db in
        try db.execute(
            sql: """
                INSERT INTO folders
                    (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
                VALUES (1, 1, '2024', 'Library/2024', 'library/2024', 'indexed')
                """
        )
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO folders
                        (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
                    VALUES (1, 1, '2024-copy', 'Library/2024-copy', 'library/2024', 'notIndexed')
                    """
            )
        }
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO folders
                        (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
                    VALUES (1, 1, '2025', 'Library/2025', 'library/2025', 'bogus')
                    """
            )
        }
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO folders
                        (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
                    VALUES (999, 1, '2025', 'Library/2025', 'library/2025', 'notIndexed')
                    """
            )
        }
    }
}

@Test func mediaItemsEnforceKindRandomKeyMetadataAndNullability() throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db, kind: "photo", randomKey: 42, quickHash: nil)
        try insertMediaItem(
            db,
            kind: "video",
            displayName: "clip.mkv",
            displayPath: "Library/clip.mkv",
            canonicalKey: "library/clip.mkv",
            randomKey: 0,
            quickHash: "duplicate-hash"
        )
        try insertMediaItem(
            db,
            kind: "unsupported",
            displayName: "notes.txt",
            displayPath: "Library/notes.txt",
            canonicalKey: "library/notes.txt",
            randomKey: Int64.max,
            quickHash: "duplicate-hash"
        )
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try insertMediaItem(db, kind: "audio", canonicalKey: "library/audio.wav")
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try insertMediaItem(
                db,
                displayName: "negative.jpg",
                displayPath: "Library/negative.jpg",
                canonicalKey: "library/negative.jpg",
                randomKey: -1
            )
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try insertMediaItem(db)
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE media_items SET orientation = 9 WHERE id = 1")
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE media_items SET width = -1 WHERE id = 1")
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE media_items SET duration_ms = -1 WHERE id = 2")
        }
    }

    // STRICT tables reject wrong storage classes and out-of-range integers.
    for literal in ["'abc'", "1.5", "9223372036854775808"] {
        #expect(throws: DatabaseError.self) {
            try database.write { db in
                try db.execute(sql: "UPDATE media_items SET random_key = \(literal) WHERE id = 1")
            }
        }
    }
    for column in ["width", "height", "duration_ms", "file_size", "orientation"] {
        #expect(throws: DatabaseError.self) {
            try database.write { db in
                try db.execute(sql: "UPDATE media_items SET \(column) = 'abc' WHERE id = 1")
            }
        }
    }
}

@Test func mediaItemIDsAreNotReusedAfterDeletion() throws {
    let database = try makeDatabase()
    let firstID = try database.write { db -> Int64 in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
        return try Int64.fetchOne(db, sql: "SELECT id FROM media_items") ?? -1
    }
    try database.write { db in
        try db.execute(sql: "DELETE FROM media_items")
    }
    let secondID = try database.write { db -> Int64 in
        try insertMediaItem(
            db,
            displayName: "IMG_0002.JPG",
            displayPath: "Library/IMG_0002.JPG",
            canonicalKey: "library/img_0002.jpg"
        )
        return try Int64.fetchOne(db, sql: "SELECT id FROM media_items") ?? -1
    }
    #expect(firstID == 1)
    #expect(secondID > firstID)
}

@Test func rootFolderRejectsNonCanonicalStoredPathsAndNames() throws {
    for (displayName, displayPath) in [
        ("Library", "Library/"),
        ("Library", "Library//"),
        ("Wrong", "Library"),
    ] {
        let database = try makeDatabase()
        try database.write { db in
            try insertVolume(db)
            try db.execute(
                sql: """
                    INSERT INTO folders
                        (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
                    VALUES (1, NULL, ?, ?, 'library', 'notIndexed')
                    """,
                arguments: [displayName, displayPath]
            )
        }
        #expect(throws: CatalogError.invalidStoredData) {
            _ = try database.rootFolder()
        }
        #expect(throws: CatalogError.invalidStoredData) {
            _ = try database.folders()
        }
    }
}

private func insertIndexJob(
    _ db: Database,
    rootID: Int64 = 1,
    scopeKind: String = "everything",
    status: String = "queued"
) throws -> Int64 {
    try db.execute(
        sql: "INSERT INTO index_jobs (root_id, scope_kind, status) VALUES (?, ?, ?)",
        arguments: [rootID, scopeKind, status]
    )
    return db.lastInsertedRowID
}

@Test func indexJobsSchemaEnforcesConstraintsAndSingleActiveJob() throws {
    let database = try makeDatabase()
    let firstID = try database.write { db -> Int64 in
        try insertVolume(db)
        try insertRootFolder(db)
        return try insertIndexJob(db)
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            _ = try insertIndexJob(db, status: "running")
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            _ = try insertIndexJob(db, status: "interrupted")
        }
    }
    let secondJobID = try database.write { db -> Int64 in
        _ = try insertIndexJob(db, status: "completed")
        let second = try insertIndexJob(db, status: "completed")
        try db.execute(
            sql: "UPDATE index_jobs SET status = 'completed' WHERE id = ?",
            arguments: [firstID]
        )
        return second
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            _ = try insertIndexJob(db, scopeKind: "bogus")
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            _ = try insertIndexJob(db, status: "bogus")
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            _ = try insertIndexJob(db, rootID: 422)
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(
                sql: "INSERT INTO index_jobs (root_id, scope_kind, status) VALUES (1, 'everything', 7)"
            )
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(
                sql: "INSERT INTO index_job_folders (job_id, folder_id) VALUES (?, 999999)",
                arguments: [secondJobID]
            )
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(
                sql: "INSERT INTO index_job_folders (job_id, folder_id) VALUES (999999, 1)"
            )
        }
    }
}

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

@Test func mediaItemsReadRejectsCorruptMissingFlag() throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(sql: "UPDATE media_items SET is_missing = 7 WHERE id = 1")
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.mediaItems(inFolder: 1)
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
    #expect(try reopened.folders().first(where: { $0.id == childID })?.indexState == .stale)

    let resumed = try #require(try reopened.startNextIndexJob())
    #expect(resumed.status == .running)
    #expect(try reopened.folders().first(where: { $0.id == childID })?.indexState == .indexing)
    _ = try reopened.markFolderIndexed(folderID: childID)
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
        _ = try catalog.markFolderIndexed(folderID: root.id)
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

@Test func foldersReadRejectsNonPositiveStoredIDs() throws {
    let negativeFolder = try makeDatabase()
    try negativeFolder.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try db.execute(sql: """
            INSERT INTO folders
                (id, volume_id, parent_id, display_name, display_path, canonical_key, index_state)
            VALUES (-5, 1, 1, 'Bad', 'Library/Bad', 'library/bad', 'notIndexed')
            """)
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try negativeFolder.folders()
    }

    let negativeVolume = try makeDatabase()
    try negativeVolume.write { db in
        try db.execute(
            sql: "INSERT INTO volumes (id, identity_key, kind) VALUES (-2, 'nas.local/photos', 'network')"
        )
        try insertRootFolder(db, volumeID: -2)
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try negativeVolume.folders()
    }
}

@Test func mediaItemsReadRejectsCorruptStoredRows() throws {
    let badHash = String(repeating: "A", count: 64)
    let corruptions = [
        "UPDATE media_items SET display_name = 'Wrong'",
        "UPDATE media_items SET canonical_key = 'Library/IMG_0001.JPG'",
        "UPDATE media_items SET display_path = '/Library/IMG_0001.JPG'",
        "UPDATE media_items SET display_path = 'Elsewhere/IMG_0001.JPG', canonical_key = 'elsewhere/img_0001.jpg'",
        "UPDATE media_items SET duration_ms = 5",
        "UPDATE media_items SET kind = 'video', orientation = 6",
        "UPDATE media_items SET kind = 'video', codec = 'bad codec'",
        "UPDATE media_items SET kind = 'unsupported', width = 10",
        "UPDATE media_items SET kind = 'unsupported', capture_date = 5",
        "UPDATE media_items SET quick_hash = '\(badHash)'",
        "UPDATE media_items SET quick_hash = 'abc'",
    ]

    for sql in corruptions {
        let database = try makeDatabase()
        try database.write { db in
            try insertVolume(db)
            try insertRootFolder(db)
            try insertMediaItem(db)
            try db.execute(sql: sql)
        }
        #expect(throws: CatalogError.invalidStoredData) {
            _ = try database.mediaItems(inFolder: 1)
        }
    }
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

@Test func folderIndexStateCountsRejectsUnknownStoredState() throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(sql: "UPDATE folders SET index_state = 'bogus' WHERE id = 1")
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.folderIndexStateCounts()
    }
}

@Test func idLookupsRejectCorruptStoredRows() throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try db.execute(sql: "UPDATE volumes SET identity_key = 'NAS.LOCAL/photos' WHERE id = 1")
        try db.execute(
            sql: "UPDATE folders SET display_path = 'Library/', canonical_key = 'library/' WHERE id = 1"
        )
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.volume(id: 1)
    }
    #expect(try database.volume(id: 999_999) == nil)
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.folder(id: 1)
    }
    #expect(try database.folder(id: 999_999) == nil)
}

@Test func volumeLookupRejectsNonCanonicalStoredIdentity() throws {
    let database = try makeDatabase()
    try database.write { db in
        try db.execute(
            sql: "INSERT INTO volumes (id, identity_key, kind) VALUES (1, 'NAS.LOCAL/Photos', 'network')"
        )
    }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.volume(matching: identity)
    }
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

@Test func queryPlansUseCatalogIndexes() throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db, randomKey: 10)
        try insertMediaItem(
            db,
            displayName: "IMG_0002.JPG",
            displayPath: "Library/IMG_0002.JPG",
            canonicalKey: "library/img_0002.jpg",
            randomKey: 20
        )
    }

    let randomPlan = try database.read { db -> String in
        let rows = try Row.fetchAll(
            db,
            sql: "EXPLAIN QUERY PLAN SELECT id FROM media_items ORDER BY random_key, id LIMIT 5000"
        )
        return rows.map { "\($0["detail"] ?? "")" }.joined(separator: " | ").lowercased()
    }
    #expect(randomPlan.contains("using covering index"))
    #expect(randomPlan.contains("idx_media_items_random_key_id"))

    let folderPlan = try database.read { db -> String in
        let rows = try Row.fetchAll(
            db,
            sql: """
                EXPLAIN QUERY PLAN
                SELECT id FROM media_items WHERE folder_id = 1 ORDER BY random_key, id LIMIT 5000
                """
        )
        return rows.map { "\($0["detail"] ?? "")" }.joined(separator: " | ").lowercased()
    }
    #expect(folderPlan.contains("using covering index"))
    #expect(folderPlan.contains("idx_media_items_folder_random_key_id"))
}
