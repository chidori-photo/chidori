// Covers features/labeling/own-label-names.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

@Test func labelNamesSurviveReopeningTheCatalog() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("chidori-label-names-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }
    let name = "Für Oma & Opa: 10 × 15, matt 🖼️"
    let given = try CatalogDatabase(path: url.path).setLabelName(LabelName(name), for: .purple)
    #expect(given[.purple]?.text == name)
    #expect(try CatalogDatabase(path: url.path).labelNames() == given)
}

/// The domain checks all of this first. SQLite does it again, in case of a mistake.
@Test(arguments: [
    "INSERT INTO label_names VALUES ('orange', 'Done', 'done')",
    "INSERT INTO label_names VALUES (NULL, 'Done', 'done')",
    "INSERT INTO label_names VALUES ('blue', '', 'done')",
    "INSERT INTO label_names VALUES ('blue', 'Done', '')",
    "INSERT INTO label_names VALUES ('blue', '\(String(repeating: "x", count: 51))', 'x')",
    // Called the same as another label, and one label with two names.
    "INSERT INTO label_names VALUES ('blue', 'LATER', 'later')",
    "INSERT INTO label_names VALUES ('blue', 'Green', 'green')",
    "INSERT INTO label_names VALUES ('blue', 'Blue', 'blue')",
    "INSERT INTO label_names VALUES ('blue', 'No label', 'no label')",
    "INSERT INTO label_names VALUES ('red', 'Done', 'done')",
])
func theCatalogRefusesLabelNamesThatChidoriNeverSaves(sql: String) throws {
    let catalog = try makeDatabase()
    let names = try catalog.setLabelName(LabelName("Later"), for: .red)
    #expect(throws: DatabaseError.self) { try catalog.write { try $0.execute(sql: sql) } }
    #expect(try catalog.labelNames() == names)
}

@Test(arguments: ["' Done '", "CAST(x'ff41' AS TEXT)", "char(8203)"])
func aDamagedLabelNameHidesNoOther(stored: String) throws {
    let catalog = try makeDatabase()
    _ = try catalog.setLabelName(LabelName("Later"), for: .red)
    try catalog.write { try $0.execute(sql: "INSERT INTO label_names VALUES ('blue', \(stored), 'x')") }
    #expect(try catalog.labelNames()[.blue] == nil)
    #expect(try catalog.labelNames()[.red]?.text == "Later")

    #expect(try catalog.setLabelName(LabelName("Done"), for: .blue)[.blue]?.text == "Done")
    #expect(try catalog.labelNames()[.blue]?.text == "Done")
}

/// Nobody sees the damaged name anywhere, so it can't be a reason to refuse one.
@Test func aDamagedLabelNameIsFreeForOtherLabels() throws {
    let catalog = try makeDatabase()
    _ = try catalog.setLabelName(LabelName("Later"), for: .red)
    try catalog.write { try $0.execute(sql: "INSERT INTO label_names VALUES ('blue', ' Done ', 'done')") }
    let names = try catalog.setLabelName(LabelName("Done"), for: .green)
    #expect(names[.green]?.text == "Done" && names[.red]?.text == "Later" && names[.blue] == nil)
    #expect(try catalog.labelNames() == names)
    #expect(try catalog.read { try String.fetchAll($0, sql: "SELECT label FROM label_names ORDER BY label") }
        == ["green", "red"])
}

/// A newer version may be able to read it.
@Test func aDamagedLabelNameThatIsNotInTheWayStays() throws {
    let catalog = try makeDatabase()
    try catalog.write { try $0.execute(sql: "INSERT INTO label_names VALUES ('blue', ' Done ', 'done')") }
    _ = try catalog.setLabelName(LabelName("Later"), for: .red)
    #expect(try catalog.read { try String.fetchAll($0, sql: "SELECT label FROM label_names ORDER BY label") }
        == ["blue", "red"])
}

/// The name itself is sound here, so it stays.
@Test func aLabelNameWithADamagedKeyStaysAndKeepsNoOtherName() throws {
    let catalog = try makeDatabase()
    try catalog.write { try $0.execute(sql: "INSERT INTO label_names VALUES ('blue', 'Later', 'done')") }
    let names = try catalog.setLabelName(LabelName("Done"), for: .green)
    #expect(names[.green]?.text == "Done" && names[.blue]?.text == "Later")
    #expect(try catalog.labelNames() == names)
    #expect(throws: CatalogError.labelNameTaken(by: .blue)) { try catalog.setLabelName(LabelName("later"), for: .red) }
}
