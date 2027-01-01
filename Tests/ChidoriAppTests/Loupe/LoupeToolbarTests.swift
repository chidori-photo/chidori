// Scenarios: features/browsing/loupe-view.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// A model whose folder shows these IDs, and nothing else of them.
@MainActor
private func makeModel(_ ids: some Sequence<Int64>) throws -> AppModel {
    let model = PreviewFixtures.makeModel()
    try show(ids, in: model)
    return model
}

@MainActor
private func show(_ ids: some Sequence<Int64>, in model: AppModel) throws {
    let open = try #require(model.folderContents)
    let folder = try #require(open.folder)
    model.folderContents = OpenFolderContents(
        folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: Array(ids)),
        loadedItems: open.loadedItems)
    model.folderSnapshotRevision += 1
}

@MainActor
private func position(in model: AppModel, _ search: LoupeNeighborSearch) throws -> Int? {
    search.position(in: try #require(model.folderContents), of: model)
}

@MainActor
@Test func aStepToTheNextPhotoDoesNotSearchTheFolder() throws {
    let model = try makeModel(1_001...6_000)
    let search = LoupeNeighborSearch()
    model.loupe = LoupeState()
    model.selectItem(5_000)
    #expect(try position(in: model, search) == 4_000)
    #expect(search.count == 1)
    for expected in 4_001...4_010 {
        model.stepToPhoto(forward: true)
        #expect(try position(in: model, search) == expected)
    }
    model.stepToPhoto(forward: false)
    #expect(try position(in: model, search) == 4_009)
    #expect(search.count == 1, "it knows where the photos beside it are")
    #expect(search.neighbors(in: try #require(model.folderContents), of: model) == (5_010, 5_008))

    // Only a photo somewhere else has to be looked for.
    model.selectItem(1_001)
    #expect(try position(in: model, search) == 1)
    #expect(search.count == 2)
}

@MainActor
@Test func aStepWithinTheSelectionDoesNotSearchTheFolderEither() throws {
    let model = try makeModel(1_001...6_000)
    model.loupe = LoupeState()
    let search = LoupeNeighborSearch()
    model.selection = MediaSelection([1_010, 3_000, 5_900], activeID: 1_010)
    #expect(try position(in: model, search) == 10)
    model.stepToPhoto(forward: true)
    #expect(try position(in: model, search) == 2_000)
    model.stepToPhoto(forward: true)
    #expect(try position(in: model, search) == 4_900)
    #expect(search.count == 1)
}

@MainActor
@Test func thePositionFollowsWhatTheFolderShows() throws {
    let model = try makeModel(1_001...1_240)
    let search = LoupeNeighborSearch()
    model.selectItem(1_100)
    #expect(try position(in: model, search) == 100)
    // As with a filter, and then with new photos before it.
    try show([1_050, 1_100, 1_150], in: model)
    #expect(try position(in: model, search) == 2)
    try show([1_241, 1_242] + (1_001...1_240), in: model)
    #expect(try position(in: model, search) == 102)
    // It isn't there anymore, and the selection doesn't know yet.
    try show(1_001...1_099, in: model)
    #expect(try position(in: model, search) == nil)
    model.selectItem(nil)
    #expect(try position(in: model, search) == nil)
}

@MainActor
private extension HostedApp {
    /// The texts of the toolbar below the photos, and where they are in the window.
    func toolbarTexts() throws -> [String: NSRect] {
        try controls(["AXStaticText"], inside: "Photo toolbar") { text in
            ["accessibilityLabel", "accessibilityValue"].lazy.compactMap { text.value(forKey: $0) as? String }
                .first { !$0.isEmpty } ?? ""
        }.mapValues(window.convertFromScreen)
    }

    /// "3 of 240", or nil.
    func positionText() throws -> String? {
        try toolbarTexts().keys.first { $0.contains(" of ") && !$0.hasSuffix(" selected") }
    }
}

extension WindowTests {
    @Test func loupeViewSaysWhichPhotoItShowsOfThoseThatAreLeft() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        browser.comparison.wait = { _ in }
        let app = await HostedApp(model, size: NSSize(width: 1_440, height: 800))
        defer { app.close() }
        let shown = browser.shown
        model.selectItem(shown[2])
        await waitUntil { model.selectedItem != nil }
        await app.settle()
        #expect(try app.positionText() == nil, "the grid shows all of them")
        model.openLoupe()
        await app.settle()
        #expect(try app.positionText() == "3 of 17")
        #expect(try app.toolbarTexts().keys.contains(browser.item(shown[2]).displayName))

        model.selectItem(shown[0])
        await model.setSelectedItemLabel(.red)
        model.selectItem(shown[2])
        await model.filter(labels: [nil])
        await app.settle()
        #expect(browser.shown.count == 16 && model.selectedItemID == shown[2])
        #expect(try app.positionText() == "2 of 16")
    }

    @Test func aPhotoThatIsStillLoadingHasItsPositionAndNoName() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 800))
        defer { app.close() }
        try await app.showPhotos(20)
        let open = try #require(app.model.folderContents)
        app.model.folderContents = OpenFolderContents(
            folder: try #require(open.folder),
            snapshot: try MediaIDSnapshot(
                folderID: try #require(open.folder).id, itemIDs: open.snapshot.itemIDs + [99_999]),
            loadedItems: open.loadedItems)
        app.model.folderSnapshotRevision += 1
        app.model.selectItem(10_020)
        app.model.openLoupe()
        await app.settle()
        let before = try #require(try app.toolbarTexts()["20 of 21"])
        app.model.stepToPhoto(forward: true)
        await app.settle()
        let texts = try app.toolbarTexts()
        #expect(texts["21 of 21"] == before, "\(texts)")
        #expect(!texts.keys.contains { $0.hasSuffix(".jpg") })
    }

    /// From one photo to the next, with names, subfolders and positions of several lengths.
    @Test(arguments: [HostedApp.narrowestPhotos, 600, 780, 1_140], [false, true])
    func nothingInTheToolbarMovesOnTheWayToTheNextPhoto(width: CGFloat, areSeveralSelected: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        try await app.resizePhotos(to: width)
        model.selectItem(browser.shown.first)
        if areSeveralSelected { model.selectAllItems(activating: nil) }
        model.openLoupe()
        var places: [String: Set<CGFloat>] = [:]
        for number in 1...17 {
            if number > 1 { model.stepToPhoto(forward: true) }
            await waitUntil { model.selectedItem != nil }
            await app.settle()
            let name = try #require(model.selectedItem).displayName
            let column = try app.photoColumn()
            var frames = try app.toolbarTexts()
            if let text = frames.removeValue(forKey: "\(number) of 17") {
                // Its left edge is that of the first digit.
                places["position", default: []].insert(text.maxX)
            } else {
                #expect(width <= 600 && areSeveralSelected, "\(number)")
            }
            if let text = frames.removeValue(forKey: name) { places["name", default: []].insert(text.minX) }
            let elements = try app.controls(
                ["AXStaticText", "AXImage", "AXGroup", "AXUnknown"], inside: "Photo toolbar")
            for (text, frame) in elements where text.contains(" is in subfolder ") {
                places["subfolder", default: []].insert(frame.minX)
            }
            if areSeveralSelected {
                let count = try #require(frames["17 of 17 selected"], "\(frames)")
                places["count", default: []].insert(count.maxX)
            }
            for (label, frame) in try app.photoToolbar() {
                let control = ["Rating", "Color label"].first(where: label.hasPrefix) ?? label
                places[control, default: []].insert(frame.minX)
                #expect(frame.minX >= column.start && frame.maxX <= column.end, "\(label)")
            }
        }
        for (what, edges) in places {
            #expect(edges.count == 1, "\(what): \(edges)")
        }
        if width == 1_140 { #expect(places.keys.contains("name") && places.keys.contains("subfolder")) }
    }

    @Test func theShortZoomButtonHasItsSymbol() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        try await app.resizePhotos(to: HostedApp.narrowestPhotos)
        try await app.select("beach.jpg")
        app.model.openLoupe()
        await app.settle()
        let button = try #require(try app.photoToolbar().first { $0.key.hasPrefix("Zoom to") })
        let short = NSAttributedString(
            string: LoupeText.short(app.model.otherLoupeLevel),
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
        #expect(button.value.width >= short.size().width + 12, "\(button)")
    }
}
#endif
