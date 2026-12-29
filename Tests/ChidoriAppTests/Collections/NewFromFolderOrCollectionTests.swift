// Scenarios: features/collections/new-from-a-folder-or-another.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let forFolder = "New Smart Collection for This Folder…"
private let likeThis = "New One Like This…"

private func contains(_ path: String) throws -> CollectionRule { .pathContains(try #require(PathText(path))) }

@MainActor
private extension AppModel {
    var libraryItems: NSMenu { NSHostingMenu(rootView: LibraryMenuItems(model: self)) }

    /// The sheet that opens after a choice in a menu.
    func openedEditor() async throws -> CollectionEditor {
        await waitUntil { self.collections.editor != nil }
        return try #require(collections.editor)
    }

    func save() async {
        saveEditedCollection()
        await newestChange?.value
    }

    func rules(_ id: Int64) throws -> CollectionRule { try collectionWriter.smartCollection(id: id).rules.root }

    /// The smart collection with this name that isn't one of these.
    func made(_ name: String, besides others: Int64...) throws -> CollectionReference {
        try #require(collections.tree?.collections.first { $0.name?.text == name && !others.contains($0.id) })
    }

    var names: [String] {
        get throws { try collectionWriter.smartCollections().map { CollectionText.name($0.name) }.sorted() }
    }

    /// Shows only this folder in the root folder.
    func showFolder(named name: String) throws -> Int64 {
        let root = try #require(folderRows.first).folder
        let folder = try Folder(
            id: 900, volumeID: root.volumeID, parentID: root.id,
            path: RelativePath("\(root.path.displayPath)/\(name)"), indexState: .notIndexed)
        folderList = FolderList(rows: [
            LibraryFolderRow(folder: root, depth: 0), LibraryFolderRow(folder: folder, depth: 1),
        ])
        return folder.id
    }
}

@MainActor
private extension CollectionEditor {
    var texts: [String] { lines.map { EditorText.spoken($0, isClosed: false, in: context, labels: .colors) } }
}

// MARK: - For a folder

@MainActor
@Test(arguments: [false, true])
func aSmartCollectionForAFolderHasItsPhotos(fromMenuBar: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let trips = try browser.writer.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil).id
    await model.readCollections()
    model.collections.highlighted = .folder(trips)
    let shown = browser.shown
    if fromMenuBar {
        try #require(model.selectedFolderIDs == [browser.trip.id])
        chooseItem(forFolder, in: LibraryMenuItems(model: model))
    } else {
        // Another one than the open folder.
        try model.folderMenu(for: [browser.day.id]).choose(forFolder)
    }
    let folder = fromMenuBar ? browser.trip : browser.day
    let editor = try await model.openedEditor()
    #expect(editor.name == folder.displayName)
    #expect(editor.texts == [
        "All of these fit, 1 rule", "Path contains /\(folder.displayName)/. Rule 1 of 1 in All of",
    ])
    #expect(editor.folderID == trips)
    #expect(editor.collection == nil)
    let service = try #require(model.environment?.smartCollections)
    #expect(try service.tree().collections.isEmpty, "nothing is saved yet")

    await model.save()
    #expect(model.collections.editor == nil)
    #expect(model.collectionRows == ["Trips(\(folder.displayName))"])
    let made = try model.made(folder.displayName)
    let photos = try browser.ids(in: browser.day) + (fromMenuBar ? browser.ids(in: browser.trip) : [])
    #expect(model.collections.highlighted == .folder(trips))
    #expect(browser.shown == shown)
    await model.openCollection(made.id)
    #expect(Set(browser.shown) == Set(photos))
}

/// Its photos are still in the catalog, and it may be back tomorrow.
@MainActor
@Test func aMissingFolderCanHaveOneToo() async throws {
    let model = PreviewFixtures.makeModel(selection: .missingFolder)
    await model.readCollections()
    let id = try #require(model.selectedFolderID)
    let folder = try #require(model.folderList.known([id]).first)
    try #require(folder.isMissing)
    try model.folderMenu(for: [id]).choose(forFolder)
    let editor = try await model.openedEditor()
    #expect(editor.name == folder.displayName)
    #expect(editor.whyNotSaved(in: model.collections.tree) == nil)
    await model.save()
    #expect(try model.rules(model.made(folder.displayName).id) == .all([contains("/\(folder.displayName)/")]))
}

