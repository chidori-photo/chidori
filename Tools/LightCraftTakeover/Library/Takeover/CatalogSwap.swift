import ChidoriDomain
import CryptoKit
import Darwin
import Foundation
import GRDB

/// Why a run's catalog wasn't put in place, or the one from before wasn't put back. Then everything is
/// where it was, but for `unfinished`.
public enum SwapRefusal: Error, Equatable, Sendable {
    case programsOpen([String])
    /// The folder isn't one of a finished run.
    case notARun
    /// `check.py` hasn't looked at the run yet.
    case notChecked
    case checkFailed
    /// This file isn't the one that was checked.
    case changedSinceTheCheck(String)
    /// Something was written to the catalog since the run made its copy.
    case catalogChanged
    /// The run's catalog is in place already.
    case alreadyInPlace
    /// Nothing of this run was put in place, or the catalog from before is back already.
    case notInPlace
    /// Another run was put in place since. That one has to be taken back first.
    case anotherRunInPlace
    /// There is no backup of chidori in this folder.
    case noBackup(folder: String)
    /// The newest backup is this many hours old.
    case oldBackup(String, hours: Int)
    /// An earlier `place` or `back` was interrupted, and was for this catalog.
    case interruptedForAnotherCatalog(String)
    /// Something else than this program has moved the folder of the catalog.
    case folderIsGone(String)
    /// It couldn't be finished, nor undone. The next `place` or `back` goes on with it.
    case unfinished(Unfinished)

    public struct Unfinished: Equatable, Sendable {
        /// `place` or `back`.
        public let command: String
        /// Such as `run-3`.
        public let run: String
        /// chidori's catalog, which is always there.
        public let catalog: String
        /// Whether it is the one that the command puts there: that of the run, or the one from before.
        public let isMoved: Bool
        /// The folder with the other one, or with an unfinished copy. Nil if there is none.
        public let other: String?
        /// In a sentence.
        public let why: String
    }
}

/// The folder of the catalog changes places with another one, so nothing that has to stay may be in it.
package func requireRunsElsewhere(_ runs: URL, than catalog: URL) throws {
    let folder = catalog.resolvingSymlinksInPath().deletingLastPathComponent()
    guard !isInside(folder, runs.appending(path: RunFolder.move)) else { throw TakeoverRefusal.runsBesideTheCatalog }
}

/// Puts the catalog of a run in the place of chidori's, and takes it back (#470).
///
/// The folder with the catalog from before gets another name, and stays beside the new one.
/// `taken.sqlite` always goes with the catalog that it belongs to. Nothing is ever deleted but this
/// program's own copies.
///
/// The Mac can stop at any moment. So macOS lets the two folders change places in one step
/// (`renamex_np`), and there is always a whole catalog where chidori looks for it. Before that, `Move` is
/// written into the folder of the runs. The next `place` or `back` finds it there. If the folders didn't
/// change places yet, it only removes the copy. If they did, it does the rest. All that can be done twice.
public struct CatalogSwap {
    /// What was done and is on the disk.
    enum Step: CaseIterable, Sendable {
        case noted, madeFolder, copied, compared, swapped, named, keptTaken, changedTaken, removedTaken, removedCopy, forgotten
    }

    /// What is about to happen, as it is written down.
    private struct Move: Codable {
        enum Command: String, Codable { case place, back }

        let command: Command
        let run: String
        /// chidori's catalog.
        let catalog: String
        /// macOS's own number for the folder that has the catalog before the move. It stays the same when
        /// the folder gets another name, so it tells whether the folders have changed places.
        let folderID: UInt64
        /// `place`: where the copy is made. `back`: where the run's catalog goes.
        let other: String
    }

    /// Whose runs these are.
    package struct Kind: Sendable {
        /// In the names of the folders that are moved aside.
        let name: String
        /// The files that the run's check has to have seen.
        let checkedFiles: [String]
        /// Whether each attempt has its own folder for runs, which starts with `run-1` again. Then the name of that folder
        /// is in those names too, and the catalog has a note beside it of which run it is from.
        let hasAttempts: Bool

        package init(name: String, checkedFiles: [String], hasAttempts: Bool = false) {
            self.name = name
            self.checkedFiles = checkedFiles
            self.hasAttempts = hasAttempts
        }

        /// The maintainer's Mac has folders with these names already, so they must stay.
        package static let takeover = Kind(
            name: "LightCraft", checkedFiles: [Takeover.File.before, Takeover.File.after, Takeover.File.taken, Takeover.File.leaveOut])
    }

