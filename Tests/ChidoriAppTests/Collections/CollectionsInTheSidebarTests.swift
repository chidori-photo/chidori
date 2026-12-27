// Scenarios: features/collections/collections-in-the-sidebar.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Collections that can't be read until the test says so.
private final class UnreadableCollections: SmartCollectionCatalog, @unchecked Sendable {
    private let lock = NSLock()
    private var isRead = false

    func repair() { lock.withLock { isRead = true } }

    func collectionTree() throws -> CollectionTree {
        guard lock.withLock({ isRead }) else { throw CatalogError.storageFailure }
        return try CollectionTree(
            folders: [], collections: [CollectionReference(id: 1, name: CollectionName("Italy"))])
    }

    func smartCollections() throws -> [CollectionReference] { try collectionTree().collections }
    func collectionUses() throws -> CollectionUses { throw CatalogError.storageFailure }
    func smartCollection(id: Int64) throws -> SmartCollection { throw CatalogError.storageFailure }
    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] { throw CatalogError.storageFailure }
    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        throw CatalogError.storageFailure
    }
}

/// The first read of the collections finds none, and is held up until the test opens the gate.
private final class SlowFirstRead: SmartCollectionCatalog, @unchecked Sendable {
    let gate = ReadGate()
    private let base: any SmartCollectionCatalog
    private let lock = NSLock()
    private var isFirst = true

    init(_ base: any SmartCollectionCatalog) { self.base = base }

    func collectionTree() throws -> CollectionTree {
        let tree = try base.collectionTree()
        let waits = lock.withLock {
            defer { isFirst = false }
            return isFirst
        }
        if waits { gate.pass() }
        return tree
    }

    func smartCollections() throws -> [CollectionReference] { try base.smartCollections() }
    func collectionUses() throws -> CollectionUses { try base.collectionUses() }
    func smartCollection(id: Int64) throws -> SmartCollection { try base.smartCollection(id: id) }
    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] { try await base.itemIDs(inSmartCollection: id) }
    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        try await base.matchCount(of: rules, editing: id)
    }
}

@MainActor
private extension AppModel {
    var catalog: any CatalogWriter & SmartCollectionCatalog {
        get throws { try #require(environment?.catalogStore as? any CatalogWriter & SmartCollectionCatalog) }
    }

    /// Saves one that the sidebar doesn't know yet.
    @discardableResult
    func create(_ name: String, _ rule: CollectionRule = .label(.red), in folder: CollectionFolder? = nil) throws -> Int64 {
        try catalog.createSmartCollection(
            named: CollectionName(name), rules: RuleTree(rule), inFolder: folder?.id).id
    }

    /// Asks for the name of the filter and enters this one.
    func saveFilter(as name: String) async throws {
        askToSaveFilter()
        saveFilter(try #require(collections.filterToSave), as: name)
        await newestChange?.value
    }

    /// Asks before deleting, and agrees.
    func deleteCollection(_ id: Int64) async throws {
        askToDelete(try #require(collections.collection(id)))
        let asked = try #require(collections.toDelete)
        collections.toDelete = nil
        delete(asked)
        await newestChange?.value
    }

    /// The window reads them itself when it opens. If that can't work, the test ends here and
    /// doesn't wait for it.
    func requireReadableCollections() async throws {
        await readCollections()
        try #require(collections.tree != nil)
        collections.tree = nil
    }

    var savedNames: [String] {
        get throws { try catalog.smartCollections().map { CollectionText.name($0.name) } }
    }

    /// The rows of the sidebar with what is in them, such as `Trips(Italy)`.
    var rows: [String] {
        func text(_ node: OutlineNodeSnapshot<CollectionRowID>) -> String {
            node.title + (node.children.isEmpty ? "" : "(\(node.children.map(text).joined(separator: ", ")))")
        }
        return collections.nodes.map(text)
    }
}

/// Presses the item of a menu. What `NSMenu.performActionForItem` calls does nothing now and
/// then in a menu that isn't open.
@MainActor
private func choose(_ title: String, in items: some View) {
    let window = OffscreenWindow(items)
    defer { window.close() }
    #expect(window.pressButton(title), "\(title)")
}

// MARK: - Saving the filter

@MainActor
@Test func theFilterBecomesASmartCollectionAndTheViewStays() async throws {
    let model = PreviewFixtures.makeModel()
    await model.readCollections()
    let rome = try model.keywordID("Italy > Rome")
    await model.loadFilterKeywords()
    await model.filter(keywords: [rome], labels: [.red, nil])
    let shown = try #require(model.folderContents?.snapshot)
    let (selection, revision) = (model.selection, model.folderSnapshotRevision)

    model.askToSaveFilter()
    let text = try #require(model.collections.filterToSave).text
    #expect(text == "The photos in “Photos” that fit the filter: Italy > Rome, No label or Red.")
    #expect(try model.savedNames == [])
    try await model.saveFilter(as: " To  Print ")

    #expect(model.collections.filterToSave == nil)
    #expect(model.rows == ["To Print"])
    let saved = try #require(model.collections.highlightedCollection)
    #expect(saved.name?.text == "To Print")
    #expect(model.spokenText?.text == "Saved the smart collection “To Print”")
    #expect(try model.catalog.smartCollection(id: saved.id).rules.root == .all([
        .folder(#require(shown.population.source.folderID), includesSubfolders: false),
        .keyword(rome, includesNested: true),
        .any([.label(nil), .label(.red)]),
    ]))
    #expect(model.folderContents?.snapshot == shown)
    #expect(model.filtering.chosen == MediaFilter(keywordIDs: [rome], labels: [.red, nil]))
    #expect((model.selection, model.folderSnapshotRevision) == (selection, revision))
}

@MainActor
@Test func theSavedFilterCountsSubfoldersIfTheyAreShown() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    let model = browser.model
    await model.setShowsSubfolders(true)
    await waitUntil { model.folderContents?.snapshot.population.includesSubfolders == true }
    await model.filter(labels: [nil])
    model.askToSaveFilter()
    let filter = try #require(model.collections.filterToSave)
    let folder = try #require(model.openFolder)
    #expect(filter.text == "The photos in “\(folder.displayName)” and its subfolders that fit the filter: No label.")
    #expect(filter.rules.root == .all([.folder(folder.id, includesSubfolders: true), .any([.label(nil)])]))
}

