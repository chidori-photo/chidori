// Scenarios: features/labeling/undo-folder-labels.feature (@ui)
#if DEBUG
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private extension ShuffledBrowser {
    /// The labels of Trip, which is open, and Other.
    var treeLabels: [ChidoriDomain.Label?] { model.folderList.known([trip.id, other.id]).map(\.colorLabel) }

    func savedFolderLabels() throws -> [ChidoriDomain.Label?] {
        try [trip.id, other.id].map { try environment.catalogStore.folder(id: $0)?.colorLabel }
    }

    /// As something else would change it, without the history.
    func labelElsewhere(_ label: ChidoriDomain.Label?, _ folderID: Int64) throws {
        _ = try writer.setFolderColorLabel(folderID: folderID, label: label)
    }
}

/// ⌘Z used to take back the label of the photo instead.
@MainActor
@Test func undoTakesBackTheLabelsOfFoldersAndNotThatOfThePhoto() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let photo = browser.shown[0]
    model.selectItem(photo)
    await model.setSelectedItemLabel(.red)
    await model.setFolderLabel(.green, for: [browser.trip.id])
    #expect(model.undoMenu == UndoMenu(undo: "Set Green Label on Folder", redo: nil))
    await model.setFolderLabel(.blue, for: [browser.trip.id, browser.other.id])
    #expect(model.undoMenu == UndoMenu(undo: "Set Blue Label on 2 Folders", redo: nil))

    let states: [(labels: [ChidoriDomain.Label?], photo: ChidoriDomain.Label?, menu: UndoMenu)] = [
        ([.blue, .blue], .red, UndoMenu(undo: "Set Blue Label on 2 Folders", redo: nil)),
        ([.green, nil], .red, UndoMenu(undo: "Set Green Label on Folder", redo: "Set Blue Label on 2 Folders")),
        ([nil, nil], .red, UndoMenu(undo: "Set Red Label", redo: "Set Green Label on Folder")),
        ([nil, nil], nil, UndoMenu(undo: nil, redo: "Set Red Label")),
    ]
    func expect(_ number: Int, _ comment: Comment) throws {
        let state = states[number]
        #expect(try browser.savedFolderLabels() == state.labels, comment)
        #expect(browser.treeLabels == state.labels, comment)
        #expect(model.folderContents?.folder?.colorLabel == state.labels[0], comment)
        #expect(try browser.item(photo).colorLabel == state.photo, comment)
        #expect(model.undoMenu == state.menu, comment)
    }
    for number in 1...3 {
        await model.takeBack(.undo).value
        try expect(number, "undo \(number)")
    }
    for number in [2, 1, 0] {
        await model.takeBack(.redo).value
        try expect(number, "redo to \(number)")
    }
}

@MainActor
@Test func takingALabelAwayFromAFolderIsUndone() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try browser.labelElsewhere(.red, browser.other.id)
    await model.setFolderLabel(nil, for: [browser.other.id])
    #expect(model.undoMenu.undo == "Remove Label from Folder")
    await model.takeBack(.undo).value
    #expect(try browser.savedFolderLabels() == [nil, .red])
    #expect(browser.treeLabels == [nil, .red])
    #expect(model.undoReport == UndoReport(
        text: "Undid “Remove Label from Folder” for “Other”.", isShown: true, kind: .done))
}

@MainActor
@Test func aFolderWithAnotherLabelByNowIsLeftOutAndAMessageSaysSo() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    await model.setFolderLabel(.green, for: [browser.trip.id, browser.other.id])
    try browser.labelElsewhere(.yellow, browser.other.id)
    await model.takeBack(.undo).value
    #expect(try browser.savedFolderLabels() == [nil, .yellow])
    #expect(model.undoReport == UndoReport(
        text: "Undid “Set Green Label on 2 Folders” for 1 folder. "
            + "1 folder was left out, because it is gone from the catalog or has another label by now.",
        isShown: true, kind: .problem))
    await model.takeBack(.redo).value
    #expect(try browser.savedFolderLabels() == [.green, .yellow], "redo does only what undo did")
}

