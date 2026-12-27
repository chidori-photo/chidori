// Scenarios: features/labeling/edit-keywords.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private func makeModel(adding typed: String = "") async throws -> AppModel {
    let (model, _) = try makeKeywordModel()
    if !typed.isEmpty {
        try model.createKeywords(typed)
    }
    model.expandsKeywordList = true
    await model.readKeywordTree()
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    return model
}

@MainActor
private extension AppModel {
    func rename(_ path: String, to name: String) async throws {
        startRenamingKeyword(try keywordID(path))
        try #require(keywordList.renamedID != nil)
        keywordList.newName = name
        renameKeyword()
        await newestChange?.value
    }

    var allPaths: [String] {
        get throws {
            let tree = try #require(environment).photoKeywords.all()
            return tree.keywords.map { tree.path(of: $0.id).map(\.name.text).joined(separator: " > ") }.sorted()
        }
    }
}

@MainActor
@Test func aNewNameIsShownEverywhere() async throws {
    let model = try await makeModel()
    let rome = try model.keywordID("Italy > Rome")
    try model.select(["harbor.jpg"])
    model.changeSelectedKeyword(.add([.existing(rome)]))
    await model.newestChange?.value
    // Their numbers wait for another selection.
    try model.select(["harbor.jpg"])
    model.startChoosingKeyword()
    await model.addKeywords("Rome")
    model.filterByKeyword(rome)
    await model.waitForFilter()
    let photos = model.folderContents?.snapshot.itemIDs

    try await model.rename("Italy > Rome", to: " Roma ")
    #expect(try model.allPaths == ["Family", "Italy", "Italy > Roma"])
    #expect(model.keywordList.rows.map(\.path) == ["Family", "Italy", "Italy > Roma"])
    #expect(model.keywordList.renamedID == nil && model.keywordList.renameProblem == nil)
    #expect(model.spokenText?.text == "Renamed “Rome” to “Roma”")
    #expect(model.recentKeywords.map(\.path) == ["Italy > Roma"])
    #expect(model.chosenKeyword?.path == "Italy > Roma")
    #expect(FilterText.summary(model.namedFilter, in: model.filtering.keywords, labels: .colors) == "Italy > Roma")
    #expect(model.folderContents?.snapshot.itemIDs == photos)
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(model.shownKeywords?.entries?.map(\.path) == ["Italy > Roma"])
}

@MainActor
@Test(arguments: [
    ("ROME", "Another keyword in “Italy” has this name."), ("Rome, Pisa", "A keyword can't contain “,”."),
    ("Rome > Pisa", "A keyword can't contain “>”."), ("  ", "A keyword needs a name."),
])
func aRefusedNameStaysInTheField(name: String, reason: String) async throws {
    let model = try await makeModel(adding: "Italy > Pisa")
    try await model.rename("Italy > Pisa", to: name)
    #expect(try model.allPaths == ["Family", "Italy", "Italy > Pisa", "Italy > Rome"])
    #expect(model.keywordList.renamedID == (try model.keywordID("Italy > Pisa")))
    #expect(model.keywordList.newName == name)
    #expect(model.keywordList.renameProblem == reason)
    #expect(model.spokenText?.text == reason)
    #expect(model.keywordError == nil, "it is said once")
    model.keywordList.newName += "x"
    #expect(model.keywordList.renameProblem == nil)
}

@MainActor
@Test func atTheTopANameIsTakenThere() async throws {
    let model = try await makeModel()
    try await model.rename("Italy", to: "family")
    #expect(model.keywordList.renameProblem == "Another keyword at the top has this name.")
}

@MainActor
@Test func aKeywordThatIsGoneCannotBeRenamed() async throws {
    let model = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Boats")
    await model.readKeywordTree()
    model.startRenamingKeyword(try model.keywordID("Boats"))
    model.keywordList.newName = "Ships"
    model.takeBack(.undo)
    model.renameKeyword()
    await model.newestChange?.value
    #expect(model.keywordError == .keywordNotFound)
    #expect(model.keywordList.renamedID == nil)
}

