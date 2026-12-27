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
    var imported = "2026-12-27T02:28:36"
    var keywords: [String] = []
    var label: Label?
    var flag = LightCraftPhoto.Flag.none
    var rating = 0
    var isDeleted = false
    var isBrowsed = false
    var copyOf: UInt64?
    /// One of the pictures that LightCraft draws itself, which have no path.
    var isDrawn = false

    /// As LightCraft writes it: what the photo doesn't have is left out.
    var json: String {
        get throws {
            var photo: [String: Any] = [
                "id": id, "source": isDrawn ? ["type": "demo", "scene": 1] : ["type": "file", "path": path] as [String: Any], "file_name": "", "format": "JPEG", "width": width,
                "height": height, "imported": imported, "develop": [:] as [String: Any],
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

/// A collection, a smart one, or a folder of LightCraft.
struct MadeUpAlbum {
    let id: UInt64
    var name: String
    var parent: UInt64?
    var isFolder = false
    var photos: [UInt64] = []
    /// The filter of a smart one, with every field that LightCraft always writes.
    var filter: [String: Any]?
    var cover: UInt64?
    var order: Int?

    var json: [String: Any] {
        var json: [String: Any] = [
            "id": id, "name": name, "parent": parent as Any? ?? NSNull(), "folder": isFolder, "photos": photos,
            "cover": cover as Any? ?? NSNull(),
        ]
        json["smart"] = filter
        json["order"] = order
        return json
    }

    static func filter(_ members: [String: Any]) -> [String: Any] {
        let empty: [String: Any] = Dictionary(uniqueKeysWithValues: [
            "flag", "label", "kind", "edited", "album", "date", "libraryFolder", "keyword", "person", "camera", "lens",
            "dateFrom", "dateTo", "imported", "importedFrom", "merged", "folder",
        ].map { ($0, NSNull()) })
        return empty.merging(["text": "", "rating": 0, "ratingOp": "atLeast", "deleted": false, "subfolders": false]) { $1 }
            .merging(members) { $1 }
    }
}

/// A rule of a smart collection as LightCraft stores it.
func rule(_ field: String, _ op: String, _ value: Any = NSNull()) -> [String: Any] {
    ["field": field, "op": op, "value": value]
}

func group(_ match: String, _ rules: [[String: Any]]) -> [String: Any] { ["group": ["match": match, "rules": rules]] }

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
    var albums: [MadeUpAlbum] = []
    /// Keywords without photos.
    var listed: [String] = []
    /// Those of them that are marked as persons.
    var persons: Set<String> = []
    var labelNames: [Label: String] = [:]
    /// Of folders, by their full path. Every second one is only in the log.
    var folderLabels: KeyValuePairs<String, Label> = [:]
    var mountPoints = ["/Volumes/photos"]
    var includesMoved = false
    var startsClean = false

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

    private func add(_ album: (_ id: UInt64) -> MadeUpAlbum) -> UInt64 {
        albums.append(album((albums.map(\.id).max() ?? 0) + 1))
        return albums[albums.count - 1].id
    }

    @discardableResult
    func addAlbumFolder(_ name: String, in parent: UInt64? = nil) -> UInt64 {
        add { MadeUpAlbum(id: $0, name: name, parent: parent, isFolder: true) }
    }

    @discardableResult
    func addAlbum(_ name: String, in parent: UInt64? = nil, photos: [UInt64]) -> UInt64 {
        add { MadeUpAlbum(id: $0, name: name, parent: parent, photos: photos) }
    }

    /// - Parameter filter: What the filter has besides the rules.
    @discardableResult
    func addSmartAlbum(
        _ name: String = "Smart", in parent: UInt64? = nil, match: String = "all", _ rules: [[String: Any]]?, filter: [String: Any] = [:]
    ) -> UInt64 {
        var filter = filter
        if let rules { filter["ruleSet"] = ["match": match, "rules": rules] }
        return add { MadeUpAlbum(id: $0, name: name, parent: parent, filter: MadeUpAlbum.filter(filter)) }
    }

    /// One at the top level whose name doesn't matter.
    @discardableResult
    func addSmartAlbum(_ rules: [[String: Any]]) -> UInt64 { addSmartAlbum("Smart", rules) }

    /// Every third photo and every third album that is no folder are only in the log.
    func writeLibrary() throws {
        let list = Dictionary(uniqueKeysWithValues: listed.map { path in
            let info = ["includeOnExport": true, "exportContaining": true, "exportSynonyms": true, "person": persons.contains(path)]
            return (comparedPath(keywordLevels(path)).text, ["path": path, "info": info] as [String: Any])
        })
        func text(_ json: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: json, options: .sortedKeys), as: UTF8.self)
        }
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
        // Folders are needed by the albums in them.
        let inLog = { (album: MadeUpAlbum) in album.id % 3 == 0 && !album.isFolder }
        let storedAlbums = albums.filter { !inLog($0) }.sorted { $0.id < $1.id }
        // By ID, as LightCraft writes them. `sortedKeys` would put 10 before 9.
        let albumText = try storedAlbums.map { try "\"\($0.id)\":" + text($0.json) }.joined(separator: ",")
        let labeled = folderLabels.enumerated()
        let records = labeled.filter { $0.offset % 2 == 0 }.map { ($0.element.key, ["label": $0.element.value.rawValue]) }
        let catalog = try text([
            "folder_records": Dictionary(uniqueKeysWithValues: records),
            "photos": [:] as [String: Any], "next_photo": (stored.last?.id ?? 0) + 1, "next_album": (storedAlbums.last?.id ?? 0) + 1,
            "next_stack": 1, "keyword_list": list, "label_names": Dictionary(uniqueKeysWithValues: labelNames.map { ($0.rawValue, $1) }),
        ])
        let snapshot = try text([
            "format": "lightcraft-catalog", "version": 15, "seq": 1, "defaults": [:] as [String: Any], "segments": segments,
            "photos": stored.count,
        ])
        try Data("{\"catalog\":{\"albums\":{\(albumText)},\(catalog.dropFirst()),\(snapshot.dropFirst())\n".utf8)
            .write(to: library.appending(path: "catalog.snap"))
        let changes = try logged.map { #"{"op":"addPhoto","photo":\#(try $0.json)}"# }
            + albums.filter(inLog).map { #"{"op":"addAlbum","album":\#(try text($0.json))}"# }
            + labeled.filter { $0.offset % 2 != 0 }.map {
                try text(["op": "setFolderRecord", "folder": $0.element.key, "record": ["label": $0.element.value.rawValue]])
            }
        let lines = zip(2..., changes).map { logLine($0, $1) + "\n" }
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
                    folderKey(of: path), path.lastComponent,
                    path.displayPath, path.canonicalKey, state.rawValue, state == .notIndexed ? nil : 1, isMissing, knowsSubfolders,
                ])
            return db.lastInsertedRowID
        }
    }

    /// Not with `split`, to which a slash with an accent after it is another character.
    private func folderKey(of path: RelativePath) -> String {
        RelativePath.components(of: path.canonicalKey).dropLast().joined(separator: "/")
    }

    /// Adds an item to a folder that is there.
    @discardableResult
    func addItem(
        _ path: String, size: Int64 = 1_000, _ width: Int? = 40, _ height: Int? = 30, captured: String? = nil,
        kind: MediaKind = .photo, isMissing: Bool = false, otherName: String? = nil, label: Label? = nil, rating: Int = 0,
        keywords: [[String]] = []
    ) throws -> Int64 {
        let path = try RelativePath(path)
        let folder = folderKey(of: path)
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

    /// Date Added of each item.
    static func datesAdded(_ catalog: URL) throws -> [Int64: Int64] {
        let queue = try DatabaseQueue(path: catalog.path)
        defer { try? queue.close() }
        return try queue.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, date_added FROM media_items").map { ($0[0], $0[1]) })
        }
    }

    /// The folders that have a label, by their paths.
    static func folderLabels(_ catalog: URL) throws -> [String: Label] {
        let folders = try CatalogDatabase(path: catalog.path).folders()
        return Dictionary(uniqueKeysWithValues: folders.compactMap { folder in folder.colorLabel.map { (folder.path.displayPath, $0) } })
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
        func datesAdded() throws -> [Int64: Int64] { try TestTakeover.datesAdded(after) }
        func folderLabels() throws -> [String: Label] { try TestTakeover.folderLabels(after) }

        /// The paths of the smart collections in the copy, and those of the folders for them.
        func collections() throws -> [String: Int64] {
            let tree = try CatalogDatabase(path: after.path).collectionTree()
            return Dictionary(uniqueKeysWithValues: tree.collections.map { ((path(of: $0.folderID, in: tree) + [$0.name?.text ?? "?"]).joined(separator: "/"), $0.id) })
        }

        func collectionFolders() throws -> Set<String> {
            let tree = try CatalogDatabase(path: after.path).collectionTree()
            return Set(tree.folders.map { path(of: $0.id, in: tree).joined(separator: "/") })
        }

        private func path(of folderID: Int64?, in tree: CollectionTree) -> [String] {
            guard let folder = tree.folders.first(where: { $0.id == folderID }) else { return [] }
            return path(of: folder.parentID, in: tree) + [folder.name?.text ?? "?"]
        }

        func items(in collectionID: Int64) async throws -> Set<Int64> {
            try await Set(CatalogDatabase(path: after.path).itemIDs(inSmartCollection: collectionID))
        }

        func collection(_ albumID: UInt64) throws -> TakeoverReport.Collection {
            try #require(report.collections.first { $0.albumID == albumID })
        }
    }

    func run(
        openPrograms: [String] = [], progress: (Takeover.Step) throws -> Void = { _ in }
    ) throws -> Run {
        try writeLibrary()
        let takeover = Takeover(
            library: library, catalog: catalog, folder: folder, mountPoints: mountPoints, includesMoved: includesMoved,
            startsClean: startsClean)
        let (folder, report) = try takeover.run(openPrograms: { openPrograms }, progress: progress)
        return Run(folder: folder, report: report)
    }

    /// What `check.py` says about a run. The program shares no code with this one, and changes nothing.
    struct CheckAnswer: Decodable {
        struct Check: Decodable {
            let title: String
            let problems: [String]
            let notChecked: [String]
        }

        let passed: Bool
        let checks: [Check]
        /// What the maintainer sees.
        var text = ""

        private enum CodingKeys: CodingKey { case passed, checks }
    }

    func check(_ run: Run) throws -> CheckAnswer {
        let program = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Tools/LightCraftTakeover/check.py")
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = [program.standardizedFileURL.path, run.folder.path]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let text = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        process.waitUntilExit()
        let data = try #require(FileManager.default.contents(atPath: run.folder.appending(path: "check.json").path), "\(text)")
        var answer = try JSONDecoder().decode(CheckAnswer.self, from: data)
        #expect(process.terminationStatus == (answer.passed ? 0 : 1), "\(text)")
        #expect(try String(contentsOf: run.folder.appending(path: "check.txt"), encoding: .utf8) == text)
        answer.text = text
        return answer
    }

    /// What `CatalogSwap` does, but without the check before and without keeping anything.
    func putInPlace(_ run: Run) throws {
        let files = FileManager.default
        try files.removeItem(at: catalog.deletingLastPathComponent())
        try files.createDirectory(at: catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: run.after, to: catalog)
        let taken = folder.appending(path: Takeover.File.taken)
        try? files.removeItem(at: taken)
        try files.copyItem(at: run.folder.appending(path: Takeover.File.taken), to: taken)
        // He starts chidori, which makes the two files beside the catalog. A test may have opened the copy, and
        // it can't be read without them then.
        _ = try open()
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
