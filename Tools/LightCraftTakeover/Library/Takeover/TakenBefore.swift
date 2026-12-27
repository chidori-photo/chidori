import ChidoriDomain
import Foundation
import GRDB

/// What a photo can bring along.
struct Aspects: OptionSet {
    let rawValue: UInt8
    static let keywords = Aspects(rawValue: 1)
    static let label = Aspects(rawValue: 2)
    static let rejection = Aspects(rawValue: 4)
}

/// What runs before this one have decided about, so that no later one brings back what the
/// maintainer has removed or renamed in chidori since.
///
/// "Decided" also means that chidori had another label, or that he left a keyword out. Keywords and
/// a rejection for a file that chidori can't show aren't decided: they wait until it can.
final class TakenBefore {
    /// A photo of LightCraft that was matched before.
    struct Photo {
        let fileSize: Int64
        let pathCheck: UInt32
        let aspects: Aspects
    }

    struct Taken {
        let photoID: UInt64
        let itemID: Int64
        let fileSize: Int64
        let pathCheck: UInt32
        let aspects: Aspects
    }

    /// By the IDs of the albums in LightCraft, also collections and folders that chidori doesn't have
    /// anymore.
    struct Collections {
        struct Collection {
            /// In chidori.
            let id: Int64
            /// In LightCraft, as they were then, to tell what has changed there since.
            let path: [String]
            let rules: Data
        }

        var collections: [UInt64: Collection] = [:]
        var folders: [UInt64: Int64] = [:]
    }

    private let queue: DatabaseQueue
    /// Nothing was taken yet, so nobody has to be asked about each photo.
    let isEmpty: Bool