@MainActor
@Test func aNewNameCanBeUndone() async throws {
    let model = try await makeModel()
    try await model.rename("Italy > Rome", to: "Roma")
    #expect(model.undoMenu.undo == "Rename Keyword")
    await model.takeBack(.undo).value
    await model.readKeywordTree()
    #expect(model.keywordList.rows.map(\.path) == ["Family", "Italy", "Italy > Rome"])
    #expect(model.undoReport?.text == "Undid “Rename Keyword”.")
    #expect(model.undoReport?.kind == .done)
    await model.takeBack(.redo).value
    #expect(try model.allPaths == ["Family", "Italy", "Italy > Roma"])

    try model.createKeywords("Italy > Rome")
    await model.takeBack(.undo).value
    #expect(try model.allPaths == ["Family", "Italy", "Italy > Roma", "Italy > Rome"])
    #expect(model.undoReport == UndoReport(
        text: "Couldn't undo “Rename Keyword”, because another keyword is called “Rome” by now.",
        isShown: true, kind: .problem))
}

/// See `KeywordListState.show`. The keywords inside one move with it.
@MainActor
@Test func onlyKeywordsThatMovedGetNewRows() async throws {
    let model = try await makeModel(adding: "Boats, Zoo")
    func rowIDs() -> [KeywordListRow.ID] { model.keywordList.rows.map(\.id) }
    let (boats, family, italy, rome, zoo) = try {
        let ids = rowIDs()
        try #require(ids.count == 5)
        return (ids[0], ids[1], ids[2], ids[3], ids[4])
    }()
    try await model.rename("Italy", to: "Japan")
    #expect(rowIDs() == [boats, family, italy, rome, zoo])

    try await model.rename("Japan", to: "Alps")
    #expect(model.keywordList.rows.map(\.path) == ["Alps", "Alps > Rome", "Boats", "Family", "Zoo"])
    #expect(Array(rowIDs().dropFirst(2)) == [boats, family, zoo])
    #expect(rowIDs()[0] != italy && rowIDs()[1] != rome)
}

@MainActor
@Test func aKeywordInAnotherPlaceGetsANewRow() throws {
    func tree(romeInside parentID: Int64) throws -> KeywordTree {
        try KeywordTree([
            Keyword(id: 1, parentID: nil, name: KeywordName("Italy")),
            Keyword(id: 2, parentID: nil, name: KeywordName("Travel")),
            Keyword(id: 3, parentID: parentID, name: KeywordName("Rome")),
        ])
    }
    let list = KeywordListState()
    list.setOpen(true, 1)
    list.setOpen(true, 2)
    var seen: Set<KeywordListRow.ID> = []
    for (parentID, paths) in [
        (Int64(1), ["Italy", "Italy > Rome", "Travel"]),
        (2, ["Italy", "Travel", "Travel > Rome"]),
        (1, ["Italy", "Italy > Rome", "Travel"]),
    ] {
        list.show(try tree(romeInside: parentID))
        #expect(list.rows.map(\.path) == paths)
        #expect(seen.insert(try #require(list.rows.first { $0.keywordID == 3 }).id).inserted)
    }
    #expect(Set(list.rows.filter { $0.keywordID != 3 }.map(\.id.generation)) == [0])
}

/// Return in an unchanged name only ends renaming, also pressed twice after a change.
@MainActor
@Test func anUnchangedNameIsNotAnnounced() async throws {
    let model = try await makeModel()
    let before = model.spokenText
    try await model.rename("Italy > Rome", to: " Rome ")
    #expect(model.keywordList.renamedID == nil)
    #expect(model.spokenText == before)
    #expect(model.undoMenu.undo == nil)

    model.startRenamingKeyword(try model.keywordID("Italy > Rome"))
    model.keywordList.newName = "Roma"
    model.renameKeyword()
    model.renameKeyword()
    await model.newestChange?.value
    #expect(model.spokenText?.text == "Renamed “Rome” to “Roma”")
    #expect(model.spokenText?.number == (before?.number ?? 0) + 1)
}

