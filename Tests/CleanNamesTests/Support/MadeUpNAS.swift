import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB
import LightCraftTakeover
import Testing
@testable import CleanNames

/// Folders and files that are nowhere but in a list as `clean_names.py` writes it, and a made-up catalog that knows
/// them by the names that the share shows. So they can have names that this Mac's disk refuses.
final class MadeUpNAS {
    struct Thing {
        var path: RealName
        var kind: Listing.Kind
        var size: Int64 = 0
        /// Nanoseconds.
        var time: Int64 = 0
        var inode: UInt64
        var hash: String?
    }

    static let root = RealName("/nas/library")
    let base = FileManager.default.temporaryDirectory.appending(path: "chidori-names-\(UUID().uuidString)", directoryHint: .isDirectory)
    var catalog: URL { base.appending(path: "chidori/catalog.sqlite") }
    var runs: URL { base.appending(path: "runs", directoryHint: .isDirectory) }
    var listing: URL { base.appending(path: "listing.jsonl") }
    var things: [Thing] = []
    private var wanted: [Listing.Wanted] = []
    private var folderIDs: [RealName: Int64] = [:]

    init() throws {
        try FileManager.default.createDirectory(at: catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try change { try $0.execute(sql: "INSERT INTO volumes (identity_key, kind) VALUES ('server/share', 'network')") }
        folderIDs[RealName("")] = try addToCatalog("library", in: nil)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    // MARK: - What there is

    func change<Result>(_ body: (Database) throws -> Result) throws -> Result {
        if !FileManager.default.fileExists(atPath: catalog.path) { _ = try CatalogDatabase(path: catalog.path) }
        let queue = try DatabaseQueue(path: catalog.path)
        defer { try? queue.close() }
        return try queue.write(body)
    }

    private func addToCatalog(_ name: String, in parent: Int64?, isMissing: Bool = false) throws -> Int64 {
        try change { db in
            let above = try String.fetchOne(db, sql: "SELECT display_path FROM folders WHERE id = ?", arguments: [parent])
            let path = try RelativePath(above.map { $0 + "/" + name } ?? name)
            try db.execute(sql: """
                INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, index_state, last_checked_at,
                    is_missing, subfolders_known) VALUES (1, ?, ?, ?, ?, ?, 1, ?, 1)
                """, arguments: [parent, path.lastComponent, path.displayPath, path.canonicalKey, isMissing ? "stale" : "indexed", isMissing])
            return db.lastInsertedRowID
        }
    }

    private func add(_ path: RealName, _ kind: Listing.Kind, _ size: Int64 = 0, _ time: Int64 = 0, _ hash: String? = nil) {
        things.append(Thing(path: path, kind: kind, size: size, time: time, inode: UInt64(things.count + 100), hash: hash))
    }

    /// - Parameter shown: What chidori calls it. Nil if it doesn't know it.
    @discardableResult
    func folder(_ path: RealName, shown: String?) throws -> Int64? {
        add(path, .folder)
        guard let shown, let (parent, _) = path.parentAndName, let above = folderIDs[parent] else { return nil }
        let id = try addToCatalog(shown, in: above)
        folderIDs[path] = id
        return id
    }

    @discardableResult
    func folder(_ path: String) throws -> Int64? { try folder(RealName(path), shown: RealName(path).parentAndName?.name.text) }

    func missingFolder(_ name: String, in parent: String) throws { _ = try addToCatalog(name, in: folderIDs[RealName(parent)], isMissing: true) }

    /// - Parameters:
    ///   - milliseconds: Each file has its own time, unless a test gives it one.
    ///   - hash: What the NAS has read. chidori knows the same, unless a test gives it another one.
    @discardableResult
    func file(
        _ path: RealName, shown: String?, size: Int64 = 1_000, milliseconds: Int64? = nil, hash: String? = nil, known: String?? = nil,
        label: Label? = nil
    ) throws -> Int64? {
        let time = milliseconds ?? Int64(things.count + 1) * 1_000
        add(path, .file, size, time * 1_000_000 + 400, hash.map(Self.hash))
        guard let shown, let (parent, _) = path.parentAndName, let folder = folderIDs[parent] else { return nil }
        return try item(shown, in: folder, size: size, milliseconds: time, hash: known ?? hash, label: label)
    }

    @discardableResult
    func file(_ path: String) throws -> Int64? { try file(RealName(path), shown: RealName(path).parentAndName?.name.text) }

    static func hash(_ letter: String) -> String { String(repeating: letter, count: 64) }

    func item(
        _ name: String, in folder: Int64, size: Int64 = 1_000, milliseconds: Int64 = 1, hash: String? = nil, label: Label? = nil, isMissing: Bool = false
    ) throws -> Int64 {
        try change { db in
            try db.execute(sql: """
                INSERT INTO media_items (folder_id, kind, display_name, canonical_name, capture_date, width, height, file_size, modified_at,
                    date_added, quick_hash, color_label, rating, is_missing) VALUES (?, 'photo', ?, ?, 7, 40, 30, ?, ?, 5, unhex(?), ?, 3, ?)
                """, arguments: [folder, name, RelativePath(name).canonicalName, size, milliseconds, hash.map(Self.hash), label?.rawValue, isMissing])
            return db.lastInsertedRowID
        }
    }

    func folderID(_ path: String) throws -> Int64 { try #require(folderIDs[RealName(path)]) }

    func want(_ path: RealName, _ new: String, isFolder: Bool = false) throws {
        let (parent, old) = try #require(path.parentAndName)
        wanted.append(.init(folder: isFolder, in: parent, old: old, new: RealName(new)))
    }

    func want(_ path: String, _ new: String, isFolder: Bool = false) throws { try want(RealName(path), new, isFolder: isFolder) }

    func forgetWhatIsWanted() { wanted = [] }

    // MARK: - What `clean_names.py` writes

    private struct Header: Encodable {
        let format: String
        let root: RealName
    }

    private struct Line: Encodable {
        var `in`: RealName?
        var entries: [Listing.Entry]?
        var wanted: Listing.Wanted?
    }

    /// The folders of the list with their paths from before, which have what is there by now.
    private func write(_ things: [(before: Thing, now: RealName)], to file: URL) throws {
        let paths = [RealName("")] + things.filter { $0.before.kind == .folder }.map(\.before.path)
        let lines = paths.map { path in
            Line(in: path, entries: things.compactMap { thing, now in
                guard thing.path.parentAndName?.parent == path, let name = now.parentAndName?.name else { return nil }
                return .init(name: name, kind: thing.kind, size: thing.size, time: thing.time, inode: thing.inode, hash: thing.hash)
            })
        } + wanted.map { Line(wanted: $0) }
        try LineFile.write(Header(format: Listing.format, root: Self.root), lines, to: file)
    }

    /// - Parameter attempt: The folder for the runs, if it isn't `runs`.
    func prepare(openPrograms: [String] = [], attempt: URL? = nil) throws -> Run {
        try write(things.map { ($0, $0.path) }, to: listing)
        let prepared = try NamesRun.prepare(catalog: catalog, listing: listing, folder: attempt ?? runs, openPrograms: { openPrograms })
        return Run(prepared: prepared, nas: self)
    }

    final class Run {
        let prepared: NamesRun.Prepared
        private let nas: MadeUpNAS
        var folder: URL { prepared.folder }
        var log: URL { nas.base.appending(path: "names.log") }
        var listingAfter: URL { nas.base.appending(path: "after.jsonl") }

        init(prepared: NamesRun.Prepared, nas: MadeUpNAS) { (self.prepared, self.nas) = (prepared, nas) }

        func file(_ name: String) -> URL { folder.appending(path: name) }
        func text(_ name: String) throws -> String { try String(contentsOf: file(name), encoding: .utf8) }

        func renames() throws -> [Rename] {
            let (_, lines) = try LineFile.read(file("renames.jsonl"), format: Rename.format)
            return try lines.map { try LineFile.decode(Rename.self, $0, folder) }
        }

        /// The names that change, as "old → new".
        func names() throws -> Set<String> { try Set(renames().map { "\($0.in.appending($0.old).shown) → \($0.new.shown)" }) }

        /// The section of the report with this title, without the space before each line.
        func kept(_ reason: KeptName) throws -> [String] {
            let sections = try text("report.txt").components(separatedBy: "\n\n")
            guard let section = sections.first(where: { $0.contains("KEEP THEIR NAMES. " + reason.text) }) else { return [] }
            return section.split(separator: "\n").dropFirst().map { $0.trimmingPrefix("    ").description }
        }

        /// Does on the NAS what the list says, but for those that are refused there.
        func renameOnTheNAS(refusing refused: Set<String> = [], last: String = "all renamed") throws {
            let renames = try renames()
            let (header, _) = try LineFile.read(file("renames.jsonl"), format: Rename.format)
            var first = try #require(try JSONSerialization.jsonObject(with: header) as? [String: Any])
            first["format"] = RenameLog.format
            first["renames"] = try LineFile.checksum(file("renames.jsonl"))
            var lines = [first]
            var done: [RealName: Rename] = [:]
            for rename in renames {
                var line = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(rename)) as? [String: Any])
                if refused.contains(rename.old.shown) {
                    line["state"] = "refused"
                    line["why"] = "it was changed since it was listed"
                    lines.append(line)
                } else {
                    line["state"] = "renaming"
                    lines += [line, ["n": rename.n, "state": "renamed", "how": "in one step"]]
                    done[rename.in.appending(rename.old)] = rename
                }
            }
            lines.append(["state": last])
            var data = Data()
            for line in lines { data += try JSONSerialization.data(withJSONObject: line, options: .withoutEscapingSlashes) + Data("\n".utf8) }
            try data.write(to: log)
            try nas.write(nas.things.map { thing in
                (thing, done[thing.path].map { $0.in.appending($0.new) } ?? thing.path)
            }, to: listingAfter)
        }

        @discardableResult
        func apply() throws -> (items: Int, folders: Int, keptOnTheNAS: Int) {
            try NamesRun.apply(run: folder, log: log, listingAfter: listingAfter)
        }

        func check() throws -> CheckAnswer { try CheckAnswer(checking: folder) }

        func swap() -> CatalogSwap {
            NamesRun.swap(catalog: nas.catalog, run: folder, backups: nil, say: { _ in }, openPrograms: { [] })
        }
    }

    // MARK: - What a catalog has

    /// The paths of all photos by their number, read by chidori's own code.
    static func paths(_ catalog: URL) throws -> [Int64: String] {
        let ids = try rows(catalog, "SELECT id FROM media_items").compactMap { Int64($0) }
        return Dictionary(uniqueKeysWithValues: try CatalogDatabase(path: catalog.path).mediaItems(ids: ids).map { ($0.id, $0.path.displayPath) })
    }

    static func rows(_ catalog: URL, _ sql: String) throws -> [String] {
        let queue = try DatabaseQueue(path: catalog.path)
        defer { try? queue.close() }
        return try queue.read { try Row.fetchAll($0, sql: sql).map { $0.databaseValues.map { "\($0.storage.value ?? "–")" }.joined(separator: "|") } }
    }
}

/// What `check.py` says about a run.
struct CheckAnswer: Decodable {
    struct Check: Decodable {
        let title: String
        let problems: [String]
        let notes: [String]
    }

    let passed: Bool
    let checks: [Check]
    var text = ""
    private enum CodingKeys: CodingKey { case passed, checks }

    init(checking run: URL) throws {
        let (status, text) = try runPython("check.py", run.path)
        let data = try #require(FileManager.default.contents(atPath: run.appending(path: "check.json").path), "\(text)")
        self = try JSONDecoder().decode(Self.self, from: data)
        #expect(status == (passed ? 0 : 1), "\(text)")
        self.text = text
    }

    var failed: [String] { checks.filter { !$0.problems.isEmpty }.map(\.title) }
}

/// Runs one of the programs beside the README, as the maintainer does.
func runPython(_ program: String, _ arguments: String...) throws -> (status: Int32, text: String) {
    let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Tools/CleanNames").standardizedFileURL
    let process = Process(), output = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/python3")
    // Without files beside the program.
    process.arguments = ["-B", folder.appending(path: program).path] + arguments
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let text = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, text)
}
