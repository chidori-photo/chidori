// Scenarios: "The number of items below the title" in features/browsing/library-window.feature
// and "The number of selected photos" in features/browsing/selection.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private func contents(
    of count: Int, found: Int? = nil, _ state: IndexState = .indexed
) throws -> OpenFolderContents {
    let all = try MediaIDSnapshot(folderID: 1, itemIDs: (0..<count).map { Int64($0 + 1) })
    return OpenFolderContents(
        opened: .folder(try Folder(
            id: 1, volumeID: 1, parentID: nil, path: try RelativePath("Library"), indexState: state,
            lastCheckedAt: state == .indexed ? 1_000 : nil)),
        snapshot: found.map { all.keeping(Set(all.itemIDs.prefix($0))) } ?? all, allItems: all,
        filter: found == nil ? MediaFilter() : MediaFilter(labels: [.red]), loadedItems: LoadedMediaItems([]), hasPhotosInSubfolders: false)
}

@MainActor
@Test func theNumberOfItemsIsWhatTheViewShows() throws {
    func text(_ contents: OpenFolderContents) -> String? { LibrarySummaryText.photosText(contents) }
    #expect(try text(contents(of: 1_240)) == "\(1_240.formatted()) photos")
    #expect(try text(contents(of: 1)) == "1 photo")
    #expect(try text(contents(of: 240, found: 12)) == "12 of 240 photos")
    #expect(try text(contents(of: 240, found: 0)) == "0 of 240 photos")
    #expect(try text(contents(of: 0)) == "0 photos")
    // Nobody has looked into it yet. Once indexing has found some, that is what is known.
    #expect(try text(contents(of: 0, .notIndexed)) == nil)
    #expect(try text(contents(of: 0, .indexing)) == nil)
    #expect(try text(contents(of: 7, .indexing)) == "7 photos")
}

