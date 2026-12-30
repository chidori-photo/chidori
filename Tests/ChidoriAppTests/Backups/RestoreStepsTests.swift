// Covers "I restore a backup of a damaged catalog" in features/catalog/catalog-backup.feature: the link
// to docs/RELEASING.md, "Restore a backup from the NAS".
//
// A change to only that document has to run this, and changes nothing else in the app.
// just quick always runs this file.
import Foundation
import Testing
@testable import ChidoriApp

/// The app opens this page at one of its headings.
@Test func theStepsForRestoringAreWhereTheButtonLeads() throws {
    let steps = CatalogBackupText.restoreSteps
    let heading = try #require(steps.fragment)
    let file = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/RELEASING.md")
    #expect(steps.path.hasSuffix("/docs/RELEASING.md"))
    let headings = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        .filter { $0.hasPrefix("## ") }
        .map { $0.dropFirst(3).lowercased().replacing(" ", with: "-") }
    #expect(headings.contains(heading), "\(headings)")
}
