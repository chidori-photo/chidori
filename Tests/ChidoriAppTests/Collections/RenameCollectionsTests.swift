// Scenarios: features/collections/rename-smart-collections.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private extension AppModel {
    /// Types this into the sheet for a name and saves it.
    func rename(_ row: CollectionRowID, to typed: String) async throws {
        askToRename(try #require(collections.entry(row)))
        saveName(typed, for: try #require(collections.naming))
        await newestChange?.value
    }
}

@MainActor
@Test(arguments: [false, true])
func somethingInTheListGetsAnotherName(isFolder: Bool) async throws {
    let model = PreviewFixtures.makeModel()
    let row: CollectionRowID = isFolder
        ? .folder(try model.addCollectionFolder("Italy")) : .collection(try model.addCollection("Italy"))
    for name in ["France", "Spain"] {
        if isFolder { try model.addCollectionFolder(name) } else { try model.addCollection(name) }
    }
    await model.readCollections()
    let (shown, revision) = (model.folderContents?.snapshot, model.folderSnapshotRevision)
    func library() -> NSMenu { NSHostingMenu(rootView: LibraryMenuItems(model: model)) }
    #expect(grayItems(library())["Rename Smart Collection…"] != nil, "none is highlighted")
    model.collections.highlighted = row
    let title = isFolder ? "Rename Collection Folder…" : "Rename Smart Collection…"
    #expect(menuTitles(library()).contains(title) && grayItems(library())[title] == nil)
    chooseItem(title, in: LibraryMenuItems(model: model))
    #expect(try #require(model.collections.naming).nameBefore == "Italy")
    #expect(grayItems(library())[title] != nil, "one at a time")
    model.collections.naming = nil

    model.collections.highlighted = nil
    try model.collectionMenu(for: [row]).choose("Rename…")
    let naming = try #require(model.collections.naming)
    let sheet = OffscreenWindow(CollectionNameView(model: model, naming: naming))
    defer { sheet.close() }
    #expect(sheet.spokenNames(.init(rawValue: "AXHeading")) == [String(title.dropLast())])
    #expect(sheet.isButtonEnabled("Save") == true)
    model.saveName(" Rome ", for: naming)
    await model.newestChange?.value
    #expect(model.collections.naming == nil)
    #expect(model.collectionRows == ["France", "Rome", "Spain"])
    #expect(model.collections.highlighted == row)
    #expect(model.spokenText?.text == "Renamed “Italy” to “Rome”")
    #expect(model.folderContents?.snapshot == shown && model.folderSnapshotRevision == revision)
    if case .collection(let id) = row {
        #expect(try model.collectionWriter.smartCollection(id: id).rules.root == .label(.red))
    }
}

@MainActor
@Test(arguments: [false, true])
func theOpenOneStaysOpenWithItsPhotosWhenItIsRenamed(isFolder: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .random)
    defer { browser.remove() }
    let model = browser.model
    let trips = try browser.writer.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil).id
    let id = try await browser.create("Photos", .kind(.photo), in: trips)
    await model.openCollection(id)
    try browser.requireOpen("Photos")
    let (shown, revision) = (browser.shown, model.folderSnapshotRevision)
    model.selectItem(shown[3])
    let changes = browser.comparison.changeCount
    try await model.rename(isFolder ? .folder(trips) : .collection(id), to: "Rome")
    #expect(model.openName == (isFolder ? "Photos" : "Rome"))
    #expect(model.openContents != nil && model.selectedSource == .collection(id))
    #expect(browser.shown == shown && model.selectedItemID == shown[3])
    #expect(model.folderSnapshotRevision == revision, "the photos aren't read again")
    #expect(browser.comparison.changeCount == changes, "nor compared")
    let open = try #require(model.collections.collection(id))
    #expect(model.collections.path(of: open) == (isFolder ? "Rome/Photos" : "Trips/Rome"))
}

