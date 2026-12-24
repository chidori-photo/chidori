// Scenario: I see where the arrow keys go in features/browsing/selection.feature.
#if DEBUG
import AppKit
import Testing
@testable import ChidoriApp

@MainActor
private extension HostedApp {
    /// The view that draws a frame around these photos now, if any. The outlines of
    /// selected photos don't count.
    func framed(_ photos: NSView?) throws -> NSView? {
        let area = try #require(photos?.enclosingScrollView)
        return area.subviews.filter { $0 !== area.contentView }.flatMap { views(NSView.self, in: $0) }
            .first { ($0.layer?.borderWidth ?? 0) >= 2 && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// Where that frame is in the window.
    func frame(around photos: NSView?) throws -> NSRect? {
        try framed(photos).map { $0.convert($0.bounds, to: nil) }
    }

    func framesOfGridAndFilmstrip() throws -> [Bool] {
        [try frame(around: try grid()) != nil, try frame(around: filmstrip) != nil]
    }

    func cells() throws -> [NSRect] {
        try [grid(), try #require(filmstrip)].flatMap { view in
            try view.indexPathsForVisibleItems().map(\.item).sorted().map { try cellFrame(ofItem: $0, in: view) }
        }
    }
}

extension WindowTests {
    @Test(arguments: [nil, "beach.jpg"])
    func iSeeWhetherTheGridOrTheFilmstripHasTheKeyboard(selected: String?) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 848))
        defer { app.close() }
        app.window.isInFront = true
        try await app.select(selected)
        app.window.makeFirstResponder(try app.folderTree())
        #expect(try app.framesOfGridAndFilmstrip() == [false, false])
        let cells = try app.cells()

        app.window.makeFirstResponder(try app.grid())
        await app.settle()
        #expect(try app.framesOfGridAndFilmstrip() == [true, false])
        app.window.makeFirstResponder(app.filmstrip)
        await app.settle()
        #expect(try app.framesOfGridAndFilmstrip() == [false, true])
        #expect(try app.cells() == cells)

        // As when the settings are in front.
        app.window.isInFront = false
        #expect(try app.framesOfGridAndFilmstrip() == [false, false])
        app.window.isInFront = true
        #expect(try app.framesOfGridAndFilmstrip() == [false, true])
        app.window.makeFirstResponder(try app.folderTree())
        #expect(try app.framesOfGridAndFilmstrip() == [false, false])
    }

    /// The grid gets the keyboard while it is put into the window, before its frame is there.
    @Test func theGridHasItsFrameAfterLoupeView() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 848))
        defer { app.close() }
        app.window.isInFront = true
        try await app.select("beach.jpg")
        app.model.openLoupe()
        await app.settle()
        app.window.makeFirstResponder(app.filmstrip)
        await app.settle()
        #expect(try app.frame(around: app.filmstrip) != nil)
        app.model.closeLoupe()
        await waitUntil { app.window.firstResponder is ThumbnailCollectionView && app.window.firstResponder !== app.filmstrip }
        await app.settle()
        #expect(try app.framesOfGridAndFilmstrip() == [true, false])
    }

    /// The photos scroll under the grid's toolbar, but a frame there couldn't be seen.
    @Test func nothingCoversTheFrameOfTheGridOrTheFilmstrip() async throws {
        let large = NSSize(width: 1_440, height: 848)
        let app = await HostedApp(PreviewFixtures.makeModel(), size: large)
        defer { app.close() }
        try await app.showPhotos(200)
        app.window.isInFront = true
        for size in [large, HostedApp.smallest, large] {
            await app.resize(to: size)
            app.window.makeFirstResponder(try app.grid())
            try await app.scrollGrid(toEnd: size == large)
            let frame = try #require(try app.frame(around: try app.grid()))
            let uncovered = try app.uncoveredGridFrame()
            #expect(uncovered.contains(frame))
            #expect(frame.width == uncovered.width)
            #expect(frame.height > uncovered.height - 10)
            #expect(try app.framed(try app.grid())?.layer?.cornerRadius == 0)

            // It has no room in the smallest window with a permanent scroll bar.
            guard let filmstrip = app.filmstrip else { continue }
            app.window.makeFirstResponder(filmstrip)
            let strip = try #require(filmstrip.enclosingScrollView)
            #expect(try app.frame(around: filmstrip) == strip.convert(strip.bounds, to: nil))
            // It ends in the window's corner, which is round and would cut it off.
            let layer = try #require(try app.framed(filmstrip)?.layer)
            #expect(layer.cornerRadius > 0)
            #expect(layer.maskedCorners == .layerMaxXMinYCorner)
        }
    }
}
#endif