@MainActor
@Test func severalFoldersHaveNoSmartCollectionOfTheirOwn() throws {
    let model = PreviewFixtures.makeModel()
    let folders = model.folderRows.map(\.folder.id)
    let two = Array(folders.dropFirst().prefix(2))
    try #require(two.count == 2)
    let item = try #require(model.folderMenu(for: two).first { $0.title == forFolder })
    #expect(!item.isEnabled)
    #expect(item.help == "Select only one folder.")
    model.selectedFolderIDs = two
    #expect(grayItems(model.libraryItems)[forFolder] == "Select only one folder.")
    model.selectedFolderIDs = []
    #expect(grayItems(model.libraryItems)[forFolder] == "")
    model.selectedFolderIDs = [two[0]]
    #expect(menuTitles(model.libraryItems).contains(forFolder) && grayItems(model.libraryItems)[forFolder] == nil)
}

@MainActor
@Test func theNameOfTheFolderCanBeTaken() async throws {
    let model = PreviewFixtures.makeModel()
    let id = try model.showFolder(named: "Winter")
    let trips = try model.addCollectionFolder("Trips")
    try model.addCollection("winter")
    await model.readCollections()
    try model.folderMenu(for: [id]).choose(forFolder)
    let editor = try await model.openedEditor()
    #expect(editor.name == "Winter")
    #expect(editor.shownNameProblem(in: model.collections.tree) == "There is already a smart collection named “winter”.")
    #expect(editor.whyNotSaved(in: model.collections.tree) == "Choose another name.")
    await model.save()
    #expect(try model.names == ["winter"])
    editor.folderID = trips
    await model.save()
    #expect(model.collectionRows == ["Trips(Winter)", "winter"])
}

@MainActor
@Test(arguments: [
    ("Win\u{200B}ter", "The text for the path has a line break or an invisible character."),
    // 3 bytes each. The limit is 400 for the text with its slashes.
    (String(repeating: "雪", count: 133), "The text for the path is too long."),
    (String(repeating: "雪", count: 132), nil),
])
func aFolderNameThatARuleCannotHaveSaysSo(name: String, problem: String?) async throws {
    let model = PreviewFixtures.makeModel()
    await model.readCollections()
    let id = try model.showFolder(named: name)
    try model.folderMenu(for: [id]).choose(forFolder)
    let editor = try await model.openedEditor()
    #expect(editor.lines.last?.row.content == .rule(DraftRule(.path("/\(name)/"))), "the whole name, so that the user sees it")
    #expect(editor.whyNotSaved(in: model.collections.tree) == problem)
}

// MARK: - Like another one

@MainActor
@Test(arguments: [false, true])
func oneLikeAnotherBeginsWithItsRulesInItsFolder(fromMenuBar: Bool) async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let best = try model.addCollection("Best")
    let rule = CollectionRule.all([
        .folder(1, includesSubfolders: true), .not(.any([try contains("/Italy/"), .noKeyword])), .collection(best),
    ])
    let italy = try model.addCollection("Italy", rule, in: trips)
    await model.readCollections()
    if fromMenuBar {
        model.collections.highlighted = .collection(italy)
        chooseItem(likeThis, in: LibraryMenuItems(model: model))
    } else {
        // A right-click is about its row.
        model.collections.highlighted = .collection(best)
        try model.collectionMenu(for: [.collection(italy)]).choose(likeThis)
    }
    let editor = try await model.openedEditor()
    #expect(editor.name.isEmpty && editor.collection == nil)
    #expect(editor.folderID == trips)
    #expect(editor.texts == [
        "All of these fit, 3 rules", "Folder is in Library and its subfolders. Rule 1 of 3 in All of",
        "None of these fit, 2 rules. Rule 2 of 3 in All of", "Path contains /Italy/. Rule 1 of 2 in None of",
        "Keyword has none. Rule 2 of 2 in None of", "Collection is in Best. Rule 3 of 3 in All of",
    ])
    #expect(editor.whyNotSaved(in: model.collections.tree) == "Enter a name.")
    #expect(editor.context.canOffer(italy), "no loop, because nothing uses the new one")

    editor.name = "Rome"
    editor.setRule(DraftRule(.path("/Rome/")), of: editor.lines[3].id)
    await model.save()
    #expect(model.collectionRows == ["Trips(Italy, Rome)", "Best"])
    #expect(try model.rules(italy) == rule)
    #expect(try model.rules(model.made("Rome").id) == .all([
        .folder(1, includesSubfolders: true), .not(.any([contains("/Rome/"), .noKeyword])), .collection(best),
    ]))
}

