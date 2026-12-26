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
        folder: Folder(id: 1, volumeID: 1, parentID: nil, path: try RelativePath("Library"), indexState: state),
        snapshot: found.map { all.keeping(Set(all.itemIDs.prefix($0))) } ?? all, allItems: all,
        filter: found == nil ? MediaFilter() : MediaFilter(labels: [.red]), loadedItems: LoadedMediaItems([]))
}

@MainActor
@Test func theNumberOfItemsIsWhatTheViewShows() throws {
    func text(_ contents: OpenFolderContents) -> String? { LibrarySummaryText.itemsText(contents) }
    #expect(try text(contents(of: 1_240)) == "\(1_240.formatted()) items")
    #expect(try text(contents(of: 1)) == "1 item")
    #expect(try text(contents(of: 240, found: 12)) == "12 of 240 items")
    #expect(try text(contents(of: 240, found: 0)) == "0 of 240 items")
    #expect(try text(contents(of: 0)) == "0 items")
    // Nobody has looked into it yet. Once indexing has found some, that is what is known.
    #expect(try text(contents(of: 0, .notIndexed)) == nil)
    #expect(try text(contents(of: 0, .indexing)) == nil)
    #expect(try text(contents(of: 7, .indexing)) == "7 items")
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
        try await expect("12 items")
        await model.setShowsSubfolders(true)
        try await expect("17 items")
        #expect(app.window.subtitle.hasSuffix(" · With subfolders"))
        model.selectItem(browser.shown.first)
        await model.setSelectedItemLabel(.red)
        await model.filter(labels: [.red])
        try await expect("1 of 17 items")
    }

    @Test func theNumberBelowTheTitleIsNotCutOff() async throws {
        let model = PreviewFixtures.makeModel()
        let app = await HostedApp(model)
        defer { app.close() }
        // The least room is beside the widest sidebar.
        try app.splitView().setPosition(1_000, ofDividerAt: 0)
        let open = try #require(model.folderContents)
        model.folderContents = OpenFolderContents(
            folder: open.folder,
            snapshot: try MediaIDSnapshot(folderID: open.folder.id, itemIDs: (1...444_444).map(Int64.init)),
            loadedItems: open.loadedItems)
        await app.settle()
        #expect(app.window.subtitle == "Indexed · \(444_444.formatted()) items")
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

    @Test func selectingMoreMovesNothingBesideTheNumber() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model, size: NSSize(width: 1_440, height: 700))
        defer { app.close() }
        let ids = browser.shown
        let active = try #require(browser.ids(in: browser.day).first)
        func place() throws -> NSRect {
            let text = try #require(try app.controls(["AXStaticText", "AXImage", "AXGroup", "AXUnknown"], inside: "Photo toolbar")
                .first { $0.key.hasSuffix(" is in subfolder Day") }).value
            return text
        }
        var places: [NSRect] = []
        for count in [2, 9, 10, 17] {
            let others = ids.filter { $0 != active }.prefix(count - 1)
            model.selection = MediaSelection(Set([active] + others), activeID: active)
            await waitUntil { model.selectedItem != nil }
            await app.settle()
            #expect(try toolbarTexts(app).keys.contains("\(count) of 17 selected"))
            places.append(try place())
        }
        #expect(Set(places.map(\.minX)).count == 1, "\(places)")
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
