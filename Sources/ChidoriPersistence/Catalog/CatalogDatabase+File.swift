import Foundation
import GRDB
import ChidoriServices

/// What is in the place of the catalog's file.
public enum CatalogFileState: Equatable, Sendable {
    /// No file. `hasLog` says whether SQLite's files next to it are still there, which only a
    /// catalog leaves behind.
    case missing(hasLog: Bool)
    /// A file without a catalog in it: no bytes at all, or a database that chidori hasn't
    /// written anything to.
    case empty
    case catalog
}

/// Looks at the catalog's file before it is opened, and makes a new one if the user wants that.
extension CatalogDatabase {
    /// SQLite keeps unfinished or not yet merged changes in the first two, next to the
    /// catalog. It rebuilds the third one on its own.
    private static let logSuffixes = ["-journal", "-wal"]
    private static let fileSuffixes = [""] + logSuffixes + ["-shm"]

    /// Looks without changing any file there. That matters most for an empty file: opening it
    /// makes a new catalog, and SQLite then deletes the changes that are left next to it.
    /// - Throws: What SQLite throws if the file is damaged or no database, or another error if
    ///   it is there but can't be looked at.
    public static func stateOfFile(atPath path: String) throws -> CatalogFileState {
        let fileManager = FileManager.default
        do {
            _ = try fileManager.attributesOfItem(atPath: path)
        } catch CocoaError.fileReadNoSuchFile {
            // Any other error doesn't mean that it is gone.
            return .missing(hasLog: logSuffixes.contains { fileManager.fileExists(atPath: path + $0) })
        }
        let hasMigrations = try readCopy(ofCatalogAt: path) { try !migrator.appliedIdentifiers($0).isEmpty }
        return hasMigrations ? .catalog : .empty
    }

    /// Makes a new catalog in the place of one that is missing or empty. Moves what is left of
    /// that one into a folder next to it. Does nothing if there is a catalog, for example
    /// because the user has restored a backup meanwhile.
    public static func startAnew(atPath path: String, clock: any CatalogClock = SystemCatalogClock()) throws {
        guard try stateOfFile(atPath: path) != .catalog else {
            return
        }
        let fileManager = FileManager.default
        let file = URL(fileURLWithPath: path, isDirectory: false)
        let folder = file.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let leftovers = fileSuffixes.map { file.lastPathComponent + $0 }
            .filter { fileManager.fileExists(atPath: folder.appendingPathComponent($0).path) }
        if !leftovers.isEmpty {
            let time = Date(timeIntervalSince1970: Double(clock.nowMilliseconds()) / 1_000)
                .formatted(Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted, timeZone: .gmt))
            let aside = folder.appendingPathComponent("Set aside \(time)", isDirectory: true)
            try fileManager.createDirectory(at: aside, withIntermediateDirectories: false)
            // If this stops halfway, what is left still says that there was a catalog.
            for name in leftovers {
                try fileManager.moveItem(
                    at: folder.appendingPathComponent(name), to: aside.appendingPathComponent(name))
            }
        }
        _ = try CatalogDatabase(path: path, clock: clock)
    }

    /// Reads a temporary copy of the catalog at `path`, without changing any file there.
    ///
    /// SQLite can write even when it only reads: after a crash, opening the catalog applies or
    /// undoes the changes left in the files next to it. The copy takes less than a
    /// millisecond whatever the catalog's size, because `copyItem` clones
    /// files on APFS: both share the same blocks on disk until one changes.
    /// The copy goes into `temporaryDirectory` and is always removed again.
    static func readCopy<Value>(
        ofCatalogAt path: String,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        _ read: (Database) throws -> Value
    ) throws -> Value {
        let fileManager = FileManager.default
        let directory = temporaryDirectory
            .appendingPathComponent("chidori-catalog-check-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // `defer` runs when the function ends, also when it throws.
        defer { try? fileManager.removeItem(at: directory) }

        let copy = directory.appendingPathComponent("catalog.sqlite").path
        // Always the catalog itself: SQLite would make a new, empty one if it isn't there.
        try fileManager.copyItem(atPath: path, toPath: copy)
        for suffix in logSuffixes where fileManager.fileExists(atPath: path + suffix) {
            try fileManager.copyItem(atPath: path + suffix, toPath: copy + suffix)
        }
        let queue = try DatabaseQueue(path: copy, configuration: connectionConfiguration)
        let value = try queue.read(read)
        try queue.close()
        return value
    }
}