@MainActor
@Test func itGoesWhereTheOtherOneIsByThen() async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let work = try model.addCollectionFolder("Work")
    let italy = try model.addCollection("Italy", in: trips)
    await model.readCollections()
    let menu = model.collectionMenu(for: [.collection(italy)])
    model.move(.collection(italy), to: work)
    await model.newestChange?.value
    try #require(model.collectionRows == ["Trips", "Work(Italy)"])
    try menu.choose(likeThis)
    #expect(try await model.openedEditor().folderID == work)
}

@MainActor
@Test func aDeletedKeywordInTheOtherOneHasToBeReplaced() async throws {
    let model = PreviewFixtures.makeModel()
    let rome = try model.keywordID("Italy > Rome")
    let italy = try model.addCollection("Italy", .keyword(rome, includesNested: true))
    await model.readCollections()
    _ = try #require(model.environment).photoKeywords.delete(rome)
    try model.collectionMenu(for: [.collection(italy)]).choose(likeThis)
    let editor = try await model.openedEditor()
    editor.name = "Rome"
    #expect(editor.whyNotSaved(in: model.collections.tree) == "A keyword was deleted. Choose another.")
}

@MainActor
@Test(arguments: [
    ("unreadable", "this version of chidori can't read its name or rules"),
    ("gone", "it is no longer in the catalog"),
])
func oneWhoseRulesCannotBeReadSaysWhy(reason: String, why: String) async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try model.addCollection("Italy")
    await model.readCollections()
    let menu = model.collectionMenu(for: [.collection(italy)])
    if reason == "gone" {
        try model.collectionWriter.deleteSmartCollection(italy)
    } else {
        model.environment?.smartCollections = SmartCollections(
            catalog: UnreadableRules(base: try model.collectionWriter), writer: try model.collectionWriter)
    }
    try menu.choose(likeThis)
    await waitUntil { model.collections.error != nil || model.collections.isAsking }
    #expect(model.collections.error?.userMessage
        == "chidori can't start a smart collection like “Italy”, because \(why).")
    #expect(model.collections.toReplaceRules == nil, "its rules are none of this")
    #expect(model.collections.editor == nil)
}

@MainActor
@Test func aCollectionFolderHasNoneLikeIt() async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let italy = try model.addCollection("Italy")
    await model.readCollections()
    #expect(!model.collectionMenu(for: [.folder(trips)]).map(\.title).contains(likeThis))
    model.collections.highlighted = .folder(trips)
    #expect(grayItems(model.libraryItems)[likeThis] != nil)
    model.collections.highlighted = .collection(italy)
    #expect(menuTitles(model.libraryItems).contains(likeThis) && grayItems(model.libraryItems)[likeThis] == nil)
}

// MARK: - Canceling, and the keyboard

