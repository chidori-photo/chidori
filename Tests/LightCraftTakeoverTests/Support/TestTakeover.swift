import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB
import Testing
@testable import LightCraftTakeover

/// A record of LightCraft, as a test writes it.
struct MadeUpPhoto {
    var id: UInt64 = 0
    var path: String
    var size: UInt64 = 1_000
    var width: UInt32 = 40
    var height: UInt32 = 30
    var captured: String?
    var keywords: [String] = []
    var label: Label?
    var flag = LightCraftPhoto.Flag.none
    var rating = 0
    var isDeleted = false
    var isBrowsed = false
    var copyOf: UInt64?

    /// As LightCraft writes it: what the photo doesn't have is left out.
    var json: String {
        get throws {
            var photo: [String: Any] = [
                "id": id, "source": ["type": "file", "path": path], "file_name": "", "format": "JPEG", "width": width,
                "height": height, "imported": "2026-12-27T02:28:36", "develop": [:] as [String: Any],
            ]
            if size > 0 { photo["file_size"] = size }
            if let captured { photo["captured"] = captured }
            if !keywords.isEmpty { photo["meta"] = ["keywords": keywords] }
            if rating > 0 { photo["rating"] = rating }
            if flag != .none { photo["flag"] = flag.rawValue }
            if let label { photo["label"] = label.rawValue }
            if isDeleted { photo["deleted"] = true }
            if isBrowsed { photo["local"] = true }
            if let copyOf { photo["copy_of"] = copyOf }
            return String(decoding: try JSONSerialization.data(withJSONObject: photo, options: .withoutEscapingSlashes), as: UTF8.self)
        }
    }
}

/// What the maintainer has given an item in chidori.
struct Annotations: Equatable {
    var label: Label?
    /// As in the catalog: -1 is rejected.
    var rating = 0
    /// With those that each is in, as chidori spells them.
    var keywords: Set<String> = []
}

/// A made-up LightCraft library and a made-up catalog in a temporary folder. The photos themselves
/// are nowhere, because the takeover never reads one.
final class TestTakeover {
    static let volume = "/Volumes/photos/"

    let base = FileManager.default.temporaryDirectory
        .appending(path: "chidori-takeover-\(UUID().uuidString)", directoryHint: .isDirectory)
    var library: URL { base.appending(path: "library", directoryHint: .isDirectory) }
    var catalog: URL { base.appending(path: "chidori/catalog.sqlite") }
    var folder: URL { base.appending(path: "takeover", directoryHint: .isDirectory) }

    var photos: [MadeUpPhoto] = []
    /// Keywords without photos.
    var listed: [String] = []
    /// Those of them that are marked as persons.
    var persons: Set<String> = []
    var labelNames: [Label: String] = [:]
    var mountPoints = ["/Volumes/photos"]
    var includesMoved = false

