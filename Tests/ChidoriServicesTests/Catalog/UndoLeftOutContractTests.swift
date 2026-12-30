// Covers "The file of a photo has changed since" in features/labeling/undo.feature.
// What is left out and why is tested in UndoRuleTests, and here that the catalog asks it.
import Testing
import ChidoriDomain
import ChidoriServices

/// The time can lose what is below a second. An undo keeps the one from the change, so that a
/// step means the same file however often it is undone and redone.
@Test func anUndoKeepsTheFileOfTheChange() async throws {
    let test = try UndoTest()
    try await test.label(.red, 1)
    let rome = try #require(try await test.add("Rome", to: 1).newKeywords.first)
    try test.rewrite(1, modifiedAt: 1_999)
    #expect(try await test.changes.undo()?.undone.change == .keywords(KeywordChange(
        .removed, photos: [.init(itemID: 1, fileSize: 100, modifiedAt: 1_000, keywordIDs: [rome.id])],
        deletedKeywords: [rome], matchCount: 0)))
    #expect(try await test.changes.undo()?.undone.change == .colorLabels(ColorLabelChange(
        photos: [.init(itemID: 1, fileSize: 100, modifiedAt: 1_000, before: .red, after: nil)], matchCount: 0)))
}
