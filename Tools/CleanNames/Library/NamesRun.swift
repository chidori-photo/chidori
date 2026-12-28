import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB
import LightCraftTakeover

/// Gives chidori's catalog the names that files and folders on the NAS get (#970).
///
/// Everything happens in a folder of its own, in copies. chidori's catalog only changes when `CatalogSwap` puts such a
/// copy in place, as after the takeover from LightCraft.
public enum NamesRun {
    /// The names in a run's folder.
    enum File {
        static let before = Takeover.File.before
        static let after = Takeover.File.after
        static let check = Takeover.File.check
        static let taken = Takeover.File.taken
        static let listing = "listing.jsonl"
        /// The list for the NAS.
        static let renames = "renames.jsonl"
        static let changes = "changes.json"
        static let log = "renames.log"
        static let listingAfter = "listing-after.jsonl"
        static let report = "report.txt"
        static let finalReport = "report-after.txt"
        /// In the folder for the runs, because the run itself is removed then.
        static let disagreement = "disagreement.txt"
    }

    /// `check.py` has to have seen all of these.
    static let kind = CatalogSwap.Kind(
        name: "clean names",
        checkedFiles: [File.before, File.after, File.taken, File.listing, File.renames, File.log, File.listingAfter], hasAttempts: true)

    public struct Prepared {
        public let folder: URL
        public let renames: Int
        public let kept: Int
        public let itemsWithNewPath: Int
        public let changedCollections: Int
    }

    public static func swap(
        catalog: URL, run: URL, backups: URL?, say: @escaping (String) -> Void, openPrograms: @escaping () -> [String]
    ) -> CatalogSwap {
        CatalogSwap(kind, catalog: catalog, run: run, backups: backups, say: say, openPrograms: openPrograms)
    }

    /// A file or folder that was named in Terminal.
    public static func file(_ path: String, isFolder: Bool = false) throws -> URL {
        guard path.hasPrefix("/") else { throw NamesRefusal.notAWholePath(path) }
        return URL(filePath: path, directoryHint: isFolder ? .isDirectory : .notDirectory)
    }

    // MARK: - Before anything is renamed

    /// Finds out what can be renamed, and writes the list for the NAS into a new run.
    ///
    /// - Parameter beforeCheck: Test hook: gets the folder of the run right before `check.py` looks at it.
    public static func prepare(
        catalog: URL, listing: URL, folder: URL, openPrograms: () -> [String], mark: Int32 = .random(in: 1...Int32.max),
        beforeCheck: (URL) throws -> Void = { _ in }
    ) throws -> Prepared {
        let open = openPrograms()
        guard open.isEmpty else { throw NamesRefusal.programsOpen(open) }
        try requireRunsElsewhere(folder, than: catalog)
        guard !FileManager.default.fileExists(atPath: folder.appending(path: Takeover.File.leaveOut).path) else {
            throw NamesRefusal.folderOfTheTakeover
        }
        return try RunFolder.use(folder) { run in
            let disagreement = folder.appending(path: File.disagreement)
            if FileManager.default.fileExists(atPath: disagreement.path) { try FileManager.default.removeItem(at: disagreement) }
            func file(_ name: String) -> URL { run.work.appending(path: name) }
            try FileManager.default.copyItem(at: listing, to: file(File.listing))
            let listing = try Listing(file(File.listing))
            try copyCatalog(catalog, to: file(File.before))

            let plan = try withDatabase(file(File.before), isReadOnly: true) { queue in
                try queue.read { try RenamePlan(listing, CatalogTree($0)) }
            }
            // The report goes with the refusal otherwise, so say it here.
            guard !plan.renames.isEmpty else { throw NamesRefusal.nothingToRename }
            try LineFile.write(
                RenameHeader(format: Rename.format, root: listing.root, run: String(mark)), plan.renames, to: file(File.renames))
            let changed = try rehearse(plan.changes, in: run.work) {
                try beforeCheck(run.work)
                if let text = try problemsOfTheCheck(run.work) {
                    try Data("Nothing was renamed. If everything in this plan had been, the second check would say this:\n\n\(text)".utf8).write(to: disagreement)
                    throw NamesRefusal.checkDisagrees
                }
            }
            try JSONEncoder().encode(plan.changes).write(to: file(File.changes))
            // It says which run is in place (`CatalogSwap`). The catalog's own number stays, because it belongs to the takeover.
            try withDatabase(file(File.taken)) { queue in try queue.write { try $0.execute(sql: "PRAGMA user_version = \(mark)") } }
            try Data(report(plan, changed).utf8).write(to: file(File.report))
            return Prepared(
                folder: try run.finish(), renames: plan.renames.count, kept: plan.kept.count, itemsWithNewPath: changed.itemsWithNewPath,
                changedCollections: Set(changed.collections.map(\.name)).count)
        }
    }