    private let kind: Kind
    private let catalog: URL
    /// Such as `run-3`.
    private let run: URL
    private let backups: URL?
    private let say: (String) -> Void
    private let openPrograms: () -> [String]
    private let files = FileManager.default
    /// Test hook: called after each step, to end the program there.
    var afterStep: (Step) -> Void = { _ in }

    /// - Parameters:
    ///   - run: A folder that `Takeover.run` returned.
    ///   - backups: Where chidori keeps its backups. Nil if nobody can look there.
    ///   - say: Gets what was done about an earlier command that was interrupted, in plain words.
    ///   - openPrograms: `chidori` if it is running. It is asked again right before anything is moved.
    public init(
        catalog: URL, run: URL, backups: URL? = nil, say: @escaping (String) -> Void = { _ in }, openPrograms: @escaping () -> [String]
    ) {
        self.init(.takeover, catalog: catalog, run: run, backups: backups, say: say, openPrograms: openPrograms)
    }

    /// For another program that fills a copy of the catalog, too.
    package init(
        _ kind: Kind, catalog: URL, run: URL, backups: URL?, say: @escaping (String) -> Void, openPrograms: @escaping () -> [String]
    ) {
        self.kind = kind
        // SQLite goes to where a link leads.
        self.catalog = catalog.resolvingSymlinksInPath()
        self.run = run.standardizedFileURL
        self.backups = backups
        self.say = say
        self.openPrograms = openPrograms
    }

    private var folder: URL { catalog.deletingLastPathComponent() }
    private var base: URL { run.deletingLastPathComponent() }
    private var taken: URL { base.appending(path: RunFolder.taken) }
    private var note: URL { base.appending(path: RunFolder.move) }
    /// Where the catalog from before is as long as this run's is in place.
    public var before: URL { before(run.lastPathComponent) }

    private func before(_ run: String) -> URL { sibling("before \(name(of: run))") }

    /// Such as `LightCraft run-3`.
    private func name(of run: String) -> String {
        ([kind.name] + (kind.hasAttempts ? [base.lastPathComponent] : []) + [run]).joined(separator: " ")
    }

    private func sibling(_ text: String) -> URL {
        folder.deletingLastPathComponent().appending(path: "\(folder.lastPathComponent) \(text)", directoryHint: .isDirectory)
    }

    private func exists(_ file: URL) -> Bool { files.fileExists(atPath: file.path) }

    // MARK: - The two commands

    /// Returns the folder in which the catalog from before is now.
    public func putInPlace() throws -> URL {
        try requireClosed()
        guard run.lastPathComponent.wholeMatch(of: /run-[0-9]+/) != nil, exists(run) else { throw SwapRefusal.notARun }
        // The folder can have been moved since the run.
        try requireRunsElsewhere(base, than: catalog)
        return try RunFolder.lock(base) {
            if let finished = try settle(), finished.command == .place, finished.run == run.lastPathComponent { return before }
            guard !exists(before) else { throw SwapRefusal.alreadyInPlace }
            try requireBackup()
            try requirePassedCheck()
            let new = sibling("new \(UUID().uuidString)")
            try make(.place, other: new) {
                try files.createDirectory(at: new, withIntermediateDirectories: false)
                afterStep(.madeFolder)
                let copy = new.appending(path: catalog.lastPathComponent)
                try files.copyItem(at: run.appending(path: Takeover.File.after), to: copy)
                if kind.hasAttempts, let mark = try mark(of: run.appending(path: RunFolder.taken)) {
                    let note = new.appending(path: RunFolder.inPlace)
                    try Data(String(mark).utf8).write(to: note)
                    try flush(note)
                }
                try flush(copy, new)
                afterStep(.copied)
                // Last, because the copy can have taken a while.
                try requireUnchangedCatalog()
                try requireClosed()
            }
            return before
        }
    }

    /// Returns the folder in which the run's catalog is now, with everything that was done in chidori since.
    public func goBack() throws -> URL {
        try requireClosed()
        guard exists(run) else { throw SwapRefusal.notARun }
        try requireRunsElsewhere(base, than: catalog)
        return try RunFolder.lock(base) {
            if let finished = try settle(), finished.command == .back, finished.run == run.lastPathComponent { return URL(filePath: finished.other) }
            guard exists(before), exists(catalog) else { throw SwapRefusal.notInPlace }
            guard exists(taken), try mark(of: taken) == mark(of: run.appending(path: RunFolder.taken)) else { throw SwapRefusal.anotherRunInPlace }
            // `taken.sqlite` knows nothing of the runs in other folders.
            guard try !kind.hasAttempts || markInPlace() == mark(of: taken) else { throw SwapRefusal.anotherRunInPlace }
            if try isOpenElsewhere(catalog) { throw TakeoverRefusal.catalogOpen }
            // He can put the same run in place and take it back more than once.
            let names = sequence(first: 1) { $0 + 1 }.lazy.map { sibling("with \(name(of: run.lastPathComponent))" + ($0 == 1 ? "" : " \($0)")) }
            guard let after = names.first(where: { !exists($0) }) else { throw SwapRefusal.notInPlace }
            try make(.back, other: after) { try requireClosed() }
            return after
        }
    }

