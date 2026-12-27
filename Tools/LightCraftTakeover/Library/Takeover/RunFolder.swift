import Foundation

/// The folder that the maintainer chose for the takeover, with one folder for each run in it.
///
/// Its own two files count for all runs: `leave-out.txt` and `taken.sqlite`. A run never changes
/// the second one. It writes its own, which gets there once its catalog is put in place.
struct RunFolder {
    static let leaveOut = "leave-out.txt"
    static let taken = "taken.sqlite"
    /// In the folder of a run: the second one as it was when the run began. It isn't there if nothing
    /// was taken before.
    static let takenBefore = "taken-before.sqlite"
    static let keywordProblems = "keywords-to-rename.txt"
    private static let unfinished = "-unfinished"

    let base: URL
    /// Has this name until everything is in it. So nobody takes half a run for a whole one.
    let work: URL
    private let finished: URL

    /// Runs `body` while no other run can use the folder. Its own folder is removed if it
    /// throws. If the Mac was turned off instead, the next run does that.
    static func use<Result>(_ base: URL, _ body: (RunFolder) throws -> Result) throws -> Result {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return try lock(base) { try useLocked(base, body) }
    }

    /// Runs `body` while no other run, and nobody who puts one in place, can use the folder.
    static func lock<Result>(_ base: URL, _ body: () throws -> Result) throws -> Result {
        let lock = open(base.appending(path: "lock").path, O_RDONLY | O_CREAT | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw TakeoverRefusal.anotherRun }
        defer { flock(lock, LOCK_UN) }
        return try body()
    }

    private static func useLocked<Result>(_ base: URL, _ body: (RunFolder) throws -> Result) throws -> Result {
        let files = FileManager.default
        var last = 0
        for name in try files.contentsOfDirectory(atPath: base.path) {
            guard let match = name.wholeMatch(of: /run-([0-9]{1,9})(-unfinished)?/), let number = Int(match.1) else { continue }
            if match.2 == nil {
                last = max(last, number)
            } else {
                try files.removeItem(at: base.appending(path: name))
            }
        }
        let name = "run-\(last + 1)"
        let folder = RunFolder(
            base: base, work: base.appending(path: name + unfinished, directoryHint: .isDirectory),
            finished: base.appending(path: name, directoryHint: .isDirectory))
        try files.createDirectory(at: folder.work, withIntermediateDirectories: false)
        do {
            return try body(folder)
        } catch {
            try? files.removeItem(at: folder.work)
            throw error
        }
    }

    /// Gives the folder its name, as the last thing that a run does.
    func finish() throws -> URL {
        try FileManager.default.moveItem(at: work, to: finished)
        return finished
    }
}