    struct RenameHeader: Codable {
        let format: String
        let root: RealName
        let run: String
    }

    /// Does everything to a copy that is thrown away. If the catalog can't have these names, or the second check doesn't
    /// agree, nothing on the NAS has them yet.
    private static func rehearse(_ changes: [CatalogChange], in run: URL, _ check: () throws -> Void) throws -> ChangedCatalog {
        let copy = run.appending(path: File.after)
        defer {
            try? FileManager.default.removeItem(at: copy)
            try? removeCatalogLogs(copy)
        }
        let changed = try write(changes, run.appending(path: File.before), to: copy)
        // Before chidori's code opens the copy, which makes other files beside it.
        try check()
        // chidori's own code reads them, and refuses what doesn't fit together.
        let catalog = try CatalogDatabase(path: copy.path)
        _ = try catalog.folders()
        let ids = changes.compactMap { if case .item(let id) = $0.target { id } else { nil } }
        for start in stride(from: 0, to: ids.count, by: 10_000) { _ = try catalog.mediaItems(ids: Array(ids[start..<min(start + 10_000, ids.count)])) }
        return changed
    }

    /// What `check.py` would say about this run once everything in it is renamed. Nil if that is fine.
    ///
    /// It has its own way to find out which photo a file is. If it found another one only afterwards, everything on the
    /// NAS would have to be taken back.
    private static func problemsOfTheCheck(_ run: URL) throws -> String? {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/python3")
        // It is beside this folder. `just clean-names` builds this program from the same files that it runs beside.
        let program = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "check.py")
        process.arguments = ["-B", program.path, "--planned", run.path]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let text = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        process.waitUntilExit()
        return process.terminationStatus == 0 ? nil : text
    }

    // MARK: - Afterwards

    /// Makes the new catalog of the run from the log of the NAS. It can be done again, such as with a later log.
    public static func apply(run: URL, log: URL, listingAfter: URL) throws -> (items: Int, folders: Int, keptOnTheNAS: Int) {
        func file(_ name: String) -> URL { run.appending(path: name) }
        let files = FileManager.default
        guard run.lastPathComponent.wholeMatch(of: /run-[0-9]+/) != nil, files.fileExists(atPath: file(File.changes).path) else {
            throw NamesRefusal.notARun
        }
        return try RunFolder.lock(run.deletingLastPathComponent()) {
            let done = try RenameLog(log)
            let (header, lines) = try LineFile.read(file(File.renames), format: Rename.format)
            let own = try LineFile.decode(RenameHeader.self, header, file(File.renames))
            guard try done.header == .init(run: own.run, renames: LineFile.checksum(file(File.renames))) else { throw NamesRefusal.logOfAnotherRun }
            guard !done.renamed.isEmpty else { throw NamesRefusal.nothingWasRenamed }
            _ = try LineFile.read(listingAfter, format: Listing.format)

            // An answer of the check from before doesn't count for the new one.
            for name in [File.check, File.after, File.log, File.listingAfter] where files.fileExists(atPath: file(name).path) {
                try files.removeItem(at: file(name))
            }
            try files.copyItem(at: log, to: file(File.log))
            try files.copyItem(at: listingAfter, to: file(File.listingAfter))
            let changes = try JSONDecoder().decode([CatalogChange].self, from: Data(contentsOf: file(File.changes)))
                .filter { done.renamed.contains($0.n) }
            let unfinished = file("after-unfinished.sqlite")
            try? files.removeItem(at: unfinished)
            let changed = try write(changes, file(File.before), to: unfinished)
            try files.moveItem(at: unfinished, to: file(File.after))
            let renames = try lines.map { try LineFile.decode(Rename.self, $0, file(File.renames)) }
            try Data(finalReport(renames, done, changed).utf8).write(to: file(File.finalReport))
            return (changed.items, changed.folders, lines.count - done.renamed.count)
        }
    }

    private static func write(_ changes: [CatalogChange], _ before: URL, to copy: URL) throws -> ChangedCatalog {
        // On the same disk, this takes no time and no space.
        try FileManager.default.copyItem(at: before, to: copy)
        return try withDatabase(copy) { queue in
            let changed = try queue.write { try rename(changes, in: $0) }
            try queue.read { db in
                guard try String.fetchAll(db, sql: "PRAGMA integrity_check(1)") == ["ok"], try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil else {
                    throw TakeoverRefusal.catalogDamaged
                }
            }
            return changed
        }
    }

    /// Closes it before anybody copies or moves the file.
    private static func withDatabase<Result>(_ file: URL, isReadOnly: Bool = false, _ body: (DatabaseQueue) throws -> Result) throws -> Result {
        var configuration = Configuration()
        configuration.readonly = isReadOnly
        let queue = try DatabaseQueue(path: file.path, configuration: configuration)
        let result = try body(queue)
        try queue.close()
        return result
    }

    // MARK: - Reports

    private static func report(_ plan: RenamePlan, _ changed: ChangedCatalog) -> String {
        let known = Set(plan.changes.map(\.n))
        var lines = [
            "\(plan.renames.count) of \(plan.renames.count + plan.kept.count) files and folders in the plan can get their new names: "
                + "\(plan.renames.count { !$0.folder }) files and \(plan.renames.count(where: \.folder)) folders. Nothing was renamed yet.",
            "\(known.count) of them are in chidori: \(changed.items) files and \(changed.folders) folders. The others are in folders that weren't indexed, "
                + "or are files that chidori doesn't show.",
        ]
        lines += consequences(changed)
        for reason in KeptName.allCases {
            let kept = plan.kept.filter { $0.reason == reason }
            guard !kept.isEmpty else { continue }
            lines += ["", "\(kept.count) KEEP THEIR NAMES. \(reason.text):"] + kept.map { "    \($0.wanted.in.appending($0.wanted.old).shown)" }
        }
        let unknown = plan.renames.filter { !known.contains($0.n) }
        if !unknown.isEmpty {
            lines += ["", "\(unknown.count) get their new names, but chidori doesn't know them:"] + unknown.map { "    \($0.in.appending($0.old).shown)" }
        }
        lines += ["", "All that get a new name:"] + plan.renames.map { "    \($0.in.appending($0.old).shown) → \($0.new.shown)" }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func finalReport(_ renames: [Rename], _ log: RenameLog, _ changed: ChangedCatalog) -> String {
        var lines = ["\(log.renamed.count) of \(renames.count) files and folders have their new names. In the catalog, those are \(changed.items) files and "
            + "\(changed.folders) folders."] + consequences(changed)
        func list(_ title: String, _ numbers: (Rename) -> String?) {
            let found = renames.compactMap { rename in numbers(rename).map { "    \(rename.in.appending(rename.old).shown)\($0)" } }
            if !found.isEmpty { lines += ["", "\(found.count) \(title):"] + found }
        }
        list("kept their names on the NAS") { rename in
            log.renamed.contains(rename.n) ? nil : log.refused[rename.n].map { ", because \(visible($0))" } ?? ", because it was taken back"
        }
        list("were changed by somebody while they were renamed. chidori will see that") { log.changed.contains($0.n) ? "" : nil }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func consequences(_ changed: ChangedCatalog) -> [String] {
        ["\(changed.itemsWithNewPath) photos and videos have another path then, with those in renamed folders. chidori makes their thumbnails again when they "
            + "are shown, because the path is a part of the key of each thumbnail. Everything else about them stays.",
         changed.collections.isEmpty ? "No smart collection finds other photos because of the new names."
            : "SMART COLLECTIONS THAT FIND OTHER PHOTOS, because they look for a text in the path. So do collections that use them:"]
            + changed.collections.map {
                "    \(visible($0.name)): “\(visible($0.text))” is in \($0.gained) more paths, and not in \($0.lost) that had it"
            }
    }
}
