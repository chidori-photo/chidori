// Scenario: The selection is gray where the keys don't go, in features/browsing/selection.feature.
#if DEBUG
import AppKit
import Testing
@testable import ChidoriApp

@MainActor
private extension HostedApp {
    /// Whether the selected photos in a view are blue. Fails if none is in view, or if they differ.
    func isBlue(_ photos: NSCollectionView) throws -> Bool {
        let cells = photos.visibleItems().compactMap { $0 as? ThumbnailCollectionItem }.filter { $0.selectionState != .none }
        let colors = Set(cells.map(\.isEmphasized))
        try #require(colors.count == 1, "\(cells.count) cells")
        return colors == [true]
    }

    /// The same for the rows of the folder tree.
    func isTreeBlue() throws -> Bool {
        let tree = try folderTree()
        let row = try #require(tree.selectedRowIndexes.first)
        return try #require(tree.rowView(atRow: row, makeIfNecessary: true)).isEmphasized
    }

    /// The grid, the filmstrip and the folder tree.
    func blue() throws -> [Bool] {
        [try isBlue(try grid()), try isBlue(try #require(filmstrip)), try isTreeBlue()]
    }
}

extension WindowTests {
    @Test func theSelectionIsBlueWhereTheKeysGo() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 848))
        defer { app.close() }
        try await app.showPhotos(200)
        app.window.isInFront = true
        app.window.makeFirstResponder(try app.grid())
        app.model.selectAllItems(activating: nil)
        await app.settle()
        let filmstrip = try #require(app.filmstrip)
        #expect(try app.blue() == [true, false, false])
        app.window.makeFirstResponder(filmstrip)
        #expect(try app.blue() == [false, true, false])
        app.window.makeFirstResponder(try app.folderTree())
        #expect(try app.blue() == [false, false, true])
        app.window.makeFirstResponder(try app.grid())
        #expect(try app.blue() == [true, false, false])

        // As when the settings are in front.
        app.window.isInFront = false
        #expect(try app.blue() == [false, false, false])
        // Photos that come into view meanwhile.
        try await app.scrollGrid(toEnd: true)
        #expect(try app.isBlue(try app.grid()) == false)
        app.window.isInFront = true
        #expect(try app.blue() == [true, false, false])
        try await app.scrollGrid(toEnd: false)
        #expect(try app.isBlue(try app.grid()))
    }

    /// The grid gets the keyboard while it is put into the window, before it has any cells.
    @Test func theSelectionIsBlueAgainAfterLoupeView() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 848))
        defer { app.close() }
        app.window.isInFront = true
        try await app.select("beach.jpg")
        app.model.openLoupe()
        await app.settle()
        app.expectKeyboard(in: try #require(app.largePhoto))
        #expect(try app.isBlue(try #require(app.filmstrip)) == false)
        app.model.closeLoupe()
        await app.settle()
        app.expectKeyboard(in: try app.grid())
        #expect(try app.blue() == [true, false, false])
    }
}
#endif
