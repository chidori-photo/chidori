// Covers features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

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

@Test func foldersMustShareTheRootVolumeAndItemsNeedAFolder() throws {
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
            try insertMediaItem(db, folderID: 99)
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

@Test func mediaItemsEnforceKindMetadataAndNullability() throws {
    let sameHash = Data(repeating: 7, count: 32)
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db, kind: "photo", quickHash: nil)
        try insertMediaItem(
            db,
            kind: "video",
            displayName: "clip.mkv",
            canonicalName: "clip.mkv",
            quickHash: sameHash
        )
        try insertMediaItem(
            db,
            kind: "unsupported",
            displayName: "notes.txt",
            canonicalName: "notes.txt",
            quickHash: sameHash
        )
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try insertMediaItem(db, kind: "audio", canonicalName: "audio.wav")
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

    for column in ["display_name", "canonical_name", "other_name"] {
        #expect(throws: DatabaseError.self) {
            try database.write { db in
                try db.execute(sql: "UPDATE media_items SET \(column) = '' WHERE id = 1")
            }
        }
    }

    // STRICT tables reject wrong storage classes and out-of-range integers.
    for literal in ["'abc'", "1.5", "9223372036854775808"] {
        #expect(throws: DatabaseError.self) {
            try database.write { db in
                try db.execute(sql: "UPDATE media_items SET file_size = \(literal) WHERE id = 1")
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

@Test func replacedFingerprintsAreStoredAsAPairAndIndexed() throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
    }
    try database.write { db in
        try db.execute(sql: """
            UPDATE media_items
            SET replaced_size = 1234, replaced_hash = zeroblob(32)
            WHERE id = 1
            """)
    }
    let stored = try database.read { db in
        try Int.fetchOne(
            db,
            sql: """
                SELECT COUNT(*) FROM media_items
                WHERE id = 1 AND replaced_size = 1234 AND replaced_hash = zeroblob(32)
                """
        )
    }
    #expect(stored == 1)
    for corruption in [
        "replaced_size = 1234, replaced_hash = NULL",
        "replaced_size = NULL, replaced_hash = zeroblob(32)",
        "replaced_size = -1, replaced_hash = zeroblob(32)",
        "replaced_size = 1234, replaced_hash = zeroblob(31)",
    ] {
        #expect(throws: DatabaseError.self) {
            try database.write { db in
                try db.execute(sql: "UPDATE media_items SET \(corruption) WHERE id = 1")
            }
        }
    }
    try database.write { db in
        try db.execute(sql: """
            UPDATE media_items
            SET is_provisional = 1, file_size = 4321, quick_hash = NULL
            WHERE id = 1
            """)
        let replacedPlan = try queryPlan(
            db,
            "SELECT id FROM media_items WHERE replaced_size = ? AND replaced_hash = ?",
            arguments: [1234, Data(repeating: 0, count: 32)]
        )
        #expect(replacedPlan.contains { $0.hasPrefix("SEARCH") }, "\(replacedPlan)")
        let provisionalPlan = try queryPlan(
            db,
            "SELECT id FROM media_items WHERE is_provisional = 1 AND file_size = ?",
            arguments: [4321]
        )
        #expect(provisionalPlan.contains { $0.hasPrefix("SEARCH") }, "\(provisionalPlan)")
        let hashedProvisionalPlan = try queryPlan(
            db,
            "SELECT id FROM media_items WHERE is_provisional = 1 AND quick_hash IS NOT NULL"
        )
        #expect(hashedProvisionalPlan.contains { $0.hasPrefix("SEARCH") }, "\(hashedProvisionalPlan)")
        let sizePlan = try queryPlan(
            db,
            "SELECT id FROM media_items WHERE file_size = ?",
            arguments: [4321]
        )
        #expect(sizePlan.contains { $0.hasPrefix("SEARCH") }, "\(sizePlan)")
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
            canonicalName: "img_0002.jpg"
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
            try db.execute(
                sql: "INSERT INTO index_jobs (scope_kind, status) VALUES ('everything', 7)"
            )
        }
    }
    // Only the user can choose to index everything.
    for (scopeKind, isAutomatic, isValid) in [("folders", 1, true), ("everything", 1, false), ("folders", 2, false)] {
        let error = #expect(throws: DatabaseError.self) {
            try database.write { db in
                try db.execute(
                    sql: "INSERT INTO index_jobs (scope_kind, status, is_automatic) VALUES (?, 'completed', ?)",
                    arguments: [scopeKind, isAutomatic]
                )
                // Undoes a valid row too.
                throw DatabaseError(message: "accepted")
            }
        }
        #expect((error?.message == "accepted") == isValid)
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

@Test(arguments: ["is_missing", "is_provisional"])
func mediaItemFlagsAreRefusedUnlessZeroOrOne(column: String) throws {
    let change = "UPDATE media_items SET \(column) = 7"
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
    }
    let item = try #require(try database.mediaItems(inFolder: 1).first)
    #expect(!item.isMissing && !item.isProvisional)
    #expect(throws: DatabaseError.self) {
        try database.write { try $0.execute(sql: change) }
    }
    try database.write { db in
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(sql: change)
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.mediaItems(inFolder: 1)
    }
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

@Test(arguments: [
    "display_name = 'Wrong'",
    "canonical_name = 'IMG_0001.JPG'",
    "display_name = 'Elsewhere/IMG_0001.JPG'",
    "display_name = 'Elsewhere/IMG_0001.JPG', canonical_name = 'elsewhere/img_0001.jpg'",
    "display_name = 'IMG_0001.JPG/'",
    "display_name = '..', canonical_name = '..'",
    "duration_ms = 5",
    "kind = 'video', orientation = 6",
    "kind = 'video', codec = 'bad codec'",
    "kind = 'unsupported', width = 10",
    "kind = 'unsupported', capture_date = 5",
    "quick_hash = zeroblob(31)",
])
func mediaItemsReadRejectsCorruptStoredRows(corruption: String) throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
        // The table's own checks refuse some of these, so turn them off.
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(sql: "UPDATE media_items SET \(corruption)")
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.mediaItems(inFolder: 1)
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.mediaItems(ids: [1])
    }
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
