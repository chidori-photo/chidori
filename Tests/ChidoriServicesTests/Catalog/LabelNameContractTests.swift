// Covers features/labeling/own-label-names.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func assertLabelNameContract(_ catalog: any LabelNameCatalog & CatalogWriter) throws {
    let names = ColorLabelNames(catalog: catalog, writer: catalog)
    #expect(try names.all() == LabelNames())

    let printed = try names.call(.blue, " To  print ")
    #expect(printed[.blue]?.text == "To print")
    #expect(try names.all() == printed)
    let both = try names.call(.red, "Done")
    #expect(try names.all() == both)
    #expect(both[.blue]?.text == "To print" && both[.red]?.text == "Done")

    // What is refused changes nothing.
    #expect(throws: CatalogError.labelNameTaken(by: .red)) { try names.call(.blue, "DONE") }
    #expect(throws: CatalogError.labelNameTaken(by: .green)) { try names.call(.blue, "Green") }
    #expect(throws: CatalogError.labelNameMeansNone) { try names.call(.blue, "No label") }
    #expect(throws: CatalogError.labelNameTooLong) { try names.call(.blue, String(repeating: "x", count: 51)) }
    #expect(try names.all() == both)

    // Another name, another spelling, and none.
    #expect(try names.call(.blue, "Later")[.blue]?.text == "Later")
    #expect(try names.call(.blue, "LATER")[.blue]?.text == "LATER")
    #expect(try names.call(.blue, " ")[.blue] == nil)
    #expect(try names.call(.red, "red")[.red] == nil)
    #expect(try names.all() == LabelNames())
    #expect(try names.call(.purple, "Done")[.purple]?.text == "Done")
}

@Test func fakeCatalogSatisfiesLabelNameContract() throws {
    try assertLabelNameContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesLabelNameContract() throws {
    try assertLabelNameContract(try CatalogDatabase(path: ":memory:"))
}