/// A smart collection without the rating would show photos that the filter hid.
@MainActor
@Test func theSavedFilterKeepsTheRating() async throws {
    let (model, _) = try makeKeywordModel()
    try model.seed(["beach.jpg": .rejected, "forest.jpg": .stars(.four), "harbor.jpg": .stars(.two)])
    await model.filter(rating: .atLeast(.three))
    model.askToSaveFilter()
    let text = try #require(model.collections.filterToSave).text
    #expect(text == "The photos in “Photos” that fit the filter: 3 stars or more.")
    try await model.saveFilter(as: "Best")
    let catalog = try #require(model.environment?.catalogStore as? any SmartCollectionCatalog)
    let saved = try #require(catalog.smartCollections().first { $0.name?.text == "Best" })
    let ids = try await catalog.itemIDs(inSmartCollection: saved.id)
    #expect(ids == [try model.itemID("forest.jpg")])
}

/// Also nothing else than the filter that was on when the user asked is saved.
@MainActor
@Test func onlyAFilterCanBeSaved() async throws {
    let model = PreviewFixtures.makeModel()
    let title = "Save Filter as Smart Collection…"
    // A new one each time, because it catches up with the model only later.
    func menu() -> NSMenu { NSHostingMenu(rootView: FilterMenuItems(model: model)) }
    #expect(grayItems(menu())[title] != nil)
    model.askToSaveFilter()
    #expect(model.collections.filterToSave == nil)

    await model.filter(labels: [.red])
    #expect(grayItems(menu())[title] == nil)
    choose(title, in: FilterMenuItems(model: model))
    let asked = try #require(model.collections.filterToSave)
    model.clearFilter()
    #expect(grayItems(menu())[title] != nil)
    model.saveFilter(asked, as: "Red")
    await model.newestChange?.value
    let id = try #require(model.collections.highlightedCollection).id
    #expect(try model.catalog.smartCollection(id: id).rules == asked.rules)
}

@MainActor
@Test func aNameThatCantBeUsedSaysWhy() async throws {
    let model = PreviewFixtures.makeModel()
    try model.create("Italy")
    let trips = try model.catalog.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil)
    try model.create("Winter", in: trips)
    await model.readCollections()
    let cases = [
        ("ITALY", "There is already a smart collection named “Italy”."),
        ("trips", "There is already a collection folder named “Trips”."),
        (" ", "Enter a name."),
        // In another place.
        ("Winter", nil),
    ]
    for (name, problem) in cases {
        #expect(CollectionText.problem(withName: name, in: model.collections.tree) == problem, "\(name)")
    }

    await model.filter(labels: [.red])
    model.askToSaveFilter()
    let sheet = OffscreenWindow(SaveFilterView(model: model, filter: try #require(model.collections.filterToSave)))
    defer { sheet.close() }
    #expect(sheet.isButtonEnabled("Save") == false, "without a name")
    #expect(sheet.spokenNames(.staticText).contains(
        "The photos in “Photos” that fit the filter: Red. It will be at the top level."))
    #expect(sheet.press(.escape))
    #expect(model.collections.filterToSave == nil)
    #expect(try model.savedNames.count == 2)
}

