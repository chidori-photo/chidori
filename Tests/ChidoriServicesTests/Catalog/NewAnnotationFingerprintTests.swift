// Covers "Whatever gives a photo a label or keyword has it read" in
// features/labeling/labels-and-moves.feature.
import Testing
import ChidoriDomain
import ChidoriServices

@Test(arguments: CatalogKind.allCases)
func newLabelsAskForFingerprints(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.label(.red, 1)
    #expect(test.newlyAnnotated.take() == [[1]])
    // Photo 1 is red already.
    try await test.label(.red, 1, 2)
    #expect(test.newlyAnnotated.take() == [[2]])
    try await test.label(.red, 1, 2)
    try await test.label(nil, 1, 2, 3)
    #expect(test.newlyAnnotated.take().isEmpty, "nothing changed, and then only labels were removed")

    _ = try await test.changes.undo()
    #expect(test.newlyAnnotated.take() == [[1, 2]])
    _ = try await test.changes.redo()
    #expect(test.newlyAnnotated.take().isEmpty)
    _ = try await test.changes.undo()
    _ = try await test.changes.undo()
    #expect(test.newlyAnnotated.take() == [[1, 2]], "the second undo removes a label")
    _ = try await test.changes.redo()
    #expect(test.newlyAnnotated.take() == [[2]])
}

@Test(arguments: CatalogKind.allCases)
func newKeywordsAskForFingerprints(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let rome = try #require(try await test.add("Rome", to: 1).newKeywords.first)
    #expect(test.newlyAnnotated.take() == [[1]])
    try await test.add("Rome", to: 1, 2)
    #expect(test.newlyAnnotated.take() == [[2]])
    try await test.add("Rome", to: 1, 2)
    _ = try await test.changes.renameKeyword(rome.id, to: "Roma")
    _ = try await test.changes.removeKeyword(rome.id, from: test.items(1))
    #expect(test.newlyAnnotated.take().isEmpty)

    _ = try await test.changes.undo()
    #expect(test.newlyAnnotated.take() == [[1]])
    _ = try await test.changes.redo()
    _ = try await test.changes.deleteKeyword(rome.id)
    #expect(test.newlyAnnotated.take().isEmpty)
    _ = try await test.changes.undo()
    #expect(test.newlyAnnotated.take() == [[2]], "a deleted keyword came back")
}

@Test(arguments: CatalogKind.allCases)
func refusedChangesAskForNoFingerprints(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let shown = try test.items(1, 2)
    try test.save("b", size: 500)
    await #expect(throws: CatalogError.self) { try await test.changes.setColorLabels(shown, label: .red) }
    await #expect(throws: CatalogError.self) {
        try await test.changes.addKeywords(test.keywords.choices(typed: "Rome"), to: shown)
    }
    #expect(try await test.changes.undo() == nil)
    #expect(try await test.changes.redo() == nil)
    #expect(test.newlyAnnotated.take().isEmpty)

    // This undo leaves out its only photo, which is another one by now.
    try await test.label(.red, 1)
    try await test.label(nil, 1)
    #expect(test.newlyAnnotated.take() == [[1]])
    try test.save("a", size: 500)
    #expect(try await test.changes.undo()?.undone.leftOutCount == 1)
    #expect(test.newlyAnnotated.take().isEmpty)
}