    /// With the root folder `library`, completely indexed.
    init() throws {
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try change { db in
            try db.execute(sql: "INSERT INTO volumes (identity_key, kind) VALUES ('server/share', 'network')")
        }
        try addFolder("library")
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    // MARK: - LightCraft

    /// Adds a photo below the volume. The first one gets the ID 1.
    @discardableResult
    func add(
        _ path: String, size: UInt64 = 1_000, _ width: UInt32 = 40, _ height: UInt32 = 30, captured: String? = nil,
        keywords: [String] = [], label: Label? = nil, flag: LightCraftPhoto.Flag = .none, rating: Int = 0,
        isDeleted: Bool = false, isBrowsed: Bool = false, copyOf: UInt64? = nil
    ) -> UInt64 {
        let id = (photos.map(\.id).max() ?? 0) + 1
        photos.append(MadeUpPhoto(
            id: id, path: path.hasPrefix("/") ? path : Self.volume + path, size: size, width: width, height: height,
            captured: captured, keywords: keywords, label: label, flag: flag, rating: rating, isDeleted: isDeleted,
            isBrowsed: isBrowsed, copyOf: copyOf))
        return id
    }

    /// Every third photo is only in the log.
    func writeLibrary() throws {
        let list = Dictionary(uniqueKeysWithValues: listed.map { path in
            let info = ["includeOnExport": true, "exportContaining": true, "exportSynonyms": true, "person": persons.contains(path)]
            return (comparedPath(keywordLevels(path)).text, ["path": path, "info": info] as [String: Any])
        })
        try? FileManager.default.removeItem(at: library.appending(path: "segments"))
        try FileManager.default.createDirectory(at: library.appending(path: "segments"), withIntermediateDirectories: true)
        let all = photos.sorted { $0.id < $1.id }
        let stored = all.filter { $0.id % 3 != 0 }, logged = all.filter { $0.id % 3 == 0 }
        var segments: [[String: Any]] = []
        for start in stride(from: 0, to: stored.count, by: 1_000) {
            let part = stored[start..<min(start + 1_000, stored.count)]
            let photos = try part.map { "\"\($0.id)\":\(try $0.json)" }.joined(separator: ",")
            let data = Data((#"{"format":"lightcraft-catalog-segment","version":15,"photos":{"# + photos + "}}\n").utf8)
            let name = "segments/\(part.first?.id ?? 0)-1.json"
            try data.write(to: library.appending(path: name))
            segments.append([
                "name": name, "first": part.first?.id ?? 0, "photos": part.count, "bytes": data.count,
                "crc": data.withUnsafeBytes(crc32),
            ])
        }
        let snapshot: [String: Any] = [
            "format": "lightcraft-catalog", "version": 15, "seq": 1, "defaults": [:] as [String: Any],
            "catalog": [
                "photos": [:] as [String: Any], "albums": [:] as [String: Any], "next_photo": (stored.last?.id ?? 0) + 1,
                "next_album": 1, "next_stack": 1, "keyword_list": list,
                "label_names": Dictionary(uniqueKeysWithValues: labelNames.map { ($0.rawValue, $1) }),
            ] as [String: Any],
            "segments": segments, "photos": stored.count,
        ]
        try JSONSerialization.data(withJSONObject: snapshot, options: .sortedKeys).write(to: library.appending(path: "catalog.snap"))
        let lines = try zip(2..., logged).map { logLine($0, #"{"op":"addPhoto","photo":\#(try $1.json)}"#) + "\n" }
        try Data(lines.joined().utf8).write(to: library.appending(path: "catalog.log"))
        try Data().write(to: library.appending(path: "catalog.lock"))
    }

    // MARK: - chidori

    /// Changes the catalog with SQL, as indexing would.
    func change<Result>(_ body: (Database) throws -> Result) throws -> Result {
        // The production code makes the schema.
        if !FileManager.default.fileExists(atPath: catalog.path) { _ = try CatalogDatabase(path: catalog.path) }
        let queue = try DatabaseQueue(path: catalog.path)
        defer { try? queue.close() }
        return try queue.write(body)
    }

    @discardableResult
    func addFolder(
        _ path: String, _ state: IndexState = .indexed, isMissing: Bool = false, knowsSubfolders: Bool = true
    ) throws -> Int64 {
        let path = try RelativePath(path)
        return try change { db in
            try db.execute(sql: """
                INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, index_state,
                    last_checked_at, is_missing, subfolders_known)
                VALUES (1, (SELECT id FROM folders WHERE canonical_key = ?), ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    path.canonicalKey.split(separator: "/").dropLast().joined(separator: "/"), path.lastComponent,
                    path.displayPath, path.canonicalKey, state.rawValue, state == .notIndexed ? nil : 1, isMissing, knowsSubfolders,
                ])
            return db.lastInsertedRowID
        }
    }

    /// Adds an item to a folder that is there.
    @discardableResult
    func addItem(
        _ path: String, size: Int64 = 1_000, _ width: Int? = 40, _ height: Int? = 30, captured: String? = nil,
        kind: MediaKind = .photo, isMissing: Bool = false, otherName: String? = nil, label: Label? = nil, rating: Int = 0,
        keywords: [[String]] = []
    ) throws -> Int64 {
        let path = try RelativePath(path)
        let folder = path.canonicalKey.split(separator: "/").dropLast().joined(separator: "/")
        let isSupported = kind != .unsupported
        let id = try change { db in
            let folderID = try #require(try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE canonical_key = ?", arguments: [folder]))
            // Each has a time of its own, so that only those that a test wants are twins.
            let next = try Int64.fetchOne(db, sql: "SELECT ifnull(max(id), 0) + 1 FROM media_items") ?? 1
            try db.execute(sql: """
                INSERT INTO media_items (folder_id, kind, display_name, canonical_name, other_name, capture_date, width, height,
                    file_size, modified_at, date_added, is_missing, color_label, rating)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?)
                """, arguments: [
                    folderID, kind.rawValue, path.lastComponent, path.canonicalName, otherName,
                    isSupported ? try captured.map(milliseconds) : nil, isSupported ? width : nil, isSupported ? height : nil,
                    size, next * 1_000, isMissing, label?.rawValue, rating,
                ])
            return db.lastInsertedRowID
        }
        if !keywords.isEmpty { try give(id, keywords) }
        return id
    }

    func open() throws -> CatalogDatabase { try CatalogDatabase(path: catalog.path) }

    func give(_ itemID: Int64, _ keywords: [[String]]) throws {
        let catalog = try open()
        let ids = try catalog.createKeywords(keywords).keywordIDs
        _ = try catalog.addKeywords(ids.map(KeywordChoice.existing), moving: [], to: catalog.mediaItems(ids: [itemID]))
    }

    /// What the items in a catalog have, by their paths. Missing ones have their ID before it.
    static func annotations(_ catalog: URL) throws -> [Int64: Annotations] {
        let queue = try DatabaseQueue(path: catalog.path)
        defer { try? queue.close() }
        return try queue.read { db in
            let paths = try keywordPaths(db)
            var all: [Int64: Annotations] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, color_label, rating FROM media_items") {
                all[row[0]] = Annotations(label: (row[1] as String?).flatMap(Label.init), rating: row[2])
            }
            for row in try Row.fetchAll(db, sql: "SELECT item_id, keyword_id FROM media_item_keywords") {
                all[row[0], default: .init()].keywords.insert(paths[row[1]] ?? "?")
            }
            return all
        }
    }

    static func keywordPaths(_ db: Database) throws -> [Int64: String] {
        let rows = try Row.fetchAll(db, sql: """
            WITH RECURSIVE tree(id, path) AS (
                SELECT id, name FROM keywords WHERE parent_id IS NULL
                UNION ALL SELECT keywords.id, path || '|' || name FROM tree JOIN keywords ON parent_id = tree.id
            ) SELECT id, path FROM tree
            """)
        return Dictionary(uniqueKeysWithValues: rows.map { ($0[0], $0[1]) })
    }

    static func keywordPaths(_ catalog: URL) throws -> Set<String> {
        let queue = try DatabaseQueue(path: catalog.path)
        defer { try? queue.close() }
        return try Set(queue.read(keywordPaths).values)
    }

    // MARK: - Runs

    struct Run {
        let folder: URL
        let report: TakeoverReport
        var after: URL { folder.appending(path: Takeover.File.after) }

        func annotations() throws -> [Int64: Annotations] { try TestTakeover.annotations(after) }
        func keywords() throws -> Set<String> { try TestTakeover.keywordPaths(after) }
    }

    func run(
        openPrograms: [String] = [], progress: (Takeover.Step) throws -> Void = { _ in }
    ) throws -> Run {
        try writeLibrary()
        let takeover = Takeover(
            library: library, catalog: catalog, folder: folder, mountPoints: mountPoints, includesMoved: includesMoved)
        let (folder, report) = try takeover.run(openPrograms: { openPrograms }, progress: progress)
        return Run(folder: folder, report: report)
    }

    /// As pull request 5 of #470 will do it: the copy becomes the catalog, and what the run has decided counts
    /// for the next ones.
    func putInPlace(_ run: Run) throws {
        let files = FileManager.default
        try files.removeItem(at: catalog.deletingLastPathComponent())
        try files.createDirectory(at: catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: run.after, to: catalog)
        let taken = folder.appending(path: Takeover.File.taken)
        try? files.removeItem(at: taken)
        try files.copyItem(at: run.folder.appending(path: Takeover.File.taken), to: taken)
    }

    func leaveOut(_ text: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appending(path: "leave-out.txt"))
    }

    var runFolders: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("run-") }.sorted()
    }
}

/// A capture time as chidori stores it.
func milliseconds(_ text: String) throws -> Int64 {
    let style = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().time(includingFractionalSeconds: false).timeSeparator(.colon)
    return Int64(try style.parse(text).timeIntervalSince1970 * 1_000)
}

/// The refusal that stopped a run.
func refusal(_ body: () throws -> Any) -> TakeoverRefusal? {
    do {
        _ = try body()
        return nil
    } catch {
        return error as? TakeoverRefusal
    }
}
