// Scenarios: features/collections/collection-counts.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Photos has a.jpg, b.jpg and c.jpg, and Other o.jpg. a.jpg, b.jpg and o.jpg are red.
///
/// "Red" and "Blue" are about these labels, "Not Red" uses "Red", and "Photos" is about the kind.
@MainActor
private struct Numbered {
    let library: CountedLibrary
    let ids: [String: Int64]

    var model: AppModel { library.model }
    var probe: PhotoCountProbe { library.collectionProbe }

    init() async throws {
        library = try await CountedLibrary()
        let model = library.model
        await model.start()
        let writer = try model.collectionWriter
        let items = try model.folderRows.flatMap { try writer.mediaItems(in: $0.folder.id, of: model) }
        _ = try writer.setMediaItemColorLabels(items.filter { $0.displayName != "c.jpg" }, label: .red)
        let trips = try model.addCollectionFolder("Trips")
        let red = try model.addCollection("Red", .label(.red), in: trips)
        ids = [
            "Red": red, "Blue": try model.addCollection("Blue", .label(.blue)),
            "Not Red": try model.addCollection("Not Red", .not(.collection(red))),
            "Photos": try model.addCollection("Photos", .kind(.photo)),
        ]
        await model.readCollections()
        await model.refreshLibrary()
        await library.finishCounting()
        try #require(numbers == ["Red": 3, "Blue": 0, "Not Red": 1, "Photos": 4], "\(numbers)")
    }

    var numbers: [String: Int] {
        ids.compactMapValues { model.collections.counts.numbers[.collection($0)] }
    }