extension HostedApp {
    var keywordNameField: NSTextField? { keywordFieldNamed("New Name of the Keyword") }

    var isInKeywordName: Bool {
        keywordNameField?.currentEditor().map { $0 === window.firstResponder } ?? false
    }

    /// The view of the row in which a name is being typed.
    func rowOfKeywordName() throws -> NSTableRowView {
        let list = try panelList()
        let field = try #require(keywordNameField)
        return try #require(list.rowView(atRow: list.row(for: field), makeIfNecessary: false))
    }
}

/// Tells whether the view that it is put in has left the window since then, also if it is back.
private final class RemovalSensor: NSView {
    private(set) var wasRemoved = false

    init(in view: NSView) {
        super.init(frame: .zero)
        view.addSubview(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            wasRemoved = true
        }
    }
}

extension WindowTests {
    /// The menu can still show what was highlighted before an arrow key.
    @Test func theMenuRenamesTheKeywordThatIsHighlightedNow() async throws {
        // A menu sends its actions through the app, which this creates.
        _ = NSApplication.shared
        let model = try await makeModel()
        _ = model.moveInKeywordList(forward: true)
        let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
        menu.update()
        let index = menu.indexOfItem(withTitle: "Rename “Family”…")
        try #require(index >= 0)
        _ = model.moveInKeywordList(forward: true)
        menu.performActionForItem(at: index)
        #expect(model.keywordList.renamedID == (try model.keywordID("Italy")))
    }

    @Test func iRenameAKeywordWithoutTheMouse() async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        app.window.makeFirstResponder(try app.grid())
        try app.pressAnywhere("k", [.shift, .command])
        try #require(model.showsRightPanel)
        await waitUntil { app.isInKeywordList }
        for letter in "rom" { try app.pressAnywhere(String(letter)) }
        try await app.press(.down)
        try await app.press(.down)
        try app.chooseInKeywordMenu("Rename “Rome”…")
        try #require(model.keywordList.renamedID != nil)
        await waitUntil { app.isInKeywordName }
        #expect(app.keywordNameField?.stringValue == "Rome")
        try await app.press(.escape)
        #expect(model.keywordList.renamedID == nil)
        #expect(app.isInKeywordList && model.keywordList.highlightedRow?.path == "Italy > Rome")

        try app.chooseInKeywordMenu("Rename “Rome”…")
        await waitUntil { app.isInKeywordName }
        // The old name is selected, so the first letter replaces it.
        for letter in "Italy,\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        await waitUntil { (try? app.panelTexts().contains("A keyword can't contain “,”.")) == true }
        // The text and the reason stay while I look at a photo.
        app.window.makeFirstResponder(try app.grid())
        await app.settle()
        #expect(app.keywordNameField?.stringValue == "Italy,")
        #expect(try app.panelTexts().contains("A keyword can't contain “,”."))
        app.window.makeFirstResponder(try #require(app.keywordNameField))
        for letter in "Romania\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        #expect(try model.allPaths == ["Family", "Italy", "Italy > Romania"])
        await waitUntil { app.isInKeywordList }
        #expect(model.keywordList.highlightedRow?.path == "Italy > Romania")
        #expect(app.keywordNameField == nil)
    }

    @Test func theContextMenuRenamesAKeyword() async throws {
        let model = try await makeModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("beach.jpg")
        await waitUntil { model.shownKeywords != nil }
        app.window.makeFirstResponder(try app.grid())
        let menu = NSHostingMenu(rootView: KeywordContextMenu(
            model: model, keywordID: try model.keywordID("Italy > Rome")))
        menu.update()
        let index = menu.indexOfItem(withTitle: "Rename “Rome”…")
        try #require(index >= 0)
        menu.performActionForItem(at: index)
        try #require(model.keywordList.renamedID != nil)
        await waitUntil { app.isInKeywordName }
        for letter in "Roma\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        #expect(try model.allPaths.contains("Italy > Roma"))
        #expect(app.window.firstResponder === (try app.grid()), "where it was before")
        await waitUntil { model.shownKeywords?.entries?.map(\.path) == ["Family", "Italy > Roma"] }
    }

