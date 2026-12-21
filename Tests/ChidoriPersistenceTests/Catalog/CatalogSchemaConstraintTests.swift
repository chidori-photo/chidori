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