    /// Starts with a copy of what the last run has left, if there was one.
    ///
    /// - Parameter startsClean: Nothing of the last run counts, because nothing that it gave is there anymore.
    init(_ folder: RunFolder, startsClean: Bool) throws {
        let before = folder.base.appending(path: RunFolder.taken), file = folder.work.appending(path: RunFolder.taken)
        if !startsClean, FileManager.default.fileExists(atPath: before.path) {
            for copy in [file, folder.work.appending(path: RunFolder.takenBefore)] { try FileManager.default.copyItem(at: before, to: copy) }
        }
        queue = try DatabaseQueue(path: file.path)
        isEmpty = try queue.write { db in
            // IDs of LightCraft can be larger than SQLite's numbers. They are stored with the same bits.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS photos (
                    photo_id INTEGER PRIMARY KEY, item_id INTEGER NOT NULL, file_size INTEGER NOT NULL,
                    path_check INTEGER NOT NULL, aspects INTEGER NOT NULL
                ) STRICT;
                CREATE INDEX IF NOT EXISTS photos_item ON photos (item_id, aspects);
                CREATE TABLE IF NOT EXISTS keywords (path BLOB PRIMARY KEY, keyword_id INTEGER NOT NULL) STRICT, WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS label_names (label TEXT PRIMARY KEY) STRICT, WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS collections (
                    album_id INTEGER PRIMARY KEY, collection_id INTEGER NOT NULL, path BLOB NOT NULL, rules BLOB NOT NULL
                ) STRICT;
                CREATE TABLE IF NOT EXISTS collection_folders (album_id INTEGER PRIMARY KEY, folder_id INTEGER NOT NULL) STRICT;
                CREATE TABLE IF NOT EXISTS labeled_folders (folder_id INTEGER PRIMARY KEY) STRICT;
                """)
            return try Bool.fetchOne(db, sql: "SELECT NOT EXISTS (SELECT 1 FROM photos)") ?? true
        }
    }

    /// A catalog belongs to the `taken.sqlite` of the last run that was put in place in it. Both have
    /// that run's number in `user_version`, which SQLite stores for the program, and chidori doesn't use
    /// for its catalog. It stays when chidori writes to the catalog or backs it up.
    ///
    /// So the catalog from before a run is refused, whatever chidori has done with it since: what the
    /// run has given isn't there, but would count as taken. Nothing else in a catalog says that for
    /// sure, because the maintainer may have removed any of it. A catalog without its `taken.sqlite`
    /// is refused too, or everything that he has removed would come back.
    func requireSameCatalog(_ catalog: Database) throws {
        let (own, catalogs) = (try queue.read(Self.mark(of:)), try Self.mark(of: catalog))
        guard own == catalogs else {
            throw own == 0 ? TakeoverRefusal.takenIsMissing : .notTheCatalogOfTheLastRun
        }
    }

    /// Makes the run's catalog and this belong together.
    func mark(_ catalog: URL, _ mark: Int32) throws {
        for file in [try DatabaseQueue(path: catalog.path), queue] {
            // A `PRAGMA` takes no arguments.
            try file.write { try $0.execute(sql: "PRAGMA user_version = \(mark)") }
        }
    }

    /// 0 if no run was put in place yet.
    static func mark(of db: Database) throws -> Int32? { try Int32.fetchOne(db, sql: "PRAGMA user_version") }

    func photo(_ id: UInt64) throws -> Photo? {
        guard !isEmpty else { return nil }
        return try queue.read { db in
            let statement = try db.cachedStatement(sql: "SELECT file_size, path_check, aspects FROM photos WHERE photo_id = ?")
            return try Row.fetchOne(statement, arguments: [Int64(bitPattern: id)]).map {
                Photo(fileSize: $0[0], pathCheck: $0[1], aspects: Aspects(rawValue: $0[2]))
            }
        }
    }

    /// The same file can get another record, such as after LightCraft imported it again.
    func aspects(ofItem id: Int64) throws -> Aspects {
        guard !isEmpty else { return [] }
        return try queue.read { db in
            let statement = try db.cachedStatement(sql: "SELECT DISTINCT aspects FROM photos WHERE item_id = ?")
            return try UInt8.fetchAll(statement, arguments: [id]).reduce([]) { $0.union(Aspects(rawValue: $1)) }
        }
    }

    /// The IDs in chidori by the path in LightCraft, also of keywords that chidori doesn't have anymore.
    func keywordIDs() throws -> [ExactText: Int64] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT path, keyword_id FROM keywords").reduce(into: [:]) { ids, row in
                ids[ExactText(text: String(decoding: row[0] as Data, as: UTF8.self))] = row[1]
            }
        }
    }

    func labelNames() throws -> Set<Label> {
        try queue.read { try Set(String.fetchAll($0, sql: "SELECT label FROM label_names").compactMap(Label.init)) }
    }

    /// The folders in chidori whose label was decided.
    func labeledFolderIDs() throws -> Set<Int64> {
        try queue.read { try Set(Int64.fetchAll($0, sql: "SELECT folder_id FROM labeled_folders")) }
    }

    func collections() throws -> Collections {
        try queue.read { db in
            var before = Collections()
            for row in try Row.fetchAll(db, sql: "SELECT album_id, collection_id, path, rules FROM collections") {
                before.collections[UInt64(bitPattern: row[0])] = .init(
                    id: row[1], path: try JSONDecoder().decode([String].self, from: row[2]), rules: row[3])
            }
            for row in try Row.fetchAll(db, sql: "SELECT album_id, folder_id FROM collection_folders") {
                before.folders[UInt64(bitPattern: row[0])] = row[1]
            }
            return before
        }
    }

    func add(
        _ photos: some Sequence<Taken>, keywords: [ExactText: Int64], labelNames: [Label], folderIDs: [Int64],
        collections: Collections
    ) throws {
        try queue.write { db in
            let photo = try db.makeStatement(sql: """
                INSERT INTO photos (photo_id, item_id, file_size, path_check, aspects) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT DO UPDATE SET item_id = excluded.item_id, aspects = aspects | excluded.aspects
                """)
            for taken in photos {
                try photo.execute(arguments: [
                    Int64(bitPattern: taken.photoID), taken.itemID, taken.fileSize, taken.pathCheck, taken.aspects.rawValue,
                ])
            }
            for (path, id) in keywords {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO keywords (path, keyword_id) VALUES (?, ?)", arguments: [Data(path.text.utf8), id])
            }
            for label in labelNames {
                try db.execute(sql: "INSERT OR IGNORE INTO label_names (label) VALUES (?)", arguments: [label.rawValue])
            }
            for id in folderIDs {
                try db.execute(sql: "INSERT OR IGNORE INTO labeled_folders (folder_id) VALUES (?)", arguments: [id])
            }
            for (album, collection) in collections.collections {
                try db.execute(
                    sql: "INSERT INTO collections (album_id, collection_id, path, rules) VALUES (?, ?, ?, ?)",
                    arguments: [Int64(bitPattern: album), collection.id, JSONEncoder().encode(collection.path), collection.rules])
            }
            for (album, id) in collections.folders {
                try db.execute(
                    sql: "INSERT INTO collection_folders (album_id, folder_id) VALUES (?, ?)", arguments: [Int64(bitPattern: album), id])
            }
        }
    }

    func close() throws { try queue.close() }
}
