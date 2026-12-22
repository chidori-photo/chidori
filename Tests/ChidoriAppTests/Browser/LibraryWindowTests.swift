// Scenarios: features/browsing/library-window.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor private let sizes = [HostedApp.smallest, NSSize(width: 1_440, height: 850)]

@MainActor
@Test func sidebarCanBeHiddenAndComesBackAsWideAsBefore() async throws {
    let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_000, height: 600))
    defer { app.close() }
    // The button that macOS puts into the toolbar of a window with a sidebar.
    let toolbar = try #require(app.window.toolbar)
    #expect(toolbar.items.contains { $0.itemIdentifier.rawValue.contains("toggleSidebar") })
    try app.splitView().setPosition(300, ofDividerAt: 0)
    await app.settle()
    #expect(try app.gridFrame().minX == 300)

    try await app.toggleSidebar(photosStartAt: 0)
    #expect(try app.gridFrame().minX == 0)
    #expect(try app.gridFrame().width == 1_000)

    try await app.toggleSidebar(photosStartAt: 300)
    #expect(try app.gridFrame().minX == 300)
    #expect(try app.folderPaneWidth() == 300)
}

@MainActor
@Test func theFirstFolderIsInView() async throws {
    for size in sizes {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
        defer { app.close() }
        // A toolbar can hide the tree's first rows, so there has to be one.
        #expect(app.window.contentLayoutRect.height < app.window.frame.height - 40)
        func isInView() throws -> Bool {
            let tree = try app.folderTree()
            let row = tree.convert(tree.rect(ofRow: 0), to: nil)
            return row.height > 0 && row.maxY <= app.window.contentLayoutRect.maxY && row.minX >= 0
        }
        #expect(try isInView(), "in a window of \(size)")
        await app.resize(to: NSSize(width: size.width + 100, height: size.height + 100))
        #expect(try isInView(), "after resizing")
        try await app.toggleSidebar(photosStartAt: 0)
        try await app.toggleSidebar(photosStartAt: 260)
        #expect(try isInView(), "after hiding and showing the sidebar")
    }
}

@MainActor
@Test func theOpenFolderIsTheTitle() async throws {
    let app = await HostedApp(PreviewFixtures.makeModel())
    defer { app.close() }
    #expect(app.window.title.hasPrefix("Photos"))
    #expect(app.window.subtitle == "Indexed")
    app.model.isRescanning = true
    await app.settle()
    #expect(app.window.subtitle == "Checking for changes")
}

@MainActor
@Test func noPhotoIsCoveredAtRest() async throws {
    for size in sizes {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
        defer { app.close() }
        try await app.showPhotos(200)
        #expect(try app.showsWholeCell(ofItem: 0), "opens with the first photo in \(size)")
        // The grid itself goes on under both toolbars.
        #expect(try app.gridFrame().maxY == app.window.frame.height)
        #expect(try app.gridFrame().minY < app.uncoveredGridFrame().minY)

        try await app.scrollGrid(toEnd: true)
        #expect(try app.showsWholeCell(ofItem: 199), "the end in \(size)")
        #expect(try !app.showsWholeCell(ofItem: 0))
        try await app.scrollGrid(toEnd: false)
        #expect(try app.showsWholeCell(ofItem: 0), "the start in \(size)")

        // Also while a message takes some of the space.
        app.model.sortError = .failed
        await app.settle()
        #expect(try app.gridFrame().maxY < app.window.contentLayoutRect.maxY)
        #expect(try app.showsWholeCell(ofItem: 0), "below a message in \(size)")
        app.model.sortError = nil
        await app.settle()
        #expect(try app.showsWholeCell(ofItem: 0), "once the message is gone in \(size)")
    }
}

@MainActor
@Test func theArrowKeysShowEachPhotoCompletely() async throws {
    let app = await HostedApp(PreviewFixtures.makeModel())
    defer { app.close() }
    try await app.showPhotos(60)
    app.model.selectItem(10_001)
    await app.settle()
    let grid = try app.grid()
    app.window.makeFirstResponder(grid)
    for (name, move) in [("down", grid.moveDown), ("up", grid.moveUp)] {
        for step in 1...8 {
            move(nil)
            await app.settle()
            let index = try #require(grid.selectionIndexPaths.first).item
            #expect(try app.showsWholeCell(ofItem: index), "photo \(index), \(step) \(name)")
        }
    }
}

@MainActor
@Test func theGridShowsWhatIsSelectedElsewhere() async throws {
    let app = await HostedApp(PreviewFixtures.makeModel())
    defer { app.close() }
    try await app.showPhotos(200)
    for number in [100, 200, 1] {
        app.model.selectItem(Int64(10_000 + number))
        await app.settle()
        #expect(try app.showsWholeCell(ofItem: number - 1), "photo \(number)")
    }
}