@MainActor
@Test func anotherNameThatIsTakenIsRefusedWithTheReason() async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let italy = try model.addCollection("Italy")
    try model.addCollection("Best", in: trips)
    await model.readCollections()
    let (row, tree) = (CollectionRowID.collection(italy), model.collections.tree)
    model.askToRename(try #require(model.collections.entry(row)))
    let naming = try #require(model.collections.naming)
    #expect(naming.problem(with: "TRIPS", in: tree) == "There is already a collection folder named “Trips”.")
    #expect(naming.problem(with: "ITALY", in: tree) == nil, "its own name")
    #expect(naming.problem(with: "Best", in: tree) == nil, "in another folder")

    // The window doesn't know this one yet.
    try model.addCollection("Rome")
    model.saveName("rome", for: naming)
    await model.newestChange?.value
    #expect(model.collections.naming === naming)
    #expect(naming.failure(of: "rome") == "There is already a smart collection named “Rome”.")
    #expect(model.collectionRows == ["Trips(Best)", "Italy", "Rome"])
    model.saveName("ITALY", for: naming)
    await model.newestChange?.value
    #expect(model.collections.naming == nil)
    #expect(model.collectionRows == ["Trips(Best)", "ITALY", "Rome"])
}

@MainActor
@Test func whatIsGoneCannotBeRenamed() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try model.addCollection("Italy")
    await model.readCollections()
    model.askToRename(try #require(model.collections.entry(.collection(italy))))
    let naming = try #require(model.collections.naming)
    try model.collectionWriter.deleteSmartCollection(italy)
    model.saveName("Rome", for: naming)
    await model.newestChange?.value
    #expect(model.collections.naming === naming && naming.failure(of: "Rome") == "It was deleted.")
    #expect(model.collectionRows == [])
}

@MainActor
@Test func theSameNameChangesNothing() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try model.addCollection("Italy")
    await model.readCollections()
    try await model.rename(.collection(italy), to: "Italy ")
    #expect(model.collections.naming == nil)
    #expect(model.spokenText == nil)
}

/// It couldn't be opened, and the list still says so.
@MainActor
@Test func aNewNameRepairsOneThatCannotBeRead() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try model.addCollection("Italy")
    await model.readCollections()
    let tree = try #require(model.collections.tree)
    model.collections.tree = try CollectionTree(
        folders: tree.folders, collections: [CollectionReference(id: italy, name: nil)])
    model.collections.unopenable = [italy]
    model.askToRename(try #require(model.collections.entry(.collection(italy))))
    let naming = try #require(model.collections.naming)
    #expect(naming.nameBefore == "")
    model.saveName("Rome", for: naming)
    await model.newestChange?.value
    #expect(model.collectionRows == ["Rome"])
    #expect(model.collections.unopenable.isEmpty)
    #expect(model.spokenText?.text == "Renamed “Unreadable name” to “Rome”")
}

extension WindowTests {
    @Test func theRenamedOneStaysInView() async throws {
        let model = PreviewFixtures.makeModel()
        for number in 10...70 { try model.addCollection("Collection \(number)") }
        await model.readCollections()
        let app = await HostedApp(model)
        defer { app.close() }
        let list = try #require(app.views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" })
        let row = CollectionRowID.collection(try #require(model.collections.tree?.collections.first).id)
        model.collections.highlighted = row
        await app.settle()
        try #require(list.selectedRow == 0 && list.rows(in: list.visibleRect).contains(0))
        try await model.rename(row, to: "Zebras")
        await app.settle()
        #expect(list.selectedRow == 60)
        #expect(list.rows(in: list.visibleRect).contains(60))
        // Once. Then the user can scroll away.
        list.scrollRowToVisible(0)
        model.collections.unopenable = [1]
        await app.settle()
        #expect(list.rows(in: list.visibleRect).contains(0))
    }

    /// Showing it then makes a new list, which has no height yet.
    @Test func theRenamedOneIsInViewAlsoIfTheListWasHidden() async throws {
        let model = PreviewFixtures.makeModel()
        for number in 1...170 { try model.addCollection("Collection \(1_000 + number)") }
        await model.readCollections()
        let app = await HostedApp(model)
        defer { app.close() }
        let row = CollectionRowID.collection(try #require(model.collections.tree?.collections[159]).id)
        model.collections.highlighted = row
        await app.settle()
        model.sidebar.showsCollections = false
        await app.settle()
        try await model.rename(row, to: "Collection 1160 again")
        await app.settle()
        try #require(model.sidebar.showsCollections)
        let list = try #require(app.views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" })
        #expect(list.selectedRow == 159)
        #expect(list.visibleRect.contains(list.rect(ofRow: 159)))
    }
}
#endif