/// The window can't warn if it doesn't know the other one yet.
@MainActor
@Test func aNameThatIsTakenMeanwhileSaysWhy() async throws {
    let model = PreviewFixtures.makeModel()
    await model.readCollections()
    try model.create("Italy")
    await model.filter(labels: [.red])
    try await model.saveFilter(as: "Italy")
    #expect(model.collections.error?.userMessage
        == "The filter wasn't saved. There is already a smart collection named “Italy”.")
    #expect(try model.savedNames == ["Italy"])
}

@MainActor
@Test func anOlderListNeverReplacesANewerOne() async throws {
    let model = PreviewFixtures.makeModel()
    let catalog = SlowFirstRead(try model.catalog)
    defer { catalog.gate.release() }
    model.environment?.smartCollections = SmartCollections(catalog: catalog, writer: try model.catalog)
    let older = Task { await model.readCollections() }
    await waitUntil { catalog.gate.didEnter }
    try model.create("Italy")
    await model.readCollections()
    try #require(model.rows == ["Italy"])
    catalog.gate.release()
    await older.value
    #expect(model.rows == ["Italy"])
}

@MainActor
@Test func aFilterWhoseKeywordIsGoneIsntSaved() async throws {
    let model = PreviewFixtures.makeModel()
    await model.readCollections()
    let rome = try model.keywordID("Italy > Rome")
    await model.filter(keywords: [rome])
    model.askToSaveFilter()
    let filter = try #require(model.collections.filterToSave)
    _ = try #require(model.environment).photoKeywords.delete(rome)
    model.saveFilter(filter, as: "Rome")
    await model.newestChange?.value
    let message = "The smart collection “Rome” wasn't saved, because a keyword or the folder of the filter is gone."
    #expect(model.collections.error?.userMessage == message)
    #expect(model.spokenText?.text == "Problem: \(message)")
    #expect(model.rows == [])
}

@MainActor
@Test(arguments: [false, true])
func quittingWaitsForASmartCollection(isRefused: Bool) async throws {
    let model = PreviewFixtures.makeModel()
    await model.filter(labels: [.red])
    model.askToSaveFilter()
    let filter = try #require(model.collections.filterToSave)
    if isRefused { try model.create("red") }
    model.saveFilter(filter, as: "Red")
    var answers: [Bool] = []
    #expect(!model.canQuit { answers.append($0) })
    #expect(try model.savedNames == (isRefused ? ["red"] : []))
    await waitUntil { !answers.isEmpty }
    // If it isn't saved, the window has to say so.
    #expect(answers == [!isRefused])
    #expect(try model.savedNames == [isRefused ? "red" : "Red"])
}

// MARK: - The list

@MainActor
@Test func theRowsAreInTheOrderOfTheirNamesInsideTheirFolders() async throws {
    let model = PreviewFixtures.makeModel()
    #expect(!model.collections.isShown)
    let catalog = try model.catalog
    let trips = try catalog.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil)
    let europe = try catalog.createCollectionFolder(named: CollectionName("Europe"), inFolder: trips.id)
    _ = try catalog.createCollectionFolder(named: CollectionName("archive"), inFolder: nil)
    for (name, folder) in [("Year 10", nil), ("Year 9", nil), ("Asia", trips), ("Italy", europe), ("Best", nil)] {
        try model.create(name, in: folder)
    }
    await model.readCollections()
    #expect(model.rows == ["archive", "Trips(Europe(Italy), Asia)", "Best", "Year 9", "Year 10"])
    #expect(model.collections.isShown)

    model.collections.tree = try CollectionTree(
        folders: [CollectionFolder(id: 1, parentID: nil, name: nil)],
        collections: [CollectionReference(id: 1, folderID: 1, name: nil)])
    #expect(model.rows == ["Unreadable name(Unreadable name)"])
}

