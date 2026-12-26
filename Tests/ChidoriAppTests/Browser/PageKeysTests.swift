// Scenarios: features/browsing/page-keys.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The whole app with this many photos, whose IDs start at 10,001. The grid has the keyboard.
@MainActor
private func openApp(photos: Int = 400, size: NSSize = NSSize(width: 960, height: 900)) async throws -> HostedApp {
    let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
    try await app.showPhotos(photos)
    app.model.forgetNewPhotos()
    try #require(app.window.makeFirstResponder(try app.grid()))
    return app
}

@MainActor
private extension HostedApp {
    func showMessages() {
        model.sortError = .notChanged(.sorting)
        model.rescanError = .volumeDisconnected
    }

    /// From the top of one row to the top of the next.
    func rowHeight() throws -> CGFloat {
        let first = try cellFrame(ofItem: 0).maxY
        let next = try (1..<50).lazy.map { try self.cellFrame(ofItem: $0).maxY }.first { $0 != first }
        return try first - #require(next)
    }

    /// Where the photos are in the window. It grows while they move up.
    func height() throws -> CGFloat { try cellFrame(ofItem: 0).maxY }

    /// The place of the filmstrip.
    func stripPlace() throws -> NSPoint { try #require(filmstrip).visibleRect.origin }

    func pressKeyOfTheMenu(_ key: Int) async throws {
        try pressAnywhere(String(Character(try #require(UnicodeScalar(key)))))
        await settle()
    }
}

extension WindowTests {
    @Test(arguments: [false, true])
    func thePageKeysMoveByAPageLessOneRow(isCovered: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        if isCovered {
            app.showMessages()
            app.model.filtering.showsBar = true
        }
        app.model.selection = MediaSelection([10_003, 10_090], activeID: 10_090)
        await app.settle()
        try app.scrollGrid(to: 3_000)
        await app.settle()
        let (before, strip, selection) = (try app.height(), try app.stripPlace(), app.model.selection)
        let area = try app.uncoveredGridFrame()
        // The first photo that the lower edge cuts off.
        let cutOff = try #require(try (0..<400).first { try app.cellFrame(ofItem: $0).minY < area.minY })

        try await app.press(.pageDown)
        let page = try area.height - app.rowHeight()
        // The test takes the toolbar's height from its controls, which is a few points off.
        #expect(try abs(app.height() - before - page) < 10)
        #expect(try app.showsWholeCell(ofItem: cutOff))
        #expect(app.model.selection == selection)
        #expect(try app.stripPlace() == strip)
        #expect(app.window.firstResponder === (try app.grid()))

        try await app.press(.pageUp)
        #expect(try abs(app.height() - before) < 1)
        #expect(app.model.selection == selection)
        #expect(try app.stripPlace() == strip)
    }

    @Test func thePageKeysStopAtTheStartAndTheEnd() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.showMessages()
        await app.settle()
        try app.scrollGrid(to: 300)
        await app.settle()
        for _ in 1...2 {
            try await app.press(.pageUp)
            #expect(try abs(app.barsEnd() - app.height() - ThumbnailGridMetrics.gridInset) < 1)
        }
        try await app.scrollGrid(toEnd: true)
        let end = try app.height()
        try await app.scrollGrid(by: -300)
        try #require(try !app.showsWholeCell(ofItem: 399))
        for _ in 1...2 {
            try await app.press(.pageDown)
            #expect(try app.showsWholeCell(ofItem: 399))
            #expect(try app.height() == end)
        }
    }

    /// A page less one row would be nothing there, or even go the other way.
    ///
    /// - Parameter isLow: Not even one row has room.
    @Test(arguments: [false, true])
    func aPageOfLessThanTwoRowsSkipsNoPhoto(isLow: Bool) async throws {
        let app = try await openApp(size: HostedApp.smallest)
        defer { app.close() }
        app.model.thumbnailSize = ThumbnailGridMetrics.maximumSide
        await app.waitForChosenSize()
        app.showMessages()
        if isLow {
            app.model.mediaActionError = .fileNotFound
            app.model.mediaActionErrorItemName = String(repeating: "a long name ", count: 20) + ".jpg"
            app.model.filtering.showsBar = true
        }
        await app.settle()
        try app.scrollGrid(to: 3_000)
        await app.settle()
        let (before, row, area) = (try app.height(), try app.rowHeight(), try app.uncoveredGridFrame().height)
        try #require(isLow ? area < row - 20 : area > row + 20 && area < 1.5 * row)
        try await app.press(.pageDown)
        #expect(try abs(app.height() - before - min(row, area)) < 10)
    }

    /// The number is right as soon as the key is pressed.
    @Test func pagingUpPastNewPhotosCountsThemNoMore() async throws {
        let app = try await openApp()
        defer { app.close() }
        try app.scrollGrid(to: 6_000)
        await app.settle()
        var topmost = try app.photosInView().range.lowerBound
        let contents = try #require(app.model.folderContents)
        let folder = try #require(contents.folder)
        var itemIDs = contents.snapshot.itemIDs
        itemIDs.insert(contentsOf: 20_000..<20_012, at: topmost - 10)
        itemIDs.insert(contentsOf: 20_012..<20_015, at: 1)
        app.model.showFolderContents(FolderContents(
            folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: itemIDs),
            items: []))
        await app.settle()
        try #require(app.model.newPhotos.count == 15)
        topmost += 15
        let grid = try app.grid()
        var above = 15
        while above > 3 {
            grid.keyDown(with: try app.keyEvent(.pageUp))
            let count = app.model.newPhotos.count
            await app.settle()
            let first = try app.photosInView().range.lowerBound
            try #require(first < topmost)
            above = itemIDs[..<first].count { $0 >= 20_000 }
            #expect(count == above)
            topmost = first
        }
        #expect(above == 3)
        grid.keyDown(with: try app.keyEvent(.pageDown))
        #expect(app.model.newPhotos.count == 3)
    }

    @Test(arguments: [true, false])
    func homeAndEndGoBackToTheActivePhoto(isFirst: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        let index = isFirst ? 0 : 399
        app.model.selectItem(Int64(10_001 + index))
        await app.settle()
        try #require(try app.showsWholeCell(ofItem: index))
        let place = try app.height()
        for _ in 1...3 { try await app.press(isFirst ? .pageDown : .pageUp) }
        #expect(try !app.showsWholeCell(ofItem: index))
        try await app.pressKeyOfTheMenu(isFirst ? NSHomeFunctionKey : NSEndFunctionKey)
        #expect(try app.showsWholeCell(ofItem: index))
        #expect(try abs(app.height() - place) < 1)
        #expect(app.model.selection == MediaSelection(Int64(10_001 + index)))
    }

    @Test func whileITypeTheKeysBelongToTheText() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.showsRightPanel = true
        app.model.selectItem(10_100)
        await app.settle()
        let field = try #require(app.keywordField)
        try #require(app.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor())
        editor.insertText("Rome")
        await app.settle()
        let place = try app.height()
        for key in [NSPageUpFunctionKey, NSPageDownFunctionKey, NSHomeFunctionKey, NSEndFunctionKey] {
            try await app.pressKeyOfTheMenu(key)
            #expect(try app.height() == place)
            #expect(app.model.selection == MediaSelection(10_100))
            #expect(app.isInKeywordField && editor.string == "Rome")
        }
    }
}
#endif