    /// The field above the list is far out of view then, and the list has no view for it.
    /// `K250x` stays in its place, `A250` goes to the top.
    @Test(arguments: [nil, "K250", "K250x", "A250"])
    func afterRenamingFarDownTheListIsBackAtTheKeyword(newName: String?) async throws {
        let names = (1...300).map { "K\(String(format: "%03d", $0))" }
        let model = try await makeModel(adding: names.joined(separator: ", "))
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        app.window.makeFirstResponder(try app.grid())
        try app.pressAnywhere("k", [.shift, .command])
        await waitUntil { app.isInKeywordList }
        let id = try model.keywordID("K250")
        while model.keywordList.highlighted != id { try #require(model.moveInKeywordList(forward: true)) }
        await app.settle()
        try app.chooseInKeywordMenu("Rename “K250”…")
        await waitUntil { app.isInKeywordName }
        await app.settle()
        #expect(model.keywordList.highlighted == nil)
        await waitUntil { model.keywordList.marks != nil }
        // The list keeps the view of the field for a while, but not once I scroll.
        let list = try app.panelList()
        for row in [0, list.numberOfRows - 1] {
            list.scrollRowToVisible(row)
            await app.settle()
        }
        try #require(app.isInKeywordName)
        try #require(app.keywordListField == nil)
        let spoken = model.spokenText
        if let newName {
            for letter in "\(newName)\r" { try app.pressAnywhere(String(letter)) }
            await model.newestChange?.value
        } else {
            try await app.press(.escape)
        }
        await app.settle()
        #expect(app.isInKeywordList)
        #expect(model.keywordList.highlighted == id)
        #expect(model.keywordList.renamedID == nil && app.keywordNameField == nil)
        let index = try #require(model.keywordList.rows.firstIndex { $0.keywordID == id })
        let firstRow = list.numberOfRows - model.keywordList.rows.count
        #expect(list.visibleRect.contains(list.rect(ofRow: firstRow + index).insetBy(dx: 0, dy: 1)), "it is in view")
        // SwiftUI can give it its new name for VoiceOver a moment later.
        await waitUntil { (try? app.panelTexts().contains(newName ?? "K250")) == true }
        let place = index + 1
        let row = "\(newName ?? "K250"), Not added, \(place) of 303"
        switch newName {
        case nil: #expect(model.spokenText?.text == row && model.spokenText != spoken)
        case "K250": #expect(model.spokenText == spoken)
        case let name?: #expect(model.spokenText?.text == "Renamed “K250” to “\(name)”. \(row)")
        }

        // The next arrow key goes on from there.
        try await app.press(.down)
        #expect(model.keywordList.highlightedRow?.keywordID == model.keywordList.rows[place].keywordID)
        try await app.click(0, in: app.grid())
        #expect(app.window.firstResponder === (try app.grid()))
        #expect(model.keywordList.highlighted == nil)
    }

    /// It goes to the top while I am far down. If SwiftUI moved its row there, AppKit would take
    /// the row's view away a moment later, although the row is in view by then.
    @Test func aRenamedKeywordIsShownAtItsNewPlace() async throws {
        let (model, _, app) = try await renamingFarDownTheList()
        defer { app.close() }
        let id = try model.keywordID("K250")
        let oldView = RemovalSensor(in: try app.rowOfKeywordName())
        for letter in "A250\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        // Until then, its text can still be there. Where the view is afterwards says nothing:
        // the list can use it again for any row, also for this one.
        await waitUntil { oldView.wasRemoved }
        await app.settle()
        #expect(model.keywordList.rows.first?.keywordID == id && model.keywordList.highlighted == id)
        #expect(try app.panelTexts().contains("A250"))
    }

    /// An earlier change can finish while I type. The keyword around it goes to the top, and so
    /// does the row with the field.
    @Test func iFinishANameFarDownTheListWhileTheKeywordAroundItMoves() async throws {
        let (model, _, app) = try await renamingFarDownTheList("K250 > Child")
        defer { app.close() }
        let (outer, id) = (try model.keywordID("K250"), try model.keywordID("K250 > Child"))
        let oldView = RemovalSensor(in: try app.rowOfKeywordName())
        let environment = try #require(model.environment)
        _ = try await model.changePhotos(using: environment) { try $0.renameKeyword(outer, to: "A250") }
        await model.readKeywordTree()
        await app.settle()
        for letter in "Inner\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        await waitUntil { oldView.wasRemoved }
        await app.settle()
        #expect(model.keywordList.rows.prefix(2).map(\.path) == ["A250", "A250 > Inner"])
        #expect(app.isInKeywordList && model.keywordList.highlighted == id)
        #expect(try app.panelTexts().contains("A250 > Inner"))
    }

    /// While I look at a photo, nothing holds the list back.
    @Test func theListShowsWhatMovedOnceINoLongerType() async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        let italy = try model.keywordID("Italy")
        model.startRenamingKeyword(try model.keywordID("Italy > Rome"))
        await waitUntil { app.isInKeywordName }
        for letter in "Ro" { try app.pressAnywhere(String(letter)) }
        let environment = try #require(model.environment)
        _ = try await model.changePhotos(using: environment) { try $0.renameKeyword(italy, to: "Alps") }
        await model.readKeywordTree()
        await app.settle()
        #expect(app.isInKeywordName)
        app.window.makeFirstResponder(try app.grid())
        await app.settle()
        #expect(model.keywordList.rows.map(\.path) == ["Alps", "Alps > Rome", "Family"])
        #expect(app.keywordNameField?.stringValue == "Ro")

        // The name isn't finished, but I'm not typing it, so the next change shows at once.
        _ = try await model.changePhotos(using: environment) { try $0.renameKeyword(italy, to: "Italy") }
        await model.readKeywordTree()
        #expect(model.keywordList.rows.map(\.path) == ["Family", "Italy", "Italy > Rome"])
    }