extension WindowTests {
    @Test func theNumberBelowTheTitleFollowsTheView() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 700))
        defer { app.close() }
        // The details are in a popover, so they get a window of their own here.
        func details() throws -> [String] {
            let snapshot = try #require(model.currentSnapshot)
            let window = OffscreenWindow(LibraryDetails(model: model, snapshot: snapshot) { _ in })
            defer { window.close() }
            return window.spokenNames(.staticText)
        }
        func expect(_ number: String, _ location: SourceLocation = #_sourceLocation) async throws {
            await app.settle()
            #expect(app.window.subtitle.components(separatedBy: " · ").contains(number), "\(app.window.subtitle)", sourceLocation: location)
            #expect(try details().contains { $0.components(separatedBy: " · ").contains(number) }, sourceLocation: location)
        }
        try await expect("12 photos")
        await model.setShowsSubfolders(true)
        try await expect("17 photos")
        #expect(app.window.subtitle.hasSuffix(" · With subfolders"))
        model.selectItem(browser.shown.first)
        await model.setSelectedItemLabel(.red)
        await model.filter(labels: [.red])
        try await expect("1 of 17 photos")
    }

    @Test func theNumberBelowTheTitleIsNotCutOff() async throws {
        let model = PreviewFixtures.makeModel()
        let app = await HostedApp(model)
        defer { app.close() }
        // The least room is beside the widest sidebar.
        try app.splitView().setPosition(1_000, ofDividerAt: 0)
        let open = try #require(model.folderContents)
        model.folderContents = OpenFolderContents(
            folder: try #require(open.folder),
            snapshot: try MediaIDSnapshot(folderID: try #require(open.folder).id, itemIDs: (1...444_444).map(Int64.init)),
            loadedItems: open.loadedItems)
        await app.settle()
        #expect(app.window.subtitle == "\(444_444.formatted()) photos")
        func texts(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(texts)
        }
        let window = try #require(app.window.contentView?.superview)
        let subtitle = try #require(texts(window).first { $0.stringValue == app.window.subtitle })
        #expect(subtitle.frame.width >= (try #require(subtitle.cell).cellSize.width))
    }

    /// The texts below the photos, as VoiceOver reads them.
    private func toolbarTexts(_ app: HostedApp) throws -> [String: NSRect] {
        try app.controls(["AXStaticText"], inside: "Photo toolbar") { text in
            ["accessibilityLabel", "accessibilityValue"].lazy.compactMap { text.value(forKey: $0) as? String }
                .first { !$0.isEmpty } ?? ""
        }
    }

    /// In a wide window, on both sides of the width from which the subfolder has a symbol, and in
    /// the narrowest place, where the number leaves only a part of the subfolder's name.
    @Test(arguments: [1_140, 780, 779, HostedApp.narrowestPhotos])
    func nothingInTheToolbarMovesWhenASelectionComesGrowsOrGoes(width: CGFloat) async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        try await app.resizePhotos(to: width)
        let day = try browser.ids(in: browser.day)
        let inside = try #require(day.first)
        let outside = try #require(browser.shown.first { !day.contains($0) })
        /// The left edges of the place of the active photo and of all controls. Where the whole
        /// name fits, its right edge too, or it could move within its place without its symbol.
        var edges: Set<[CGFloat]> = []
        /// The right edge of the number, which has the label menu behind it.
        var ends: Set<CGFloat> = []
        // With 9, 10 and 17, the number gets wider.
        for (count, active) in [
            (1, inside), (2, inside), (1, inside), (2, inside), (9, inside), (10, inside), (17, inside),
            (17, outside), (2, outside), (1, inside),
        ] {
            let others = browser.shown.filter { $0 != active }.prefix(count - 1)
            model.selection = MediaSelection(Set([active] + others), activeID: active)
            await waitUntil { model.selectedItem != nil }
            await app.settle()
            let number = try toolbarTexts(app).first { $0.key.hasSuffix(" selected") }
            #expect(number?.key == (count == 1 ? nil : "\(count) of 17 selected"))
            if let number { ends.insert(number.value.maxX) }
            if active == inside {
                let place = try #require(try app.controls(
                    ["AXStaticText", "AXImage", "AXGroup", "AXUnknown"], inside: "Photo toolbar"
                ).first { $0.key.hasSuffix(" is in subfolder Day") }).value
                if let number { #expect(place.maxX <= number.value.minX, "\(count) selected") }
                // Without names, because that of the label menu says what it is for.
                let controls = try app.controls(
                    HostedApp.buttonRoles.union(["AXSlider", "AXCheckBox"]), inside: "Photo toolbar").values
                edges.insert([place.minX, width > HostedApp.narrowestPhotos ? place.maxX : 0] + controls.map(\.minX).sorted())
            }
        }
        #expect(edges.count == 1, "\(edges)")
        #expect(ends.count == 1, "\(ends)")
    }

    /// What I do in Loupe view goes to all selected photos, and most of them can be out of sight.
    @Test(arguments: [HostedApp.narrowestPhotos, 780, 1_140], [FolderSortOrder.filename, .random])
    func theNumberOfSelectedPhotosIsInSightInLoupeView(width: CGFloat, order: FolderSortOrder) async throws {
        let browser = try await ShuffledBrowser(order: order, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        try await app.resizePhotos(to: width)
        model.selectItem(browser.shown.first)
        model.openLoupe()
        await waitUntil { model.selectedItem != nil }
        await app.settle()
        let name = try #require(model.selectedItem).displayName
        #expect(try !toolbarTexts(app).contains { $0.key.hasSuffix(" selected") }, "one needs no number")
        /// The left edges, without the names, because those of the menus say what they are for.
        func controls() throws -> [CGFloat] {
            try app.controls(HostedApp.buttonRoles, inside: "Photo toolbar").values.map(\.minX).sorted()
        }
        let before = try controls()
        model.selectAllItems(activating: nil)
        for showsPanel in [true, false] {
            model.showsRightPanel = showsPanel
            await app.settle()
            let texts = try toolbarTexts(app)
            let number = try #require(texts["17 of 17 selected"], "\(texts)")
            // Only in random order does the narrowest place have no room for more than the number. Beside the
            // name, that would look as if it belonged to it.
            let isShort = width == HostedApp.narrowestPhotos && order == .random && showsPanel
            let text = NSAttributedString(
                string: isShort ? "17" : "17 selected", attributes: [.font: NSFont.role(.explanation)])
            // The number alone has a check mark before it.
            #expect(number.width >= text.size().width.rounded(.down) + (isShort ? 10 : 0), "\(number)")
            #expect(texts[name].map { !isShort && $0.maxX <= number.minX } ?? (width < 1_140))
            if showsPanel { #expect(try controls() == before) }
        }
        model.selectItem(model.selectedItemID)
        await app.settle()
        #expect(try !toolbarTexts(app).contains { $0.key.hasSuffix(" selected") })
    }

    /// Without it, the name would move to its place.
    @Test func theSubfolderKeepsItsSymbolBesideALargeNumber() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        try await app.resizePhotos(to: 780)
        let active = try #require(browser.ids(in: browser.day).first)
        model.selectItem(active)
        await waitUntil { model.selectedItem != nil }
        let open = try #require(model.folderContents)
        let shown = open.snapshot.itemIDs
        let last = try #require(shown.max())
        model.folderContents = OpenFolderContents(
            folder: try #require(open.folder),
            snapshot: try MediaIDSnapshot(
                population: open.snapshot.population, itemIDs: Array(shown) + (1...100_000).map { last + $0 }),
            loadedItems: open.loadedItems)
        func place() throws -> NSRect {
            try #require(try app.controls(
                ["AXStaticText", "AXImage", "AXGroup", "AXUnknown"], inside: "Photo toolbar"
            ).first { $0.key.hasSuffix(" is in subfolder Day") }).value
        }
        await app.settle()
        let alone = try place()
        model.selection = MediaSelection(Set(shown.prefix(2)).union([active]), activeID: active)
        await app.settle()
        let besideNumber = try place()
        #expect(besideNumber.minX == alone.minX)
        #expect(besideNumber.width < alone.width, "otherwise this shows nothing")
        let name = NSAttributedString(string: "Day", attributes: [.font: NSFont.role(.explanation)])
        #expect(besideNumber.width > name.size().width + 2, "\(besideNumber.width)")
    }

    @Test func inTheNarrowestPlaceTheTooltipSaysOfHowMany() async throws {
        let app = await HostedApp(PreviewFixtures.makeShuffledModel())
        defer { app.close() }
        try await app.resizePhotos(to: HostedApp.narrowestPhotos)
        app.model.selectAllItems(activating: nil)
        await app.settle()
        let count = app.model.selection.count
        let text = "\(count) of \(count) selected"
        let frame = app.window.convertFromScreen(try #require(try toolbarTexts(app)[text]))
        #expect(try app.tooltip(at: NSPoint(x: frame.midX, y: frame.midY)) == text)
    }
}
#endif
