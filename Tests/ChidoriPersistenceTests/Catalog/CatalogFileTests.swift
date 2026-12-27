// Covers features/catalog/catalog-backup.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// A temporary folder for the file of a catalog.
private final class CatalogPlace {
    let folder: URL
    var path: String { folder.appendingPathComponent("catalog.sqlite").path }

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-catalog-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func write(_ text: String, to suffix: String = "") throws {
        try Data(text.utf8).write(to: URL(fileURLWithPath: path + suffix))
    }

    /// Every file with its contents, keyed by its path in the folder.
    func files() throws -> [String: Data] {
        var files: [String: Data] = [:]
        for name in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            files[name] = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path)
        }
        return files
    }
}

private struct FixedClock: CatalogClock {
    func nowMilliseconds() -> Int64 { 1_799_175_600_000 } // 2027-01-05T19:00:00Z
    func awakeTime() -> Duration { .zero }
}

@Test func whatIsInThePlaceOfTheCatalogIsToldWithoutChangingIt() throws {
    let place = try CatalogPlace()
    #expect(try CatalogDatabase.stateOfFile(atPath: place.path) == .missing(hasLog: false))
    #expect(try CatalogDatabase.stateOfFile(atPath: place.path + "/nowhere/catalog.sqlite") == .missing(hasLog: false))

    try place.write("left over", to: "-wal")
    #expect(try CatalogDatabase.stateOfFile(atPath: place.path) == .missing(hasLog: true))
    // SQLite deletes that log as soon as it opens the empty file.
    try place.write("")
    #expect(try CatalogDatabase.stateOfFile(atPath: place.path) == .empty)
    #expect(try place.files() == ["catalog.sqlite": Data(), "catalog.sqlite-wal": Data("left over".utf8)])
}

/// A database that chidori made, but quit before it wrote anything to it.
@Test func aDatabaseWithoutACatalogInItIsEmpty() throws {
    let place = try CatalogPlace()
    let queue = try DatabaseQueue(path: place.path)
    try queue.writeWithoutTransaction { _ = try String.fetchOne($0, sql: "PRAGMA journal_mode = WAL") }
    try queue.close()
    #expect(try !#require(place.files()["catalog.sqlite"]).isEmpty)
    #expect(try CatalogDatabase.stateOfFile(atPath: place.path) == .empty)
}

@Test func aCatalogWithoutALibraryIsACatalog() throws {
    let place = try CatalogPlace()
    let catalog = try CatalogDatabase(path: place.path)
    #expect(try CatalogDatabase.stateOfFile(atPath: place.path) == .catalog, "while it is open")
    try catalog.dbQueue.close()
    #expect(try CatalogDatabase.stateOfFile(atPath: place.path) == .catalog)
}

@Test func aDamagedFileIsNotCalledEmpty() throws {
    let place = try CatalogPlace()
    try Data(repeating: 0xAB, count: 8_192).write(to: URL(fileURLWithPath: place.path))
    #expect {
        try CatalogDatabase.stateOfFile(atPath: place.path)
    } throws: { CatalogDatabase.meansDamage($0) }
}

/// Such as a link to a disk that isn't connected.
@Test func aFileThatCannotBeLookedAtIsNotCalledEmptyOrMissing() throws {
    let place = try CatalogPlace()
    try FileManager.default.createSymbolicLink(
        atPath: place.path, withDestinationPath: place.folder.path + "/nowhere/catalog.sqlite")
    #expect {
        try CatalogDatabase.stateOfFile(atPath: place.path)
    } throws: { !CatalogDatabase.meansDamage($0) }
}

@Test func startingAnewSetsAsideWhatIsLeft() throws {
    let place = try CatalogPlace()
    let contents = ["": "", "-wal": "log", "-journal": "journal", "-shm": "index"]
    for (suffix, text) in contents {
        try place.write(text, to: suffix)
    }

    try CatalogDatabase.startAnew(atPath: place.path, clock: FixedClock())

    #expect(try CatalogDatabase.stateOfFile(atPath: place.path) == .catalog)
    let files = try place.files()
    for (suffix, text) in contents {
        #expect(files["Set aside 20270105T190000Z/catalog.sqlite\(suffix)"] == Data(text.utf8))
    }
}

@Test func startingAnewWithoutAFileOnlyMakesTheCatalog() throws {
    let place = try CatalogPlace()
    let path = place.folder.appendingPathComponent("Chidori/catalog.sqlite").path
    try CatalogDatabase.startAnew(atPath: path, clock: FixedClock())
    #expect(try CatalogDatabase.stateOfFile(atPath: path) == .catalog)
    #expect(try place.files().keys.allSatisfy { !$0.contains("Set aside") })
}

/// Such as a backup that was restored while the window still asked.
@Test func startingAnewLeavesACatalogAlone() throws {
    let place = try CatalogPlace()
    let catalog = try CatalogDatabase(path: place.path)
    try catalog.write { try insertVolume($0) }

    try CatalogDatabase.startAnew(atPath: place.path, clock: FixedClock())

    #expect(try CatalogDatabase(path: place.path).read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM volumes") } == 1)
    #expect(try place.files().keys.allSatisfy { !$0.contains("Set aside") })
}