@MainActor
@Test func ifTheOnlyFolderHasAnotherLabelByNowTheMessageSaysThatNothingWasUndone() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    await model.setFolderLabel(.green, for: [browser.other.id])
    try browser.labelElsewhere(.yellow, browser.other.id)
    await model.takeBack(.undo).value
    #expect(try browser.savedFolderLabels() == [nil, .yellow])
    #expect(model.undoReport?.text.hasPrefix("Couldn't undo “Set Green Label on Folder”") == true, "\(model.undoReport?.text ?? "")")
    #expect(model.undoReport?.kind == .problem)
}

/// It said "for 0 folders".
@MainActor
@Test(arguments: [1, 2])
func ifTheFoldersHaveTheirEarlierLabelsAlreadyTheMessageSaysThatNothingWasUndone(count: Int) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let folderIDs = Array([browser.trip.id, browser.other.id].prefix(count))
    await model.setFolderLabel(.green, for: folderIDs)
    for id in folderIDs { try browser.labelElsewhere(nil, id) }
    await model.takeBack(.undo).value
    #expect(try browser.savedFolderLabels() == [nil, nil])
    #expect(model.undoReport == UndoReport(
        text: "Nothing was undone, because "
            + (count == 1 ? "the folder already has that label." : "the folders already have those labels."),
        isShown: true, kind: .note))
}

/// I press ⌘Z for the folder, whose label waits for another change.
@MainActor
@Test func undoBeforeAFolderHasItsLabelTakesThatBack() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    model.selectItem(browser.shown[0])
    await model.setSelectedItemLabel(.red)
    let gate = AppTestGate()
    defer { gate.open() }
    model.afterEarlierChanges { _ in await gate.wait() }
    let labeling = Task.immediate { await model.setFolderLabel(.yellow, for: [browser.other.id]) }
    let undo = model.takeBack(.undo)
    gate.open()
    #expect(await labeling.value == 1)
    await undo.value
    #expect(try browser.savedFolderLabels() == [nil, nil])
    #expect(try browser.item(browser.shown[0]).colorLabel == .red)
    #expect(model.undoMenu == UndoMenu(undo: "Set Red Label", redo: "Set Yellow Label on Folder"))
}

/// Not the label of the photo: I meant the folder, which is gone.
@MainActor
@Test func undoOfAFolderLabelThatFailsUndoesNothing() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    model.selectItem(browser.shown[0])
    await model.setSelectedItemLabel(.red)
    let labeling = Task.immediate { await model.setFolderLabel(.yellow, for: [999_999]) }
    await model.takeBack(.undo).value
    #expect(await labeling.value == 0)
    #expect(try browser.item(browser.shown[0]).colorLabel == .red)
    #expect(model.folderLabelError == .notFound)
    #expect(model.undoReport?.text == "Nothing was undone, because the change before failed.")
}

/// The folders before the one that is gone have the label, so ⌘Z is about those.
@MainActor
@Test func theFoldersThatGotTheLabelBeforeAFailureAreUndone() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let labeling = Task.immediate {
        await model.setFolderLabel(.yellow, for: [browser.other.id, 999_999, browser.trip.id])
    }
    let undo = model.takeBack(.undo)
    #expect(await labeling.value == 1)
    #expect(model.folderLabelError == .notFound)
    await undo.value
    #expect(try browser.savedFolderLabels() == [nil, nil])
    #expect(browser.treeLabels == [nil, nil])
    #expect(model.undoMenu == UndoMenu(undo: nil, redo: "Set Yellow Label on Folder"))
}

@MainActor
@Test func aFolderThatHasTheLabelAlreadyLeavesNothingToUndo() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try browser.labelElsewhere(.red, browser.other.id)
    model.selectItem(browser.shown[0])
    await model.setSelectedItemLabel(.blue)
    await model.setFolderLabel(.red, for: [browser.other.id])
    #expect(model.undoReport == UndoReport(
        text: "Nothing changed, because it already has a red label.", isShown: true, kind: .note))
    #expect(model.undoMenu.undo == "Set Blue Label")
    await model.setFolderLabel(nil, for: [browser.trip.id])
    #expect(model.undoReport?.text == "Nothing changed, because it has no label.")
}
#endif