@MainActor
@Test(arguments: [forFolder, likeThis])
func cancelingANewOneLeavesNothingBehind(title: String) async throws {
    let model = PreviewFixtures.makeModel()
    let folder = try model.showFolder(named: "Winter")
    let italy = try model.addCollection("Italy", contains("/Italy/"))
    await model.readCollections()
    for changes in [false, true] {
        try (model.folderMenu(for: [folder]) + model.collectionMenu(for: [.collection(italy)])).choose(title)
        let editor = try await model.openedEditor()
        if changes { editor.name += "2" }
        model.cancelEditing(editor)
        #expect(editor.isAskingToDiscard == changes, "only what the user did himself can be lost")
        if changes { model.closeEditor(editor) }
        #expect(model.collections.editor == nil)
        #expect(try model.names == ["Italy"])
        #expect(try model.rules(italy) == contains("/Italy/"))
    }
}

@MainActor
private extension HostedApp {
    /// Through the window, because SwiftUI looks at a key there before the text does.
    func tab(in sheet: NSWindow, withCapsLock: Bool = false) async throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: withCapsLock ? .capsLock : [], timestamp: 0,
            windowNumber: sheet.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        sheet.sendEvent(event)
        await settle()
    }

    /// The label of what has the keyboard.
    func focused(in sheet: NSWindow) -> String? {
        ((sheet.firstResponder as? NSText)?.delegate as? NSView ?? sheet.firstResponder as? NSView)?.accessibilityLabel()
    }
}

extension WindowTests {
    /// - Parameter goesToPath: Whether Tab goes to a text, and not to the next control, the place.
    @Test(arguments: [
        (forFolder, true, true), (likeThis, true, true), (likeThis, false, false), ("Edit Rules…", true, false),
    ])
    func tabGoesFromTheNameToTheFirstPath(title: String, hasPath: Bool, goesToPath: Bool) async throws {
        let model = PreviewFixtures.makeModel()
        let folder = try model.showFolder(named: "Winter")
        // So that the menu for the place is between the two.
        let trips = try model.addCollectionFolder("Trips")
        let rules: [CollectionRule] = try hasPath
            ? [.label(.red), .any([contains("/Winter/"), .label(.blue)]), contains("/Italy/")] : [.label(.red)]
        let italy = try model.addCollection("Italy", .all(rules), in: trips)
        await model.readCollections()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try (model.folderMenu(for: [folder]) + model.collectionMenu(for: [.collection(italy)])).choose(title)
        let editor = try await model.openedEditor()
        app.window.openForSheets()
        await waitUntil {
            app.window.attachedSheet.map { app.views(RuleListView.self, in: $0.contentView).count == 1 } == true
        }
        await app.settle()
        let sheet = try #require(app.window.attachedSheet)
        try #require(sheet.firstResponder is NSText, "the name")

        // Caps Lock makes no difference.
        try await app.tab(in: sheet, withCapsLock: title == likeThis)
        guard goesToPath else {
            #expect(app.focused(in: sheet) == "In")
            return
        }
        #expect(app.focused(in: sheet) == "Text in the path")
        let text = try #require(sheet.firstResponder as? NSText)
        #expect(text.string == "/Winter/")
        #expect(text.selectedRange == NSRange(location: 0, length: 8), "typing replaces it")
        let row = try #require(editor.lines.first { $0.row.content == .rule(DraftRule(.path("/Winter/"))) })
        #expect(editor.selectedRow == row.id, "Escape goes back to this rule")
        for letter in "/Rome/" { try app.pressAnywhere(String(letter), in: sheet) }
        await app.settle()
        #expect(editor.draft[row.id]?.content == .rule(DraftRule(.path("/Rome/"))))
    }
}

/// As if a newer version of chidori had written the rules.
private struct UnreadableRules: SmartCollectionCatalog {
    let base: any SmartCollectionCatalog

    func collectionTree() throws -> CollectionTree { try base.collectionTree() }
    func smartCollections() throws -> [CollectionReference] { try base.smartCollections() }
    func collectionUses() throws -> CollectionUses { try base.collectionUses() }
    func smartCollection(id: Int64) throws -> SmartCollection {
        throw CatalogError.unreadableSmartCollection(try base.collectionTree().collection(id: id))
    }
    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] { try await base.itemIDs(inSmartCollection: id) }
    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        try await base.matchCount(of: rules, editing: id)
    }
}
#endif
