import Foundation
import GRDB
import LibraryShape
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// Benchmark of how long a label waits while a large folder that is gone from the NAS goes missing with
// everything inside it (#903), or gets another name in the catalog (#643). The catalog has one writer, so a label waits for whatever writes before it.
//
// Someone sets the label of a photo again and again meanwhile. The longest of these times is what counts.
// The goal is less than 100 ms.

private struct WrongResult: Error {
    let reason: String
}

private func milliseconds(_ duration: Duration) -> Double { duration / .milliseconds(1) }

private func text(_ value: Double) -> String { String(format: "%.1f", value) }

/// Changes the label of a photo again and again on a thread of its own, like a user who never stops, and
/// notes how long each change took.
private final class Labeler: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [Double] = []
    private var isDone = false
    private let ended = DispatchSemaphore(value: 0)

    init(_ catalog: CatalogDatabase, _ photo: MediaItem) {
        Thread.detachNewThread { [self] in
            var label = Label.red
            while !lock.withLock({ isDone }) {
                let time = ContinuousClock().measure { _ = try? catalog.setMediaItemColorLabels([photo], label: label) }
                lock.withLock { times.append(milliseconds(time)) }
                label = label == .red ? .blue : .red
                usleep(500)
            }
            ended.signal()
        }
        usleep(20_000)
        lock.withLock { times = [] }
    }

    /// The longest time that a change took.
    func stop() -> Double {
        usleep(5_000)
        lock.withLock { isDone = true }
        ended.wait()
        return times.max() ?? .infinity
    }
}

/// The library has the shape of a real one with ten photos in each folder, and two more folders: one with
/// 270,000 photos, and one with 10,000 folders right in it.
private func fill(_ path: String, with folders: [LibraryFolders.Folder]) throws -> (large: Int64, wide: Int64) {
    let catalog = try CatalogDatabase(path: path)
    guard let identity = VolumeIdentity(networkServer: "server", share: "share") else {
        throw WrongResult(reason: "The volume has no identity.")
    }
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: folders[0].path))
    let (large, wide) = (Int64(folders.count + 1), Int64(folders.count + 2))
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        let insert = try db.makeStatement(sql: """
            INSERT INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key, index_state)
            VALUES (?, ?, ?, ?, ?, ?, 'notIndexed')
            """)
        for folder in folders.dropFirst() {
            try insert.execute(arguments: [
                folder.id, root.volumeID, folder.parentID, folder.name, folder.path.displayPath, folder.path.canonicalKey,
            ])
        }
        for (id, name) in [(large, "large"), (wide, "wide")] {
            try insert.execute(arguments: [id, root.volumeID, 1, name, "library/\(name)", "library/\(name)"])
        }
        for number in 1...10_000 {
            let name = "library/wide/\(number)"
            try insert.execute(arguments: [wide + Int64(number), root.volumeID, wide, "\(number)", name, name])
        }
        try db.execute(sql: """
            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 270000)
            INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size, modified_at,
                date_added, quick_hash, color_label)
            SELECT folders.id, 'photo', 'img_' || n || '.jpg', 'img_' || n || '.jpg', 1000000 + n * 7 + folders.id,
                n, 1, randomblob(32), CASE WHEN n % 20 = 0 THEN 'red' END
            FROM folders CROSS JOIN numbers WHERE n <= CASE folders.id WHEN \(large) THEN 270000 ELSE 10 END
            """)
    }
    try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    try queue.close()
    return (large, wide)
}

func measureMissingFolders(in directory: URL) async throws {
    guard let shape = LibraryShape(changing: "folders=48000") else { throw WrongResult(reason: "There is no usual shape.") }
    let library = try LibraryFolders(shape)
    let path = directory.appendingPathComponent("missing.sqlite").path
    let (large, wide) = try fill(path, with: library.folders)
    let catalog = try CatalogDatabase(path: path)
    guard let photo = try catalog.mediaItems(inFolder: 1).first else { throw WrongResult(reason: "There is no photo.") }
    let half = library.folder(
        withShare: 0.2, of: Dictionary(uniqueKeysWithValues: library.folders.map { ($0.id, 1) })).id
    print("\n\(shape)\n")
    print("| Median and longest of 5 | Folders | Photos | Takes | Longest | A label waits | Longest |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    for (name, id) in [("Many photos", large), ("Many folders", half), ("Many folders in one", wide)] {
        var took: [Double] = []
        var waited: [Double] = []
        for _ in 0..<5 {
            let queue = try DatabaseQueue(path: path)
            try await queue.write { db in
                try db.execute(sql: """
                    UPDATE folders SET index_state = 'indexed', last_checked_at = 1, is_missing = 0;
                    UPDATE media_items SET is_missing = 0, missing_since = NULL WHERE is_missing = 1
                    """)
            }
            _ = try await queue.writeWithoutTransaction { try $0.checkpoint(.truncate) }
            try queue.close()
            let labeler = Labeler(catalog, photo)
            took.append(milliseconds(try ContinuousClock().measure { try markMissing(id, in: catalog) }))
            waited.append(labeler.stop())
        }
        let (folderCount, photoCount) = try await DatabaseQueue(path: path).read { db in
            (try Int.fetchOne(db, sql: "SELECT count(*) FROM folders WHERE is_missing = 1") ?? 0,
             try Int.fetchOne(db, sql: "SELECT count(*) FROM media_items WHERE is_missing = 1") ?? 0)
        }
        guard folderCount > 0, photoCount > 1_000 else { throw WrongResult(reason: "\(name): nothing is missing.") }
        print("| \(name) | \(folderCount) | \(photoCount) | \(text(took.sorted()[2])) ms | \(text(took.max() ?? 0)) ms |",
              "\(text(waited.sorted()[2])) ms | \(text(waited.max() ?? 0)) ms |")
    }
}

