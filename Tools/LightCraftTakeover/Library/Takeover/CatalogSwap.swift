import CryptoKit
import Foundation
import GRDB

/// Why a run's catalog wasn't put in place, or the one from before wasn't put back. Then everything is
/// where it was.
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
    case noBackup(folder: String)
    case oldBackup(String, hours: Int)
    case interruptedForAnotherCatalog(String)
    case folderIsGone(String)
    case unfinished(Unfinished)

    public struct Unfinished: Equatable, Sendable {
        public let command: String
        public let run: String
        public let catalog: String
        public let isMoved: Bool
        public let other: String?
        public let why: String
    }
}

/// Puts the catalog of a run in the place of chidori's, and takes it back (#470).
///
/// Whole folders change places and nothing is ever deleted: the folder with the catalog from before
/// gets another name, and stays beside the new one. `taken.sqlite` always goes with the catalog that it
/// belongs to.
public struct CatalogSwap {
    private let catalog: URL
    /// Such as `run-3`.
    private let run: URL
    private let openPrograms: () -> [String]
    private let files = FileManager.default
    enum Step: CaseIterable, Sendable { case copied, swapped, forgotten }
    var afterStep: (Step) -> Void = { _ in }

    /// - Parameters:
    ///   - run: A folder that `Takeover.run` returned.
    ///   - openPrograms: `chidori` if it is running. It is asked again right before anything is moved.
    public init(catalog: URL, run: URL, backups: URL? = nil, say: (String) -> Void = { _ in }, openPrograms: @escaping () -> [String]) {
        // SQLite goes to where a link leads.
        self.catalog = catalog.resolvingSymlinksInPath()
        self.run = run.standardizedFileURL
        self.openPrograms = openPrograms
    }

    private var folder: URL { catalog.deletingLastPathComponent() }
    private var taken: URL { run.deletingLastPathComponent().appending(path: RunFolder.taken) }
    /// Where the catalog from before is as long as this run's is in place.
    public var before: URL { sibling("before LightCraft \(run.lastPathComponent)") }

    private func sibling(_ text: String) -> URL {
        folder.deletingLastPathComponent().appending(path: "\(folder.lastPathComponent) \(text)", directoryHint: .isDirectory)
    }

    private func exists(_ file: URL) -> Bool { files.fileExists(atPath: file.path) }

    /// Returns the folder in which the catalog from before is now.
    public func putInPlace() throws -> URL {
        try requireClosed()
        guard run.lastPathComponent.wholeMatch(of: /run-[0-9]+/) != nil, exists(run) else { throw SwapRefusal.notARun }
        return try RunFolder.lock(run.deletingLastPathComponent()) {
            guard !exists(before) else { throw SwapRefusal.alreadyInPlace }
            try requirePassedCheck()
            try requireUnchangedCatalog()

            let new = sibling("new \(UUID().uuidString)")
            try files.createDirectory(at: new, withIntermediateDirectories: false)
            do {
                // Everything that can take time or fill the disk comes before the first move.
                try files.copyItem(at: run.appending(path: Takeover.File.after), to: new.appending(path: catalog.lastPathComponent))
                try files.copyItem(at: run.appending(path: RunFolder.taken), to: new.appending(path: RunFolder.taken))
                try requireClosed()
                afterStep(.copied)
                try Moves.all { moves in
                    try moves.move(folder, to: before)
                    afterStep(.swapped)
                    try moves.move(new, to: folder)
                    afterStep(.swapped)
                    if exists(taken) { try moves.move(taken, to: before.appending(path: RunFolder.taken)) }
                    try moves.move(folder.appending(path: RunFolder.taken), to: taken)
                    afterStep(.forgotten)
                }
            } catch {
                // Only a copy, and only if it isn't in place.
                try? files.removeItem(at: new)
                throw error
            }
            return before
        }
    }

    /// Returns the folder in which the run's catalog is now, with everything that was done in chidori since.
    public func goBack() throws -> URL {
        try requireClosed()
        return try RunFolder.lock(run.deletingLastPathComponent()) {
            guard exists(before), exists(catalog) else { throw SwapRefusal.notInPlace }
            guard exists(taken), try mark(of: taken) == mark(of: run.appending(path: RunFolder.taken)) else { throw SwapRefusal.anotherRunInPlace }
            if try isOpenElsewhere(catalog) { throw TakeoverRefusal.catalogOpen }
            // He can put the same run in place and take it back more than once.
            let names = sequence(first: 1) { $0 + 1 }.lazy.map { sibling("with LightCraft \(run.lastPathComponent)" + ($0 == 1 ? "" : " \($0)")) }
            guard let after = names.first(where: { !exists($0) }) else { throw SwapRefusal.notInPlace }
            try Moves.all { moves in
                try moves.move(folder, to: after)
                afterStep(.swapped)
                try moves.move(before, to: folder)
                afterStep(.swapped)
                try moves.move(taken, to: after.appending(path: RunFolder.taken))
                let own = folder.appending(path: RunFolder.taken)
                if exists(own) { try moves.move(own, to: taken) }
                afterStep(.forgotten)
            }
            return after
        }
    }

    // MARK: - What has to be so

    private func requireClosed() throws {
        let open = openPrograms()
        guard open.isEmpty else { throw SwapRefusal.programsOpen(open) }
    }

    private func requirePassedCheck() throws {
        struct Answer: Decodable {
            let passed: Bool
            /// The SHA-256 of each file.
            let files: [String: String]
        }
        guard let data = files.contents(atPath: run.appending(path: Takeover.File.check).path) else { throw SwapRefusal.notChecked }
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        guard answer.passed else { throw SwapRefusal.checkFailed }
        let needed = [Takeover.File.before, Takeover.File.after, Takeover.File.taken, Takeover.File.leaveOut]
        for name in needed + (exists(run.appending(path: Takeover.File.takenBefore)) ? [Takeover.File.takenBefore] : []) {
            guard try answer.files[name] == checksum(run.appending(path: name)) else { throw SwapRefusal.changedSinceTheCheck(name) }
        }
    }

    /// Two copies of an unchanged catalog have the same bytes (`copyCatalog`).
    private func requireUnchangedCatalog() throws {
        let now = run.appending(path: "now.sqlite")
        try? files.removeItem(at: now)
        defer { try? files.removeItem(at: now) }
        try copyCatalog(catalog, to: now)
        guard files.contentsEqual(atPath: now.path, andPath: run.appending(path: Takeover.File.before).path) else {
            throw SwapRefusal.catalogChanged
        }
    }

    private func checksum(_ file: URL) throws -> String {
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

    private func mark(of file: URL) throws -> Int32? {
        var configuration = Configuration()
        configuration.readonly = true
        let queue = try DatabaseQueue(path: file.path, configuration: configuration)
        defer { try? queue.close() }
        return try queue.read(TakenBefore.mark)
    }
}

/// Moves that all happen, or none.
private struct Moves {
    private var made: [(from: URL, to: URL)] = []

    mutating func move(_ from: URL, to: URL) throws {
        try FileManager.default.moveItem(at: from, to: to)
        made.append((from, to))
    }

    static func all(_ body: (inout Moves) throws -> Void) throws {
        var moves = Moves()
        do {
            try body(&moves)
        } catch {
            for move in moves.made.reversed() { try? FileManager.default.moveItem(at: move.to, to: move.from) }
            throw error
        }
    }
}