    // MARK: - Moving

    /// - Parameter prepare: Everything that can take time, fill the disk or be refused.
    private func make(_ command: Move.Command, other: URL, _ prepare: () throws -> Void) throws {
        let move = Move(
            command: command, run: run.lastPathComponent, catalog: catalog.path, folderID: try fileID(folder), other: other.path)
        do {
            try install(JSONEncoder().encode(move), at: note)
            afterStep(.noted)
            try prepare()
            let partner = command == .place ? other : before
            guard renamex_np(partner.path, folder.path, UInt32(RENAME_SWAP)) == 0 else { throw lastError() }
        } catch {
            try reporting(move) { try undo(move) }
            throw error
        }
        try reporting(move) { try finish(move) }
    }

    /// Finishes or undoes what an earlier command had begun. Returns it if it is finished now.
    private func settle() throws -> Move? {
        // The copy of the catalog that is only made to compare it.
        try? files.removeItem(at: run.appending(path: Takeover.File.now))
        guard let data = files.contents(atPath: note.path) else { return nil }
        let move = try JSONDecoder().decode(Move.self, from: data)
        guard move.catalog == catalog.path else { throw SwapRefusal.interruptedForAnotherCatalog(move.catalog) }
        guard exists(folder) else { throw SwapRefusal.folderIsGone(folder.path) }
        guard try fileID(folder) != move.folderID else {
            try reporting(move) { try undo(move) }
            say("""
                The last “\(move.command.rawValue)” of \(move.run) was interrupted before anything was moved, and is undone. \
                chidori's catalog is the same as before it, in \(folder.path).
                """)
            return nil
        }
        try reporting(move) { try finish(move) }
        say(move.command == .place ? """
            The last “place” of \(move.run) was interrupted, and is finished now. chidori's catalog is the one of \(move.run), in \(folder.path). \
            The one from before is in \(before(move.run).path).
            """ : """
            The last “back” of \(move.run) was interrupted, and is finished now. chidori's catalog is the one from before again, in \(folder.path). \
            The one of \(move.run) is in \(move.other).
            """)
        return move
    }

    /// Only before the folders have changed places. chidori's catalog wasn't touched, and `place` has only made a copy.
    private func undo(_ move: Move) throws {
        let copy = URL(filePath: move.other)
        if move.command == .place, exists(copy) {
            try files.removeItem(at: copy)
            try flush(copy.deletingLastPathComponent())
            afterStep(.removedCopy)
        }
        try forget()
    }

    /// Everything after the folders have changed places. Each step sees by itself whether it was done.
    private func finish(_ move: Move) throws {
        try flush(folder.deletingLastPathComponent())
        afterStep(.swapped)
        let own = base.appending(path: "\(move.run)/\(RunFolder.taken)"), other = URL(filePath: move.other), before = before(move.run)
        let isOwn = { try exists(taken) && mark(of: taken) == mark(of: own) }
        switch move.command {
        case .place:
            if exists(other) { try rename(other, to: before) }
            afterStep(.named)
            if exists(taken), try !isOwn() {
                try install(taken, at: before.appending(path: RunFolder.taken))
                afterStep(.keptTaken)
            }
            try install(own, at: taken)
            afterStep(.changedTaken)
        case .back:
            if exists(before) { try rename(before, to: other) }
            afterStep(.named)
            if try isOwn() {
                try install(taken, at: other.appending(path: RunFolder.taken))
                afterStep(.keptTaken)
            }
            let old = folder.appending(path: RunFolder.taken)
            if exists(old) {
                try install(old, at: taken)
                afterStep(.changedTaken)
                try remove(old)
                afterStep(.removedTaken)
            } else if try isOwn() {
                // Nothing was taken before this run.
                try remove(taken)
                afterStep(.removedTaken)
            }
        }
        try forget()
    }

    private func forget() throws {
        if exists(note) { try remove(note) }
        afterStep(.forgotten)
    }