@MainActor
@Test func theHeadingRemembersThatTheListIsHidden() async throws {
    let suite = "collections-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let environment = try PreviewFixtures.makeEnvironment()
    func open() throws -> AppModel { try PreviewFixtures.makeModel(using: environment, loupeDefaults: defaults) }
    let model = try open()
    #expect(model.expandsCollections)
    model.expandsCollections = false
    let next = try open()
    #expect(!next.expandsCollections)
    await next.filter(labels: [.red])
    try await next.saveFilter(as: "Red")
    #expect(next.expandsCollections)
    #expect(try open().expandsCollections)
}

// MARK: - Deleting

@MainActor
@Test func aSmartCollectionIsDeletedOnlyAfterAQuestion() async throws {
    let model = PreviewFixtures.makeModel()
    let id = try model.create("Italy")
    try model.create("Best")
    await model.readCollections()
    let shown = model.folderContents?.snapshot
    func library() -> NSMenu { NSHostingMenu(rootView: LibraryMenuItems(model: model)) }
    let title = "Delete Smart Collection…"
    #expect(grayItems(library())[title] != nil, "none is highlighted")
    model.collections.highlighted = .collection(id)
    #expect(grayItems(library())[title] == nil)
    choose(title, in: LibraryMenuItems(model: model))
    #expect(model.collections.toDelete?.id == id)
    model.collections.toDelete = nil
    #expect(model.rows == ["Best", "Italy"])

    let menu = model.collectionMenu(for: [.collection(id)])
    #expect(menu.map(\.title) == ["New Smart Collection…", "New Collection Folder…", "Edit Rules…", "Rename…", "Duplicate",
        "Move to", "Delete…"])
    menu.last?.action()
    #expect(model.collections.toDelete?.id == id)
    #expect(try model.savedNames == ["Italy", "Best"])
    try await model.deleteCollection(id)
    #expect(try model.savedNames == ["Best"])
    #expect(model.rows == ["Best"])
    #expect(model.collections.highlighted == nil)
    #expect(model.spokenText?.text == "Deleted the smart collection “Italy”")
    #expect(model.folderContents?.snapshot == shown)
}