@MainActor
@Test func theGridReturnsToWhereIWasUnderTheToolbars() async throws {
    let app = await HostedApp(PreviewFixtures.makeModel())
    defer { app.close() }
    try await app.showPhotos(200)
    let scrollView = try #require(try app.grid().enclosingScrollView)
    // In small steps, as a finger does. The grid notes the topmost photo.
    for y in stride(from: 100, through: 2_340, by: 140) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        app.window.layoutIfNeeded()
    }
    await app.settle()
    let anchor = try #require(app.model.browserScrollAnchors[.grid])
    let index = Int(anchor.itemID) - 10_001
    func distanceFromTop(_ app: HostedApp) throws -> CGFloat {
        try app.uncoveredGridFrame().maxY - app.cellFrame(ofItem: index).maxY
    }
    let distance = try distanceFromTop(app)

    for hasMessage in [false, true] {
        let model = PreviewFixtures.makeModel()
        model.sortError = hasMessage ? .failed : nil
        model.folderContents = app.model.folderContents
        model.selectedItemID = nil
        model.gridScrollRestore = BrowserScrollRestore(anchor: anchor, token: 1)
        let next = await HostedApp(model)
        defer { next.close() }
        #expect(model.gridScrollRestore == nil, "the position was used")
        #expect(try abs(distanceFromTop(next) - distance) < 1, "with a message: \(hasMessage)")
    }

    // The very start is a position too.
    try await app.scrollGrid(toEnd: false)
    let start = PreviewFixtures.makeModel()
    start.folderContents = app.model.folderContents
    start.selectedItemID = nil
    start.gridScrollRestore = BrowserScrollRestore(
        anchor: try #require(app.model.browserScrollAnchors[.grid]), token: 1
    )
    let again = await HostedApp(start)
    defer { again.close() }
    #expect(try again.showsWholeCell(ofItem: 0))
}

@MainActor
@Test func theWindowHasOneLabelMenuAndItIsAboutThePhoto() async throws {
    let app = await HostedApp(PreviewFixtures.makeModel())
    defer { app.close() }
    func labelMenus() throws -> [String] {
        try app.menus().keys.filter { $0.hasSuffix("label") }
    }
    // The folder has a red label, like the photo beach.jpg.
    try await app.select("clip.mkv")
    #expect(try labelMenus() == ["Purple label"])
    try await app.select(nil)
    #expect(try labelMenus() == ["No label"])
}

@MainActor
@Test func theToolbarKeepsStillAndCompleteInTheSmallestWindow() async throws {
    let models: [(String, AppModel)] = [
        ("idle", PreviewFixtures.makeModel()),
        ("nothing indexed", PreviewFixtures.makeNotIndexedModel()),
        ("indexing", PreviewFixtures.makeIndexingModel()),
        ("paused", PreviewFixtures.makeNotIndexedModel(job: .interrupted)),
        ("no volume", PreviewFixtures.makeNotIndexedModel(volume: .unavailable, job: .interrupted)),
    ]
    var details: Set<CGFloat> = []
    for (name, model) in models {
        let app = await HostedApp(model)
        defer { app.close() }
        let frames = try app.buttons()
        let more = try #require(frames["More Index Actions"], "\(name)")
        let button = try #require(frames["Index Details"], "\(name)")
        details.insert(button.minX - app.window.frame.minX)
        #expect(more.maxX <= button.minX, "\(name)")
        #expect(button.maxX <= app.window.frame.maxX, "\(name)")
        // Nothing moved to the menu that macOS makes for what has no room.
        let items = try #require(app.window.toolbar).items
        let allItems = items.filter { !$0.itemIdentifier.rawValue.contains("splitViewSeparator") }
        #expect(allItems.allSatisfy { $0.isVisible }, "\(name)")

        guard model.isIndexing else { continue }
        let progress = try #require(model.indexProgress)
        model.indexProgress = IndexProgress(
            finishedFolderCount: 1_234, foundFolderCount: 56_789, mediaCount: progress.mediaCount * 1_000
        )
        await app.settle()
        #expect(try app.buttons() == frames, "\(name): progress moves nothing")
    }
    #expect(details.count == 1, "the details stay in place: \(details)")
}

@MainActor
@Test func messagesStandBetweenTheToolbarAndThePhotos() async throws {
    let model = PreviewFixtures.makeFailedFoldersModel()
    model.catalogBackupStatus = PreviewFixtures.overdueCatalogBackupStatus
    model.finishedIndexing = nil
    model.indexingError = .failed
    model.folderListingError = .init(folderName: "Trips", reason: .timedOut)
    let app = await HostedApp(model, size: NSSize(width: 720, height: 800))
    defer { app.close() }
    let buttons = try app.buttons()
    let grid = try app.gridFrame()
    let toolbar = app.window.contentLayoutRect.maxY
    for name in ["Retry Failed Folders", "Dismiss Indexing Message", "Back Up Now", "Dismiss Folder Message"] {
        let button = app.window.convertFromScreen(try #require(buttons[name], "\(name)"))
        #expect(button.maxY <= toolbar, "\(name)")
        #expect(button.minY >= grid.maxY, "\(name)")
        #expect(button.maxX <= app.window.frame.width, "\(name)")
    }
    #expect(try app.showsWholeCell(ofItem: 0))
}

@MainActor
@Test func aMessageAboutAPhotoDoesNotMoveThePhotosWhenISelectAnother() async throws {
    let model = PreviewFixtures.makeModel()
    model.mediaActionError = .fileNotFound
    let app = await HostedApp(model, size: NSSize(width: 1_000, height: 700))
    defer { app.close() }
    let grid = try app.gridFrame()
    #expect(grid.maxY < app.window.contentLayoutRect.maxY)
    try await app.select("sunset.jpg")
    #expect(model.mediaActionError == .fileNotFound)
    #expect(try app.gridFrame() == grid)
}
#endif