    func id(_ name: String) throws -> Int64 { try #require(ids[name]) }

    /// Which ones were counted by their rules during the action, once everything is.
    func counted(after action: () async throws -> Void) async throws -> Set<String> {
        let before = probe.collectionIDs.count
        try await action()
        await library.finishCounting()
        let counted = probe.collectionIDs.dropFirst(before)
        #expect(Set(counted).count == counted.count, "none is counted twice")
        return Set(ids.filter { counted.contains($0.value) }.keys)
    }

    func label(_ label: ChidoriDomain.Label?, _ names: String...) async throws {
        try model.select(names)
        await model.setSelectedItemLabel(label)
    }

    func open(_ name: String) async throws {
        await model.openCollection(try id(name))
        try #require(model.openName == name)
    }

    func openFolder(_ name: String) async throws { await model.selectFolder(try library.id(name)) }

    /// Blue is being counted, and its count goes on once the gate is open.
    func holdACount() async throws -> AppTestGate {
        let gate = AppTestGate()
        let started = probe.startedCount
        probe.holdNextCount(with: gate)
        model.collections.counts.rulesChanged(of: try id("Blue"))
        await waitUntil { probe.startedCount == started + 1 }
        return gate
    }
}

private extension CatalogWriter {
    @MainActor
    func mediaItems(in folderID: Int64, of model: AppModel) throws -> [MediaItem] {
        try #require(model.environment).catalogStore.mediaItems(inFolder: folderID)
    }
}

@MainActor
@Test func eachSmartCollectionIsCountedOnceTheListIsThere() async throws {
    let new = try await Numbered()
    defer { new.library.remove() }
    #expect(new.model.collections.counts.numbers.count == 4, "a collection folder has none")
    #expect(!new.probe.wasOnMainThread)
    // Reading the library again without anything new counts nothing.
    #expect(try await new.counted { await new.model.readCollections() } == [])
}

// MARK: - What is counted again

@MainActor
@Test func labelingCountsOnlyWhatAsksForThatLabel() async throws {
    let new = try await Numbered()
    defer { new.library.remove() }
    try await new.openFolder("Photos")
    await new.library.finishCounting()
    #expect(try await new.counted { try await new.label(.red, "c.jpg") } == ["Red", "Not Red"])
    #expect(new.numbers == ["Red": 4, "Blue": 0, "Not Red": 0, "Photos": 4])
    #expect(try await new.counted { await new.model.takeBack(.undo).value } == ["Red", "Not Red"])
    #expect(new.numbers == ["Red": 3, "Blue": 0, "Not Red": 1, "Photos": 4])
    #expect(try await new.counted { try await new.label(.blue, "c.jpg") } == ["Blue"])
    #expect(try await new.counted { await new.model.addKeywords("Rome") } == [])
    #expect(new.numbers == ["Red": 3, "Blue": 1, "Not Red": 1, "Photos": 4])
}

@MainActor
@Test func otherRulesCountThatOneAndWhatUsesIt() async throws {
    let new = try await Numbered()
    defer { new.library.remove() }
    let model = new.model
    await model.editRules(of: try #require(model.collections.collection(new.id("Red"))))
    let editor = try #require(model.collections.editor)
    editor.setRule(DraftRule(.label(.blue)), of: editor.lines[1].id)
    let counted = try await new.counted {
        model.saveEditedCollection()
        await model.newestChange?.value
        try #require(model.collections.editor == nil)
    }
    #expect(counted == ["Red", "Not Red"])
    #expect(new.numbers == ["Red": 0, "Blue": 0, "Not Red": 4, "Photos": 4])
    #expect(try await new.counted { await model.takeBack(.undo).value } == ["Red", "Not Red"])
    #expect(new.numbers == ["Red": 3, "Blue": 0, "Not Red": 1, "Photos": 4])
}

/// The open folder is another one, so the window reads no photos again for either.
@MainActor
@Test(arguments: ["a check", "opening the folder", "indexing"])
func whatIsFoundCountsAllAgain(how: String) async throws {
    let new = try await Numbered()
    defer { new.library.remove() }
    let model = new.model
    try await new.openFolder("Empty")
    await new.library.finishCounting()
    model.collections.counts.sleep = { _ in }
    new.library.fileSystem.setListing(
        [CountedLibrary.file("a.jpg"), CountedLibrary.file("c.jpg", size: 300)], at: CountedLibrary.root + "/Photos")
    switch how {
    case "a check": await model.rescanIndexedFolders()
    case "indexing": await model.indexEverything()
    default:
        // Another folder is open by the time the missing photo is noticed.
        new.library.reads.hold()
        new.library.fileSystem.setListing([
            CountedLibrary.file("a.jpg"), CountedLibrary.file("c.jpg", size: 300), CountedLibrary.file("new.xyz", size: 5),
        ], at: CountedLibrary.root + "/Photos")
        let photos = try new.library.id("Photos")
        let opening = Task { await model.selectFolder(photos) }
        await waitUntil { model.isRescanning }
        model.selectedSource = .folder(try new.library.id("Empty"))
        new.library.reads.release()
        await opening.value
    }
    await new.library.finishCounting()
    #expect(new.numbers == ["Red": 2, "Blue": 0, "Not Red": 1, "Photos": 3])
}

// MARK: - What goes first

@MainActor
@Test(arguments: ["a folder", "a smart collection", "indexing", "hiding the list", "closing the window"])
func aCountMakesWay(what: String) async throws {
    let new = try await Numbered()
    defer { new.library.remove() }
    let model = new.model
    try await new.openFolder("Photos")
    await new.library.finishCounting()
    let gate = try await new.holdACount()
    defer { gate.open() }
    #expect(new.probe.canceledCount == 0)
    switch what {
    case "a folder": try await new.openFolder("Other")
    case "a smart collection": try await new.open("Red")
    case "indexing":
        // The photos that are shown would still be counted then.
        model.libraryWork.begin(.indexing)
    case "hiding the list":
        model.expandsCollections = false
        model.updateCollectionCounting()
    default: model.windowDidClose()
    }
    #expect(new.numbers == ["Red": 3, "Blue": 0, "Not Red": 1, "Photos": 4], "they stay")
    // The gate is still closed, so the count ended before it was done.
    await waitUntil { new.probe.canceledCount > 0 }
    let started = new.probe.startedCount
    switch what {
    case "indexing", "hiding the list", "closing the window":
        for _ in 0..<300 { await Task.yield() }
        #expect(new.probe.startedCount == started)
        model.libraryWork.end(.indexing)
        model.expandsCollections = true
        model.updateCollectionCounting()
        model.windowDidOpen()
    default: break
    }
    await new.library.finishCounting()
    #expect(new.probe.collectionIDs.suffix(1) == [try new.id("Blue")], "it goes on")
    #expect(new.numbers == ["Red": 3, "Blue": 0, "Not Red": 1, "Photos": 4])
}

/// The count has read the catalog before the label.
@MainActor
@Test func aLabelEndsNoCount() async throws {
    let new = try await Numbered()
    defer { new.library.remove() }
    try await new.openFolder("Photos")
    await new.library.finishCounting()
    let before = new.probe.collectionIDs.count
    let gate = try await new.holdACount()
    defer { gate.open() }
    try await new.label(.blue, "c.jpg")
    #expect(new.numbers["Blue"] == 0)
    gate.open()
    await new.library.finishCounting()
    #expect(new.probe.canceledCount == 0)
    let blue = try new.id("Blue")
    #expect(new.probe.collectionIDs.dropFirst(before) == [blue, blue])
    #expect(new.numbers == ["Red": 3, "Blue": 1, "Not Red": 1, "Photos": 4])
}

// MARK: - The open one

@MainActor
@Test func theOpenOneCountsWhatISee() async throws {
    let new = try await Numbered()
    defer { new.library.remove() }
    let model = new.model
    model.collections.comparison.wait = { _ in }
    try await new.open("Red")
    await new.library.finishCounting()
    #expect(try await new.counted { try await new.label(nil, "a.jpg") } == ["Not Red"])
    #expect(new.numbers == ["Red": 3, "Blue": 0, "Not Red": 2, "Photos": 4])
    #expect(model.openContents?.snapshot.count == 3)

    await waitUntil { model.canUpdatePhotos }
    #expect(try await new.counted { await model.updatePhotos() } == [], "what is shown is enough")
    #expect(new.numbers["Red"] == 2 && model.openContents?.snapshot.count == 2)

    // Without Update, the number follows once something else is open.
    try await new.label(nil, "b.jpg")
    await new.library.finishCounting()
    #expect(new.numbers["Red"] == 2)
    #expect(try await new.counted { try await new.openFolder("Photos") } == ["Red"])
    #expect(new.numbers["Red"] == 1)
}

@MainActor
@Test func aMissingPhotoOfTheOpenOneDoesNotCount() async throws {
    let new = try await Numbered()
    defer { new.library.remove() }
    let model = new.model
    model.collections.counts.sleep = { _ in }
    try await new.open("Red")
    await new.library.finishCounting()
    new.library.fileSystem.setListing(
        [CountedLibrary.file("b.jpg", size: 200), CountedLibrary.file("c.jpg", size: 300)],
        at: CountedLibrary.root + "/Photos")
    await model.rescanIndexedFolders()
    await new.library.finishCounting()
    #expect(model.openContents?.snapshot.count == 3)
    #expect(new.numbers == ["Red": 2, "Blue": 0, "Not Red": 1, "Photos": 3])
    // Opening it again shows the missing one too.
    try await new.openFolder("Empty")
    try await new.open("Red")
    await new.library.finishCounting()
    #expect(model.openContents?.snapshot.count == 3 && new.numbers["Red"] == 2)
}

// MARK: - In the window

private extension HostedApp {
    func collectionCell(_ row: Int) throws -> OutlineRowCellView {
        let list = try #require(views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" })
        return try #require(list.view(atColumn: 0, row: row, makeIfNecessary: true) as? OutlineRowCellView)
    }
}

extension WindowTests {
    @Test func theRowsOfTheCollectionsHaveTheirNumbers() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model)
        defer { app.close() }
        // Trips, Italy in it, and To Print.
        #expect(try (0..<3).map { try app.collectionCell($0).countText } == [nil, nil, nil])
        let italy = try #require(model.collections.tree?.collections.first { $0.name?.text == "Italy" }).id
        model.collections.counts.numbers = [.collection(italy): 348_141]
        await app.settle()
        let texts = try (0..<3).map { try app.collectionCell($0).countText }
        try #require(texts == [nil, 348_141.formatted(), nil])
        // Nothing is counted while nobody can see it.
        try #require(model.collections.counts.scope == .all)
        model.expandsCollections = false
        await waitUntil { model.collections.counts.scope == .none }
        model.expandsCollections = true
        await waitUntil { model.collections.counts.scope == .all }
        model.isSidebarHidden = true
        #expect(model.collections.counts.scope == .none)
        model.isSidebarHidden = false
        #expect(model.collections.counts.scope == .all)
        await app.settle()
        #expect(try app.collectionCell(1).toolTip == "Italy\n\(348_141.formatted()) photos and videos\nSmart collection")
    }

    /// The list has room for a part of them only.
    @Test func whatISeeInTheListIsCountedFirst() async throws {
        let model = PreviewFixtures.makeManyCollectionsModel(60)
        let app = await HostedApp(model)
        defer { app.close() }
        let list = try #require(app.views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" })
        list.scrollRowToVisible(59)
        await app.settle()
        let inView = model.collections.memory.idsInView()
        let names = inView.compactMap { model.collections.entry($0)?.name?.text }
        #expect(names.last == "Trip 1060" && names.count < 40 && !names.contains("Trip 1001"), "\(names)")

        let probe = PhotoCountProbe(try #require(model.environment?.catalogStore as? any PhotoCountCatalog))
        model.collections.counts.service = CountPhotosOfCollections(catalog: probe)
        await waitUntil { probe.collectionIDs.count >= 60 }
        #expect(probe.collectionIDs.prefix(names.count).map(CollectionRowID.collection) == inView)
    }
}
#endif