@MainActor
@Test func aSmartCollectionThatOthersUseStays() async throws {
    let model = PreviewFixtures.makeModel()
    let printed = try model.create("Already printed")
    let users = try ["Italy", "France"].map { try model.create($0, .not(.collection(printed))) }
    await model.readCollections()
    try await model.deleteCollection(printed)
    let start = "The smart collection “Already printed” wasn't deleted, because the rules of "
    #expect(model.collections.error?.userMessage == start + "“Italy” and “France” name it.")
    #expect(model.rows == ["Already printed", "France", "Italy"])
    // The message goes away once the user goes on.
    model.askToDelete(try #require(model.collections.collection(users[0])))
    #expect(model.collections.error == nil)
}

// MARK: - In the window

private extension HostedApp {
    func collectionList() -> NSOutlineView? {
        views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" }
    }

    func frame(_ list: NSOutlineView) throws -> NSRect {
        let view = try #require(list.enclosingScrollView)
        return view.convert(view.bounds, to: nil)
    }
}

extension WindowTests {
    @Test func theSidebarHasTheSmartCollectionsBelowTheFolderTree() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        try await model.requireReadableCollections()
        let app = await HostedApp(model)
        defer { app.close() }
        await waitUntil { model.collections.tree != nil }
        await app.settle()
        let list = try #require(app.collectionList())
        let read = ExposedElement.rows(of: list).map { row in
            row.all.filter { !["AXRow", "AXDisclosureTriangle"].contains($0.role) }.map(\.text)
        }
        #expect(read == [
            ["Trips, Collection folder"], ["Italy, Smart collection"], ["To Print, Smart collection"],
        ])
        let (tree, frame) = (try app.frame(app.folderTree()), try app.frame(list))
        #expect(frame.maxY < tree.minY + 1, "\(frame) \(tree)")
        #expect(abs(frame.minY) < 1, "at the lower edge of the window")
        #expect(list.numberOfRows == 3)
        #expect(frame.height >= list.rect(ofRow: 2).maxY, "all rows have room")
        #expect(frame.height < list.rect(ofRow: 2).maxY + 30, "the folders have the rest")
        // The folder tree still goes on under the window's toolbar.
        #expect(tree.maxY > app.window.contentLayoutRect.maxY)
    }

    @Test func oneSmartCollectionIsHighlightedAtATime() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model)
        defer { app.close() }
        let list = try #require(app.collectionList())
        #expect(!list.allowsMultipleSelection)
        app.window.makeFirstResponder(list)
        list.selectRowIndexes([1], byExtendingSelection: false)
        await app.settle()
        #expect(model.collections.highlightedCollection?.name?.text == "Italy")
        try await app.press(.down)
        #expect(model.collections.highlightedCollection?.name?.text == "To Print")
        #expect(list.selectedRowIndexes == [2])
    }

    @Test func theWindowAsksAndSaysWhatDidntWork() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model)
        defer { app.close() }
        let list = try #require(app.collectionList())
        let row = list.convert(list.rect(ofRow: 1), to: nil)
        let menu = try #require(try app.menu(onRightClickAt: NSPoint(x: row.midX, y: row.midY)))
        // AppKit asks for the items right before the menu opens.
        try #require(menu.delegate).menuNeedsUpdate?(menu)
        #expect(menuTitles(menu) == [
            "New Smart Collection…", "New Collection Folder…", "-", "Edit Rules…", "Rename…", "Duplicate", "Move to",
            "-", "Delete…",
        ])
        try app.choose("Delete…", in: menu)
        #expect(model.collections.toDelete?.name?.text == "Italy")
        #expect(model.collections.highlighted == nil, "a right-click highlights nothing")
        await waitUntil { app.window.attachedSheet != nil }
        model.collections.toDelete = nil
        await waitUntil { app.window.attachedSheet == nil }

        await model.filter(labels: [.red])
        model.askToSaveFilter()
        try #require(model.collections.filterToSave != nil)
        await waitUntil { app.window.attachedSheet != nil }
        model.collections.filterToSave = nil
        await waitUntil { app.window.attachedSheet == nil }

        model.collections.error = .notDeleted(name: "Italy")
        await app.settle()
        #expect(try app.buttons()["Dismiss Smart Collection Message"] != nil)
    }

    @Test func manySmartCollectionsLeaveRoomForTheFolders() async throws {
        let model = PreviewFixtures.makeModel()
        for number in 1...60 { try model.create("Collection \(number)") }
        try await model.requireReadableCollections()
        let app = await HostedApp(model)
        defer { app.close() }
        await waitUntil { model.collections.nodes.count == 60 }
        await app.settle()
        let list = try app.frame(#require(app.collectionList()))
        let height = app.window.contentLayoutRect.height
        #expect(list.height < height * 0.4)
        #expect(list.height > height * 0.3)
        let tree = try app.frame(app.folderTree())
        #expect(tree.height > height * 0.6 - 1)
    }

    @Test func theFirstSmartCollectionComesIntoTheListAndTheFolderTreeStaysAsItWas() async throws {
        let model = PreviewFixtures.makeModel()
        try await model.requireReadableCollections()
        let app = await HostedApp(model)
        defer { app.close() }
        await waitUntil { model.collections.tree != nil }
        await app.settle()
        let tree = try app.folderTree()
        #expect(app.collectionList()?.numberOfRows == 0)
        tree.collapseItem(tree.item(atRow: 0))
        await app.settle()
        try #require(tree.numberOfRows == 1)
        await model.filter(labels: [.red])
        try await model.saveFilter(as: "Red")
        await app.settle()
        #expect(try app.folderTree() === tree)
        #expect(tree.numberOfRows == 1)
        #expect(app.collectionList()?.selectedRowIndexes == [0])

        try await model.deleteCollection(try #require(model.collections.highlightedCollection).id)
        await app.settle()
        #expect(app.collectionList()?.numberOfRows == 0)
    }

    @Test func theHeadingHidesTheList() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let window = OffscreenWindow(LibrarySidebar(model: model), width: 260, height: 500)
        defer { window.close() }
        try #require(window.pressButton("Hide Collections"))
        #expect(!model.expandsCollections)
        await waitUntil { window.pressButton("Show Collections") }
        #expect(model.expandsCollections)
    }

    @Test func theSidebarSaysThatTheSmartCollectionsCantBeRead() async throws {
        let model = PreviewFixtures.makeModel()
        let catalog = UnreadableCollections()
        model.environment?.smartCollections = SmartCollections(catalog: catalog, writer: try model.catalog)
        await model.readCollections()
        try #require(model.collections.couldNotRead)
        model.collections.couldNotRead = false
        let window = OffscreenWindow(LibrarySidebar(model: model), width: 260, height: 500)
        defer { window.close() }
        await waitUntil { window.spokenNames(.staticText).contains("Couldn't read your smart collections.") }
        catalog.repair()
        #expect(window.pressButton("Try Again to Read the Smart Collections"))
        await waitUntil { model.rows == ["Italy"] }
        #expect(!model.collections.couldNotRead)
    }
}
#endif