    /// The window reads the keywords after each change too, and can be faster.
    @Test func theKeyboardIsBackInTheListIfTheNewNameIsShownEarly() async throws {
        let (model, probe, app) = try await renamingFarDownTheList()
        defer { app.close() }
        let id = try model.keywordID("K250")
        let gate = AppTestGate()
        defer { gate.open() }
        // The first read after the change is the one that ends renaming.
        probe.blockNextTreeRead(with: gate)
        for letter in "A250\r" { try app.pressAnywhere(String(letter)) }
        await waitUntil { model.keywordList.rows.first?.name == "A250" }
        await app.settle()
        #expect(model.keywordList.renamedID == id)
        gate.open()
        await model.newestChange?.value
        await app.settle()
        #expect(app.isInKeywordList && model.keywordList.highlighted == id)
        #expect(model.spokenText?.text == "Renamed “K250” to “A250”. A250, Not added, 1 of 302")
    }

    /// With `Alps`, it also moves up in the list.
    @Test(arguments: ["Italia", "Alps"])
    func iKeepTypingANameWhileTheKeywordAroundItGetsAnother(newName: String) async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        let italy = try model.keywordID("Italy")
        model.startRenamingKeyword(try model.keywordID("Italy > Rome"))
        await waitUntil { app.isInKeywordName }
        try app.pressAnywhere("R")
        let environment = try #require(model.environment)
        _ = try await model.changePhotos(using: environment) { try $0.renameKeyword(italy, to: newName) }
        await model.readKeywordTree()
        await app.settle()
        for letter in "oma\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        #expect(try model.allPaths.sorted() == ["Family", newName, "\(newName) > Roma"].sorted())
    }

    /// The Keyword List with 300 more keywords, and the keyboard in the name of `K250` or of one
    /// inside it. I have scrolled away, so the list has the row only because of the keyboard.
    private func renamingFarDownTheList(
        _ path: String = "K250"
    ) async throws -> (AppModel, KeywordCatalogProbe, HostedApp) {
        let names = (1...300).map { "K\(String(format: "%03d", $0))" }
        let (model, probe) = try makeKeywordModel()
        try model.createKeywords((names + [path]).joined(separator: ", "))
        await model.readKeywordTree()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        model.keywordList.setOpen(true, try model.keywordID("K250"))
        let id = try model.keywordID(path)
        while model.keywordList.highlighted != id { try #require(model.moveInKeywordList(forward: true)) }
        await app.settle()
        model.startRenamingKeyword(id)
        await waitUntil { app.isInKeywordName && model.keywordList.marks != nil }
        await app.settle()
        let list = try app.panelList()
        list.scrollRowToVisible(0)
        await app.settle()
        list.scrollRowToVisible(list.numberOfRows - 1)
        await app.settle()
        try #require(app.isInKeywordName)
        return (model, probe, app)
    }

    /// A keyword far down stays highlighted only while its keys work.
    @Test(arguments: [true, false])
    func aHiddenListHasNoHighlightedKeyword(hidesPanel: Bool) async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        try await app.press(.down)
        try #require(model.keywordList.highlighted != nil)
        if hidesPanel { model.toggleRightPanel() } else { model.expandsKeywordList = false }
        await waitUntil { app.keywordListField == nil }
        await app.settle()
        #expect(model.keywordList.highlighted == nil)
    }

    /// Whether the keyboard would go back to the list or to the photos.
    @Test(arguments: [true, false])
    func aRenameThatFinishesLateLeavesTheKeyboardWhereItIs(isFromList: Bool) async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        if !isFromList { app.window.makeFirstResponder(try app.grid()) }
        model.startRenamingKeyword(try model.keywordID("Italy > Rome"))
        await waitUntil { app.isInKeywordName }
        let gate = AppTestGate()
        defer { gate.open() }
        model.afterEarlierChanges { _ in await gate.wait() }
        for letter in "Roma\r" { try app.pressAnywhere(String(letter)) }
        try app.pressAnywhere("k", .command)
        await waitUntil { app.isInKeywordField }
        for letter in "be" { try app.pressAnywhere(String(letter)) }
        gate.open()
        await model.newestChange?.value
        await app.settle()
        #expect(try model.allPaths.contains("Italy > Roma"))
        #expect(model.keywordList.renamedID == nil && model.keywordList.highlighted == nil)
        #expect(model.spokenText?.text == "Renamed “Rome” to “Roma”")
        try #require(app.isInKeywordField)
        try app.pressAnywhere("a")
        #expect(app.keywordField?.stringValue == "bea")
    }

    /// The new name doesn't fit the text that narrows the list.
    @Test func aRenamedKeywordThatLeavesTheListIsNotHighlighted() async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        for letter in "rom" { try app.pressAnywhere(String(letter)) }
        model.startRenamingKeyword(try model.keywordID("Italy > Rome"))
        await waitUntil { app.isInKeywordName }
        for letter in "Pisa\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        await app.settle()
        #expect(model.keywordList.rows.isEmpty)
        #expect(app.isInKeywordList && model.keywordList.highlighted == nil)
        #expect(model.spokenText?.text == "Renamed “Rome” to “Pisa”")
    }

    @Test func theKeyboardIsBackInTheListIfTheKeywordIsGone() async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        await model.addKeywords("Boats")
        await model.readKeywordTree()
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        model.startRenamingKeyword(try model.keywordID("Boats"))
        await waitUntil { app.isInKeywordName }
        model.takeBack(.undo)
        for letter in "Ships\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        await app.settle()
        #expect(model.keywordError == .keywordNotFound)
        #expect(app.isInKeywordList && model.keywordList.highlighted == nil)
    }
}
#endif
