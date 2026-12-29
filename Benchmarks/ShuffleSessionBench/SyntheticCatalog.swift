import Foundation
import GRDB
import ChidoriDomain
import ChidoriPersistence
import LibraryShape

/// A made-up catalog. The production code makes the schema; the rows are written
/// with SQL, because indexing millions of files one by one would take hours.
struct SyntheticCatalog {
    static let folderCount = LibraryShape.ofThisRun.folderCount

    private let queue: DatabaseQueue

    init(path: String) throws {
        // Opening it applies the migrations.
        _ = try CatalogDatabase(path: path)
        queue = try DatabaseQueue(path: path)
        // Losing this catalog in a power cut doesn't matter.
        try queue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA synchronous = OFF; PRAGMA cache_size = -1000000")
        }
    }

    /// Returns the ID of a folder that has, with its subfolders, about a twenty-sixth of the photos.
    func fill(photoCount: Int) throws -> Int64 {
        var random = SplitMix64(seed: 7)
        let library = try LibraryFolders(.ofThisRun)
        try queue.write { db in
            try db.execute(sql: "INSERT INTO volumes (identity_key, kind) VALUES ('server/share', 'network')")
            for folder in library.folders {
                try db.execute(
                    sql: """
                        INSERT INTO folders (volume_id, parent_id, display_name, display_path,
                            canonical_key, index_state, last_checked_at) VALUES (1, ?, ?, ?, ?, 'indexed', 1)
                        """,
                    arguments: [folder.parentID, folder.name, folder.path.displayPath, folder.path.canonicalKey])
            }
        }
        // In a random order of folders, so that the IDs don't follow the tree.
        var folders = Array(1...Self.folderCount)
        Self.shuffle(&folders, &random)
        var sizes = Self.folderSizes(photoCount: photoCount)
        Self.shuffle(&sizes, &random)
        var photos = LibraryPhotos(.ofThisRun, seed: 7)
        try queue.write { db in
            for (folderID, size) in zip(folders, sizes) {
                try Self.add(size, to: Int64(folderID), db, &random, &photos, firstNumber: 100_000)
            }
        }
        try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
        let counts = Dictionary(uniqueKeysWithValues: zip(folders.map(Int64.init), sizes))
        return library.folder(withShare: 1.0 / 26, of: counts).id
    }

    /// Adds photos as one batch of an index job does.
    func add(_ count: Int, to folderID: Int64, seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        try queue.write { db in
            var photos = LibraryPhotos(.ofThisRun, seed: seed)
            // The seeds are far enough apart for names that no other photo has.
            try Self.add(count, to: folderID, db, &random, &photos, firstNumber: Int(seed) * 1_000)
        }
    }

    /// Adds 10,000 keywords in four levels: 10 at the top, and up to 10 inside each other one.
    /// Every 7th photo and the one after it get 1 to 5 of them, so two of seven have any.
    func addKeywords() throws {
        try queue.write { db in
            try db.execute(sql: """
                WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 10000)
                INSERT INTO keywords (id, parent_id, name, canonical_name)
                SELECT n, CASE WHEN n > 10 THEN (n - 1) / 10 END, 'keyword ' || n, 'keyword ' || n FROM numbers;

                INSERT INTO media_item_keywords (item_id, keyword_id)
                SELECT items.id, 1 + (items.id * 31 + links.value * 3971) % 10000
                FROM media_items AS items CROSS JOIN json_each('[0, 1, 2, 3, 4]') AS links
                WHERE items.id % 7 < 2 AND links.value <= items.id % 5;
                """)
        }
        try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    }

    /// The size of the index for shuffles and of the whole catalog, in MB.
    func sizes() throws -> (index: Int, catalog: Int) {
        try queue.read { db in
            func size(_ condition: String) throws -> Int {
                try Int.fetchOne(db, sql: "SELECT SUM(pgsize) FROM dbstat \(condition)") ?? 0
            }
            return (try size("WHERE name = 'idx_media_items_shuffle'") / 1_048_576, try size("") / 1_048_576)
        }
    }

    private static func add(
        _ count: Int, to folderID: Int64, _ db: Database, _ random: inout SplitMix64,
        _ photos: inout LibraryPhotos, firstNumber: Int
    ) throws {
        let statement = try db.cachedStatement(sql: """
            INSERT INTO media_items (folder_id, kind, display_name, canonical_name,
                capture_date, width, height, file_size, modified_at, date_added, quick_hash,
                is_missing, color_label)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
        // The photos of a folder are from the same three weeks in twenty years.
        let start = 1_100_000_000_000 + Int64(random.next() % 630_000_000_000)
        for number in 0..<count {
            let dice = random.next()
            let kind: MediaKind = switch dice % 100 {
            case ..<92: .photo
            case ..<98: .video
            default: .unsupported
            }
            let hasDetails = kind != .unsupported
            let photo = photos.next(
                number: firstNumber + number, takenAt: start + Int64((dice >> 16) % 2_000_000_000))
            let label = (dice >> 32) % 20 == 0 ? Label.allCases[Int((dice >> 40) % 5)] : nil
            try statement.execute(arguments: [
                folderID, kind.rawValue, photo.name, photo.name, hasDetails ? photo.captureDate : nil,
                hasDetails ? 4_032 : nil, hasDetails ? 3_024 : nil, photo.fileSize,
                photo.modifiedAt, start, photo.contentHash, (dice >> 24) % 200 == 0,
                label?.rawValue,
            ])
        }
    }

    /// Few large folders and many small ones: 10,000 photos in the largest, and
    /// fewer by a power of the rank in the others, at least 1.
    private static func folderSizes(photoCount: Int) -> [Int] {
        func sizes(_ power: Double) -> [Int] {
            (1...folderCount).map { max(1, Int(10_000 * pow(Double($0), -power))) }
        }
        // Halve the range of powers until the sizes add up to almost the count.
        var low = 0.0
        var high = 5.0
        for _ in 0..<50 {
            let middle = (low + high) / 2
            if sizes(middle).reduce(0, +) > photoCount { low = middle } else { high = middle }
        }
        var result = sizes(high)
        let rest = photoCount - result.reduce(0, +)
        for index in 0..<max(0, rest) { result[index % folderCount] += 1 }
        return result
    }

    private static func shuffle(_ numbers: inout [Int], _ random: inout SplitMix64) {
        for place in stride(from: numbers.count - 1, to: 0, by: -1) {
            numbers.swapAt(place, Int(random.next() % UInt64(place + 1)))
        }
    }
}
