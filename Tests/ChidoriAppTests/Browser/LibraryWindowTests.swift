// Scenarios: features/browsing/library-window.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor private let sizes = [HostedApp.smallest, NSSize(width: 1_440, height: 850)]

extension WindowTests {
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
        // The photos make room for it, and not the window.
        #expect(try app.gridFrame().width == 700)
        #expect(app.window.frame.width == 1_000)
    }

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

    @Test func theOpenFolderIsTheTitle() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        #expect(app.window.title.hasPrefix("Photos"))
        let photos = "\(try #require(app.model.folderContents).snapshot.count) photos"
        #expect(app.window.subtitle == photos)
        app.model.isRescanning = true
        await app.settle()
        #expect(app.window.subtitle == photos)
    }

    @Test func noPhotoIsCoveredAtRest() async throws {
        for size in sizes {
            let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
            defer { app.close() }
            try await app.showPhotos(200)
            #expect(try app.showsWholeCell(ofItem: 0), "opens with the first photo in \(size)")
            // The grid itself ends at the window's toolbar and goes on under its own.
            #expect(try app.gridFrame().maxY == app.window.contentLayoutRect.maxY)
            #expect(try app.gridFrame().minY < app.uncoveredGridFrame().minY)

            try await app.scrollGrid(toEnd: true)
            #expect(try app.showsWholeCell(ofItem: 199), "the end in \(size)")
            #expect(try !app.showsWholeCell(ofItem: 0))
            try await app.scrollGrid(toEnd: false)
            #expect(try app.showsWholeCell(ofItem: 0), "the start in \(size)")

            // Also once a message lies over them. I can scroll up as far as it covers.
            app.model.sortError = .notChanged(.sorting)
            await app.settle()
            #expect(try app.uncoveredGridFrame().maxY < app.window.contentLayoutRect.maxY)
            try await app.scrollGrid(toEnd: false)
            #expect(try app.showsWholeCell(ofItem: 0), "below a message in \(size)")
            app.model.sortError = nil
            await app.settle()
            #expect(try app.showsWholeCell(ofItem: 0), "once the message is gone in \(size)")
        }
    }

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
                let before = app.model.selectedItemID
                move(nil)
                await app.settle()
                let index = Int(try #require(app.model.selectedItemID)) - 10_001
                #expect(app.model.selectedItemID != before, "\(step) \(name)")
                #expect(try app.showsWholeCell(ofItem: index), "photo \(index), \(step) \(name)")
            }
        }
    }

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
            model.sortError = hasMessage ? .notChanged(.sorting) : nil
            model.folderContents = app.model.folderContents
            model.selection = MediaSelection()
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
        start.selection = MediaSelection()
        start.gridScrollRestore = BrowserScrollRestore(
            anchor: try #require(app.model.browserScrollAnchors[.grid]), token: 1
        )
        let again = await HostedApp(start)
        defer { again.close() }
        #expect(try again.showsWholeCell(ofItem: 0))
    }

    /// Hiding the sidebar puts more photos into a row, so all of them are in others.
    @Test func thePhotosStayInViewWhenTheirAreaGetsWiderOrNarrower() async throws {
        let size = NSSize(width: 1_440, height: 850)
        let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
        defer { app.close() }
        try await app.showPhotos(10_000)
        try app.scrollGrid(to: 200_000)
        await app.settle()
        let before = try app.photosInView()
        let first = before.range.lowerBound
        #expect(first > 5_000)
        func check(_ moment: String) throws {
            let now = try app.photosInView()
            #expect(now.range.contains(first), "photo \(first) is in \(now.range) \(moment)")
            #expect(abs(now.distance - before.distance) < 1, "\(moment)")
        }
        try await app.toggleSidebar(photosStartAt: 0)
        try check("without the sidebar")
        try await app.toggleSidebar(photosStartAt: 260)
        try check("with the sidebar")
        #expect(try app.photosInView().range == before.range, "ends where it began")
        await app.resize(to: HostedApp.smallest)
        try check("in the smallest window")
        await app.resize(to: size)
        try app.splitView().setPosition(210, ofDividerAt: 0)
        await app.settle()
        try check("with a narrower sidebar")
        #expect(app.model.browserScrollAnchors[.grid]?.itemID == Int64(10_001 + first), "and is remembered")

        // At either end, it stays at that end.
        for toEnd in [true, false] {
            try await app.scrollGrid(toEnd: toEnd)
            try await app.toggleSidebar(photosStartAt: 0)
            #expect(try app.showsWholeCell(ofItem: toEnd ? 9_999 : 0))
            try await app.toggleSidebar(photosStartAt: 210)
            #expect(try app.showsWholeCell(ofItem: toEnd ? 9_999 : 0))
        }
    }

    @Test func scrollingWhileTheSidebarSlidesIsKept() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 850))
        defer { app.close() }
        try await app.showPhotos(10_000)
        try app.scrollGrid(to: 200_000)
        await app.settle()
        let controller = try #require(try app.splitView().delegate as? NSSplitViewController)
        controller.toggleSidebar(nil)
        func hasMoved() -> Bool { (try? app.gridFrame().minX).map { $0 < 260 } == true }
        await waitUntil { hasMoved() || (try? app.splitView().inLiveResize) == true }
        if !hasMoved() { try app.slideSidebar(to: 130) }
        #expect(try app.gridFrame().minX < 260)
        try app.scrollGrid(to: 30_000)
        app.window.layoutIfNeeded()
        let first = try app.photosInView().range.lowerBound
        #expect(first < 2_000)
        try app.finishSliding()
        await waitUntil { (try? app.gridFrame().minX) == 0 }
        await app.settle()
        #expect(try app.photosInView().range.contains(first))
    }

    /// Another order puts other photos on screen without any scrolling. Those are the
    /// ones to keep then, also when the size changes after that.
    @Test func thePhotosThatStayAreTheOnesOnScreen() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 850))
        defer { app.close() }
        try await app.showPhotos(10_000)
        // The grid starts below the window's toolbar, which is 52 points high. So this shows
        // what 100,000 did while the photos went on under it.
        try app.scrollGrid(to: 100_052)
        await app.settle()

        let contents = try #require(app.model.folderContents)
        app.model.folderContents = OpenFolderContents(
            folder: try #require(contents.folder),
            snapshot: try MediaIDSnapshot(
                folderID: try #require(contents.folder).id, itemIDs: contents.snapshot.itemIDs.reversed()
            ),
            loadedItems: contents.loadedItems
        )
        app.model.folderSnapshotRevision += 1
        await app.settle()
        let reversed = try app.photosInView().range.lowerBound
        try await app.toggleSidebar(photosStartAt: 0)
        #expect(try app.photosInView().range.contains(reversed), "after sorting")

        app.model.thumbnailSize = ThumbnailGridMetrics.minimumSide
        await app.waitForChosenSize()
        #expect(try app.photosInView().range.contains(reversed), "after changing the size")
        try await app.toggleSidebar(photosStartAt: 260)
        #expect(try app.photosInView().range.contains(reversed), "after changing the size and the width")
    }

    @Test func onlyTheButtonThatStartsOrResumesIndexingIsBlue() async throws {
        let cases: [(AppModel, button: String?, isTinted: Bool)] = [
            (PreviewFixtures.makeNotIndexedModel(), "Choose Folders…", true),
            (PreviewFixtures.makeNotIndexedModel(job: .interrupted), "Resume Indexing", true),
            (PreviewFixtures.makeModel(), "Choose Folders…", true),
            (PreviewFixtures.makeModel(includePartialFolders: false), nil, false),
            (PreviewFixtures.makeIndexingModel(), "Pause Indexing", false),
            (PreviewFixtures.makeNotIndexedModel(volume: .unavailable), "Check Volume Again", false),
        ]
        for (model, button, isTinted) in cases {
            let app = await HostedApp(model)
            defer { app.close() }
            #expect(try app.buttons().keys.contains(button ?? "Check for Changes") == (button != nil))
            #expect(try app.tintedToolbarButtons() == [isTinted ? button : nil].compactMap(\.self), "\(button ?? "none")")
        }
    }

    @Test func theWindowHasOneLabelMenuAndItIsAboutThePhoto() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        func labelMenus() throws -> [String] {
            try app.menus().keys.filter { $0.hasSuffix("label") }
        }
        // The folder has a red label, like the photo beach.jpg.
        try await app.select("clip.mkv")
        #expect(try labelMenus() == ["Purple label"])
        try await app.select("beach.jpg")
        #expect(try app.buttons().keys.contains("Color label for beach.jpg"), "not Circle")
        try await app.select(nil)
        #expect(try labelMenus() == ["No label"])
        // VoiceOver reads their names and not those of the symbols in them.
        let names = try app.buttons().keys
        #expect(names.contains("Sort order"))
        #expect(names.contains("Item color label, nothing selected"))
    }

    @Test func theToolbarKeepsStillAndCompleteInTheSmallestWindow() async throws {
        let models: [(String, AppModel)] = [
            ("idle", PreviewFixtures.makeModel()),
            ("nothing indexed", PreviewFixtures.makeNotIndexedModel()),
            ("indexing", PreviewFixtures.makeIndexingModel()),
            ("paused", PreviewFixtures.makeNotIndexedModel(job: .interrupted)),
            ("automatic job paused", PreviewFixtures.makeNotIndexedModel(job: .interrupted, isAutomatic: true)),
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

    @Test func messagesStandBetweenTheToolbarAndTheFirstPhoto() async throws {
        let model = PreviewFixtures.makeFailedFoldersModel()
        model.labelError = .failed
        model.sortError = .notChanged(.sorting)
        model.finishedIndexing = nil
        model.indexingError = .failed
        model.folderListingError = .init(folderName: "Trips", reason: .timedOut)
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 960, height: 800))
        defer { app.close() }
        let buttons = try app.buttons()
        let first = try app.cellFrame(ofItem: 0)
        let column = try app.photoColumn()
        #expect(column.end < app.window.frame.width)
        let toolbar = app.window.contentLayoutRect.maxY
        for name in ["Dismiss Label Message", "Dismiss Indexing Message", "Dismiss Sort Message", "Dismiss Folder Message"] {
            let button = app.window.convertFromScreen(try #require(buttons[name], "\(name)"))
            #expect(button.maxY <= toolbar, "\(name)")
            #expect(button.minY >= first.maxY, "\(name)")
            // Beside the right panel, not over it.
            #expect(button.maxX <= column.end, "\(name): \(button) in \(column)")
        }
        #expect(try app.showsWholeCell(ofItem: 0))
    }

    @Test func aMessageAboutAPhotoDoesNotMoveThePhotosWhenISelectAnother() async throws {
        let model = PreviewFixtures.makeModel()
        model.mediaActionError = .fileNotFound
        let app = await HostedApp(model, size: NSSize(width: 1_000, height: 700))
        defer { app.close() }
        let grid = try app.gridFrame()
        #expect(try app.barsEnd() < app.window.contentLayoutRect.maxY)
        try await app.select("sunset.jpg")
        #expect(model.mediaActionError == .fileNotFound)
        #expect(try app.gridFrame() == grid)
    }

    @Test func aMessageAboutAPhotoNamesItAndEscapeDismissesIt() throws {
        let model = PreviewFixtures.makeModel()
        model.mediaActionError = .fileNotFound
        model.mediaActionErrorItemName = "beach.jpg"
        model.selectItem(nil)
        let window = OffscreenWindow(AppShellView(model: model))
        defer { window.close() }
        let message = try #require(model.mediaActionMessage)
        #expect(message.hasPrefix("“beach.jpg”: "))
        #expect(window.spokenNames(.staticText).contains("Problem: \(message)"))
        #expect(window.press(.escape))
        #expect(model.mediaActionError == nil)
    }

    /// The menus of the toolbars, the Photo menu and the View menu share their items.
    /// `NSHostingMenu` makes the same menu of them that macOS shows.
    @Test func theMenusCheckWhatIsSetAndChangeIt() async throws {
        var chosen: [ChidoriDomain.Label?] = []
        let labels = NSHostingMenu(rootView: ColorLabelMenuItems(
            text: .colors, isChecked: { $0 == .green }, onSelect: { chosen.append($0) }
        ))
        labels.update()
        #expect(labels.items.map(\.title)
            == ["No label", "Red label", "Yellow label", "Green label", "Blue label", "Purple label"])
        #expect(labels.items.filter { $0.state == .on }.map(\.title) == ["Green label"])
        func choose(_ item: NSMenuItem) throws {
            #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
        }
        try choose(labels.items[1])
        try choose(labels.items[0])
        await waitUntil { chosen.count == 2 }
        #expect(chosen == [.red, nil])

        let model = PreviewFixtures.makeModel()
        let sorting = NSHostingMenu(rootView: FolderSortMenuItems(model: model))
        sorting.update()
        let titles = sorting.items.map(\.title)
        for title in ["Filename", "Capture Date", "Date Modified", "Date Added", "Random", "Shuffle Settings…", "Reshuffle"] {
            #expect(titles.contains(title), "\(title)")
        }
        try choose(try #require(sorting.items.first { $0.title == "Capture Date" }))
        await waitUntil { model.folderSortOrder == .captureDate }
        #expect(model.folderSortOrder == .captureDate)
    }
}
#endif