/// Gives another name to a folder with 50,000 photos, and to one with 10,000 folders right in it, which are
/// the most that a folder to compare can have. All their labeled photos count as compared.
func measureRenamedFolders(in directory: URL) async throws {
    guard let shape = LibraryShape(changing: "folders=48000") else { throw WrongResult(reason: "There is no usual shape.") }
    let path = directory.appendingPathComponent("renamed.sqlite").path
    let (large, wide) = try fill(path, with: LibraryFolders(shape).folders)
    try await DatabaseQueue(path: path).write { db in
        // The number of a photo in its folder is its time. A label is taken off first, because the catalog
        // refuses to delete a labeled photo.
        try db.execute(sql: """
            UPDATE media_items SET color_label = NULL WHERE folder_id = \(large);
            DELETE FROM media_items WHERE folder_id = \(large) AND modified_at > 50000
            """)
    }
    print("\n| Another name, median and longest of 20 | Folders | Photos | Labeled | Takes | Longest | A label waits | Longest |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|")
    for (name, id, labeledShare) in [
        ("Many photos", large, 24), ("Many photos, all labeled", large, 100), ("Many folders in one", wide, 24),
    ] {
        let inside = "(folder_id = \(id) OR folder_id IN (SELECT id FROM folders WHERE parent_id = \(id)))"
        let (folderCount, photoCount, compared) = try await DatabaseQueue(path: path).write { db in
            try db.execute(sql: "UPDATE media_items SET color_label = 'red' WHERE \(inside) AND id % 100 < \(labeledShare)")
            var compared: [Int64: ComparedPhoto] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT id, modified_at, file_size, lower(hex(quick_hash)) FROM media_items
                WHERE \(inside) AND color_label IS NOT NULL
                """) {
                compared[row[0]] = ComparedPhoto(
                    modifiedAt: row[1], fingerprint: try ContentFingerprint(fileSize: row[2], sha256: row[3]))
            }
            return (
                try Int.fetchOne(db, sql: "SELECT count(*) FROM folders WHERE id = \(id) OR parent_id = \(id)") ?? 0,
                try Int.fetchOne(db, sql: "SELECT count(*) FROM media_items WHERE \(inside)") ?? 0, compared)
        }
        var took: [Double] = []
        var waited: [Double] = []
        for _ in 0..<20 {
            let queue = try DatabaseQueue(path: path)
            try await queue.write {
                try $0.execute(sql: "UPDATE folders SET index_state = 'indexed', last_checked_at = 1, listed_modified_at = 1")
            }
            _ = try await queue.writeWithoutTransaction { try $0.checkpoint(.truncate) }
            try queue.close()
            // Opened again, so that SQLite has nothing in its own memory. macOS still has the file in its.
            let catalog = try CatalogDatabase(path: path)
            guard let photo = try catalog.mediaItems(inFolder: 1).first, let old = try catalog.folder(id: id)?.path else {
                throw WrongResult(reason: "There is no photo or folder.")
            }
            let new = try RelativePath(old.lastComponent.hasSuffix(" in Rome") ? "library/\(id)" : "library/\(id) in Rome")
            let labeler = Labeler(catalog, photo)
            var result = FolderRename.refused
            took.append(milliseconds(try ContinuousClock().measure {
                result = try catalog.renameFolder(id, from: old, to: new, compared: compared, absent: [])
            }))
            waited.append(labeler.stop())
            guard case .renamed(let ids, _) = result, ids.count == folderCount else {
                throw WrongResult(reason: "\(name): not renamed.")
            }
        }
        print("| \(name) | \(folderCount) | \(photoCount) | \(compared.count) |",
              "\(text(took.sorted()[10])) ms | \(text(took.max() ?? 0)) ms |",
              "\(text(waited.sorted()[10])) ms | \(text(waited.max() ?? 0)) ms |")
    }
}

/// Does what `CatalogIndexer.markMissing` does, with steps of the same size.
private func markMissing(_ folderID: Int64, in catalog: CatalogDatabase) throws {
    _ = try catalog.foldersInside(folderID: folderID)
    while try !catalog.markFolderMissing(folderID: folderID, limit: stepSize) {}
}

/// `CatalogIndexer.missingPerStep`.
private let stepSize = 500