    /// Says where everything is if `body` fails. What was noted stays, so the next command tries it again.
    private func reporting(_ move: Move, _ body: () throws -> Void) throws {
        do {
            try body()
        } catch {
            let isMoved = (try? fileID(folder)) != move.folderID
            let others = [URL(filePath: move.other), before(move.run)].filter(exists)
            throw SwapRefusal.unfinished(.init(
                command: move.command.rawValue, run: move.run, catalog: catalog.path, isMoved: isMoved, other: others.first?.path,
                why: cause(of: error)))
        }
    }

    // MARK: - Files

    /// Puts a whole copy there or nothing, also if there is a file already.
    private func install(_ source: URL, at target: URL) throws {
        try install(at: target) { try files.copyItem(at: source, to: $0) }
    }

    private func install(_ data: Data, at target: URL) throws {
        try install(at: target) { try data.write(to: $0) }
    }

    private func install(at target: URL, _ write: (URL) throws -> Void) throws {
        let unfinished = target.appendingPathExtension("unfinished")
        if exists(unfinished) { try files.removeItem(at: unfinished) }
        try write(unfinished)
        try flush(unfinished)
        try rename(unfinished, to: target)
    }

    /// Takes the place of a file that is there.
    private func rename(_ file: URL, to target: URL) throws {
        guard Darwin.rename(file.path, target.path) == 0 else { throw lastError() }
        try flush(target.deletingLastPathComponent())
    }

    private func remove(_ file: URL) throws {
        try files.removeItem(at: file)
        try flush(file.deletingLastPathComponent())
    }

    /// Waits until the files, or the names in a folder, are on the disk itself and not only in its memory. Otherwise a
    /// later step could survive a power cut without the ones before it.
    private func flush(_ paths: URL...) throws {
        for path in paths {
            let file = open(path.path, O_RDONLY | O_CLOEXEC)
            guard file >= 0 else { throw lastError() }
            defer { close(file) }
            guard fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0 else { throw lastError() }
        }
    }

    private func fileID(_ file: URL) throws -> UInt64 {
        var info = stat()
        guard stat(file.path, &info) == 0 else { throw lastError() }
        return info.st_ino
    }

    private func lastError() -> POSIXError { POSIXError(.init(rawValue: errno) ?? .EIO) }

    // MARK: - What has to be so

    private func requireClosed() throws {
        let open = openPrograms()
        guard open.isEmpty else { throw SwapRefusal.programsOpen(open) }
    }

    /// chidori makes one a day, so an older one lacks something, or the backups don't work.
    private func requireBackup() throws {
        guard let backups else { return }
        let names = try files.contentsOfDirectory(atPath: backups.path).compactMap { CatalogBackupName(fileName: $0) }
        guard let newest = names.max(by: { $0.time < $1.time }) else { throw SwapRefusal.noBackup(folder: backups.path) }
        let hours = Int(Date.now.timeIntervalSince(newest.time) / 3_600)
        guard hours < 24 else { throw SwapRefusal.oldBackup(newest.fileName, hours: hours) }
    }

    private func requirePassedCheck() throws {
        struct Answer: Decodable {
            let passed: Bool
            /// The SHA-256 of each file.
            let files: [String: String]
        }
        guard let data = files.contents(atPath: run.appending(path: Takeover.File.check).path),
              let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw SwapRefusal.notChecked }
        guard answer.passed else { throw SwapRefusal.checkFailed }
        for name in kind.checkedFiles + (exists(run.appending(path: Takeover.File.takenBefore)) ? [Takeover.File.takenBefore] : []) {
            guard try answer.files[name] == checksum(run.appending(path: name)) else { throw SwapRefusal.changedSinceTheCheck(name) }
        }
    }

    /// Two copies of an unchanged catalog have the same bytes (`copyCatalog`).
    private func requireUnchangedCatalog() throws {
        let now = run.appending(path: Takeover.File.now)
        defer { try? files.removeItem(at: now) }
        try copyCatalog(catalog, to: now)
        afterStep(.compared)
        guard files.contentsEqual(atPath: now.path, andPath: run.appending(path: Takeover.File.before).path) else {
            throw SwapRefusal.catalogChanged
        }
    }

    /// Nil if the file isn't there.
    private func checksum(_ file: URL) throws -> String? {
        guard exists(file) else { return nil }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 1 << 22), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Of the run that chidori's catalog is from. Nil if it is from none that notes this.
    private func markInPlace() -> Int32? {
        files.contents(atPath: folder.appending(path: RunFolder.inPlace).path).flatMap { Int32(String(decoding: $0, as: UTF8.self)) }
    }

    private func mark(of file: URL) throws -> Int32? {
        var configuration = Configuration()
        configuration.readonly = true
        let queue = try DatabaseQueue(path: file.path, configuration: configuration)
        defer { try? queue.close() }
        return try queue.read(TakenBefore.mark)
    }
}
