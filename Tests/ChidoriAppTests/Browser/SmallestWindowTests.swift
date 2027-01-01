// Scenarios: features/browsing/smallest-window.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

extension WindowTests {
    /// Whatever it shows, so that nothing changes its size.
    @Test func theWindowHasOneSmallestSize() {
        let withPanel = PreviewFixtures.makeModel()
        withPanel.showsRightPanel = true
        for model in [
            PreviewFixtures.makeModel(), withPanel, PreviewFixtures.makeNoRootModel(),
            PreviewFixtures.makeStartupFailureModel(),
        ] {
            let app = NSHostingController(rootView: AppShellView(model: model))
            #expect(app.sizeThatFits(in: .zero) == HostedApp.smallest)
        }
    }

    @Test func smallestWindowShowsAFullRowOfPhotos() async throws {
        let contents = try #require(PreviewFixtures.makeModel().folderContents)
        func show(_ state: IndexState, _ failure: FolderFailure?) throws -> AppModel {
            let model = PreviewFixtures.makeFailedFoldersModel()
            let folder = try #require(contents.folder)
            model.folderContents = OpenFolderContents(
                folder: try Folder(
                    id: folder.id,
                    volumeID: folder.volumeID,
                    parentID: folder.parentID,
                    path: folder.path,
                    indexState: state,
                    colorLabel: folder.colorLabel,
                    failure: failure
                ),
                snapshot: contents.snapshot,
                loadedItems: contents.loadedItems
            )
            return model
        }
        let cases: [(String, AppModel)] = [
            ("no problem", PreviewFixtures.makeModel()),
            ("a problem line", PreviewFixtures.makeFailedFoldersModel()),
            ("indexing", PreviewFixtures.makeIndexingModel()),
            ("a problem line and a stale folder", try show(.stale, nil)),
            ("a folder that took too long", try show(.stale, .timedOut)),
            ("a folder that can't be opened", try show(.stale, .permissionDenied)),
            ("a damaged folder", try show(.stale, .unreadable)),
        ]
        for (name, model) in cases {
            for showsPanel in [false, true] {
                model.showsRightPanel = showsPanel
                let app = await HostedApp(model)
                defer { app.close() }
                let height = try app.gridFrame().height
                #expect(try app.showsFullRow(), "\(name): the photos have \(height) points, panel: \(showsPanel)")
            }
        }
    }

    /// The thumbnails grow with the width, and so does the height of a row, up to 293
    /// points. These widths include the largest rows and those just before another
    /// column fits.
    @Test func aFullRowStaysAtEveryWidthOfALowWindow() async throws {
        let model = manyMessages()
        let app = await HostedApp(model)
        defer { app.close() }
        var highest: CGFloat = 0
        func check(_ width: Double, _ sidebar: String) async throws {
            let size = HostedApp.size(width: width, height: HostedApp.smallest.height)
            await app.resize(to: size)
            #expect(try app.gridFrame().maxX == size.width - (model.showsRightPanel ? 241 : 0))
            let cell = try app.cellFrame(ofItem: 0)
            let area = try app.uncoveredGridFrame()
            highest = max(highest, cell.height)
            #expect(try app.showsFullRow(), "\(cell.height) in \(area.height) points, \(width) wide, \(sidebar) sidebar")
            // The grid itself knows it too.
            let grid = try app.grid()
            let uncovered = PlaceKeeper.uncoveredRect(of: try #require(grid.enclosingScrollView))
            #expect(uncovered.maxY >= grid.convert(cell, from: nil).maxY, "\(width) wide, \(sidebar) sidebar")
            // The messages still have room for more than one of them.
            #expect(try #require(app.messageArea).frame.height > 100)
        }
        for width in [960.0, 980, 1_180] {
            try await check(width, "with")
        }
        model.showsRightPanel = true
        for width in [960.0, 981, 1_001, 1_021, 1_041, 1_060, 1_061] {
            try await check(width, "with")
        }
        try await app.toggleSidebar(photosStartAt: 0)
        for width in [960.0, 981, 1_001] {
            try await check(width, "without")
        }
        #expect(highest == 293, "the highest row was among them")
    }

    @Test func aFullRowStaysHoweverManyMessagesThereAre() async throws {
        let app = await HostedApp(manyMessages(showsPanel: true))
        defer { app.close() }
        #expect(try app.showsFullRow())
        #expect(try app.uncoveredGridFrame().height > app.window.contentLayoutRect.height / 2)

        // VoiceOver finds all of them, also those further down.
        let area = try #require(app.messageArea)
        // They don't shine through the window's title when they scroll.
        #expect(area.convert(area.bounds, to: nil).maxY <= app.window.contentLayoutRect.maxY)
        let names = [
            "Dismiss Label Message", "Dismiss Indexing Message", "Dismiss Check Message", "Dismiss Sort Message",
            "Dismiss Folder Message", "Dismiss Photo Message", "Try Again to Read Photos", "Dismiss Message about This Folder",
        ]
        let buttons = try app.buttons()
        for name in names {
            #expect(buttons.keys.contains(name), "\(name)")
        }

        // No message covers another one or its own buttons.
        let texts = try app.controls(["AXStaticText"]) { element in
            element.value(forKey: "accessibilityValue") as? String ?? ""
        }
        #expect(texts.count >= names.count)
        let frames = Array(texts.merging(buttons) { text, _ in text })
        for (index, one) in frames.enumerated() {
            for other in frames[..<index] {
                #expect(!one.value.insetBy(dx: 1, dy: 1).intersects(other.value), "\(one.key) and \(other.key)")
            }
        }

        // SwiftUI has a view for each control that Tab goes to with Keyboard
        // Navigation on. That is a setting of the whole Mac, so this goes there itself.
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let stops = all(area).filter { "\(type(of: $0))".contains("KeyViewProxy") }
        var reached: Set<String> = []
        for stop in stops + stops.reversed() {
            app.window.makeFirstResponder(stop)
            await app.settle()
            for (name, frame) in try app.focusedButtons() {
                reached.insert(name)
                let button = app.window.convertFromScreen(frame)
                #expect(button.minY >= (try app.barsEnd()), "\(name)")
                #expect(button.maxY <= app.window.contentLayoutRect.maxY, "\(name)")
            }
        }
        #expect(reached.isSuperset(of: names), "\(reached)")

        // In a higher window, there is room for all, and the photos get the rest.
        await app.resize(to: NSSize(width: 960, height: 1_200))
        #expect(area.contentView.bounds.height == area.documentView?.frame.height)

        // In between, the photos keep more than half of the height.
        await app.resize(to: NSSize(width: 960, height: 640))
        #expect(area.frame.height <= 256, "40 percent")
    }

    /// As when the NAS is having a bad day. Beside the right panel, they need more lines.
    private func manyMessages(showsPanel: Bool = false) -> AppModel {
        let model = PreviewFixtures.makeFailedFoldersModel(failure: .timedOut)
        model.showsRightPanel = showsPanel
        model.labelError = .failed
        model.sortError = .notChanged(.sorting)
        model.indexingError = .failed
        model.rescanError = .volumeDisconnected
        model.folderListingError = .init(folderName: "Trips", reason: .timedOut)
        model.mediaActionError = .fileNotFound
        model.mediaActionErrorItemName = "beach.jpg"
        return model
    }

    @Test(arguments: [false, true])
    func nothingEndsOutsideTheSmallestWindow(showsPanel: Bool) async throws {
        let model = PreviewFixtures.makeModel()
        model.showsRightPanel = showsPanel
        // The widest title below the photos.
        model.folderSortOrder = .dateModified
        let app = await HostedApp(model, size: NSSize(width: 1_440, height: 850))
        defer { app.close() }
        func check(_ moment: String) throws {
            let grid = try app.gridFrame()
            #expect(grid.minX == (try app.folderPaneWidth()), "\(moment)")
            #expect(grid.maxX == HostedApp.smallest.width - (showsPanel ? 241 : 0), "\(moment)")
            let slider = try app.controls(["AXSlider"])
            for (name, frame) in try app.buttons().merging(slider, uniquingKeysWith: { a, _ in a }) {
                #expect(app.window.convertFromScreen(frame).maxX <= HostedApp.smallest.width, "\(name) \(moment)")
            }
            // It could also end over the right panel or start under the sidebar.
            let column = try app.photoColumn()
            #expect(!showsPanel || column.end < HostedApp.smallest.width)
            let toolbar = try app.photoToolbar()
            #expect(toolbar.count == 4, "three menus and the slider: \(toolbar.keys)")
            for (name, frame) in toolbar {
                #expect(frame.minX >= column.start && frame.maxX <= column.end, "\(name) \(moment): \(frame) in \(column)")
            }
        }
        // As wide as the sidebar gets.
        try app.splitView().setPosition(1_000, ofDividerAt: 0)
        await app.settle()
        await app.resize(to: HostedApp.smallest)
        try check("after making the window smaller")
        try app.splitView().setPosition(260, ofDividerAt: 0)
        await app.settle()
        try app.splitView().setPosition(1_000, ofDividerAt: 0)
        await app.settle()
        try check("after dragging the sidebar's edge")
    }

    @Test func theProgressBelowTheTitleIsNotCutOff() async throws {
        let app = await HostedApp(PreviewFixtures.makeIndexingModel())
        defer { app.close() }
        func texts(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(texts)
        }
        // The widest digits. Next to the widest sidebar, they are enough for every
        // photo of the library in groups of 40.
        for (sidebar, finished, found) in [(260.0, 444_444, 888_888), (1_000, 44_444, 88_888)] {
            try app.splitView().setPosition(sidebar, ofDividerAt: 0)
            for isResumed in [false, true] {
                app.model.indexProgress = IndexProgress(
                    finishedFolderCount: finished, foundFolderCount: found, mediaCount: 3_500_000,
                    isResumed: isResumed
                )
                await app.settle()
                // The title and subtitle are in a view of the window beside its content.
                let window = try #require(app.window.contentView?.superview)
                let subtitle = try #require(texts(window).first { $0.stringValue == app.window.subtitle })
                #expect(subtitle.stringValue.contains(finished.formatted()))
                #expect(subtitle.stringValue.contains(found.formatted()))
                let needed = try #require(subtitle.cell).cellSize.width
                #expect(subtitle.frame.width >= needed, "“\(subtitle.stringValue)” beside \(sidebar) points")
            }
        }
    }

    @Test(arguments: [true, false])
    func aCheckChangesNothingInTheToolbar(isSomethingLeft: Bool) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(includePartialFolders: isSomethingLeft))
        defer { app.close() }
        let (buttons, subtitle) = (try app.buttons(), app.window.subtitle)
        for isAutomatic in [true, false] {
            app.model.shownCheck.isAutomatic = isAutomatic
            for status in [ChangeChecks.Status.running, .idle] {
                app.model.libraryWork.updateCheck(status)
                await app.settle()
                expectSameButtons(
                    try app.buttons(), as: buttons, "\(status), \(isAutomatic ? "automatic" : "asked for")")
                #expect(app.window.subtitle == subtitle)
            }
        }
    }

    @Test func filmstripMakesRoomForThePhotosInAShortWindow() async throws {
        // The smallest window has room for both, unless messages take much of it.
        let app = await HostedApp(manyMessages(showsPanel: true), size: NSSize(width: 960, height: 900))
        defer { app.close() }
        #expect(app.filmstrip != nil)

        // The last photo is out of view when the filmstrip starts at its beginning.
        try await app.select(try #require(app.model.folderContents?.items.last).displayName)
        await app.resize(to: HostedApp.smallest)
        #expect(app.filmstrip == nil)

        await app.resize(to: NSSize(width: 960, height: 900))
        let filmstrip = try #require(app.filmstrip)
        let last = try #require(app.model.folderContents).snapshot.count - 1
        #expect(app.selectedCells(in: filmstrip) == [last])
        let cell = try app.cellFrame(ofItem: last, in: filmstrip)
        #expect(filmstrip.convert(filmstrip.visibleRect, to: nil).contains(cell))
    }

    @Test func noButtonTitleIsCutOffInTheNarrowestWindow() async throws {
        let model = PreviewFixtures.makeModel()
        // It leaves the photos and their toolbar the least room.
        model.showsRightPanel = true
        // The widest titles: Date Modified, and a purple label for the video.
        model.folderSortOrder = .dateModified
        let app = await HostedApp(model)
        defer { app.close() }
        try await app.select("clip.mkv")
        let narrow = try app.buttons()
        let narrowSidebarEnd = app.window.frame.minX + (try app.folderPaneWidth())
        // Also with the widest sidebar.
        try app.splitView().setPosition(1_000, ofDividerAt: 0)
        await app.settle()
        let narrowest = try app.buttons()
        let sidebarEnd = app.window.frame.minX + (try app.folderPaneWidth())
        #expect(sidebarEnd > app.window.frame.minX + 260)

        // Wide enough for every title.
        await app.resize(to: NSSize(width: 1_440, height: 500))
        // A menu whose title is of another kind now has its own name again after an update.
        try await app.select(nil)
        try await app.select("clip.mkv")
        let wide = try app.buttons()

        #expect(narrowest.count == narrow.count)
        // Those of the smart collections in the sidebar. The heading is as wide as the sidebar.
        let inSidebar = narrow.filter { $0.value.maxX <= narrowSidebarEnd && $0.key != "Hide Sidebar" }
        #expect(Set(inSidebar.keys) == ["Hide Collections", "New Smart Collection or Collection Folder", "New Smart Collection…"])
        #expect(narrow["New Smart Collection…"]?.size == wide["New Smart Collection…"]?.size)
        let besidePhotos = narrow.filter { inSidebar[$0.key] == nil }
        #expect(besidePhotos.count >= 5)
        for (label, frame) in besidePhotos {
            var full = try #require(wide[label], "\(label) is missing in a wide window")
            // Only these words go, and next to the widest sidebar the symbol for sorting. The order
            // and the name of the color label stay whole.
            let word = label == "Sort order" ? "Sort: " : label.hasPrefix("Color label") ? " label" : ""
            let text = NSAttributedString(
                string: word, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
            full.size.width -= text.size().width.rounded(.up)
            // Of the rating, a symbol is left, or a star with the number.
            if label.hasPrefix("Rating") { full.size.width = 20 }
            let smallest = try #require(narrowest[label])
            #expect(frame.width >= full.width, "\(label)")
            if label == "Sort order" { full.size.width -= 25 }
            #expect(smallest.width >= full.width, "\(label) next to the widest sidebar")
            #expect(smallest.maxX <= app.window.frame.minX + HostedApp.smallest.width, "\(label) ends in the window")
            // The button that hides the sidebar is above it.
            #expect(smallest.minX >= sidebarEnd || label == "Hide Sidebar", "\(label) starts beside the sidebar")
        }
    }

    @Test func nothingMovesWhenAPhotoIsSelected() async throws {
        for size in [HostedApp.smallest, NSSize(width: 1_440, height: 900)] {
            let model = PreviewFixtures.makeModel()
            model.showsRightPanel = true
            let app = await HostedApp(model, size: size)
            defer { app.close() }
            try await app.select(nil)
            let grid = try app.gridFrame()
            let slider = try #require(try app.controls(["AXSlider"])["Thumbnail size"])
            for name in ["beach.jpg", "clip.mkv", "missing.jpg", "notes.xyz", nil] {
                try await app.select(name)
                #expect(try app.gridFrame() == grid, "\(name ?? "nothing") selected")
                #expect(try app.controls(["AXSlider"])["Thumbnail size"] == slider)
            }
        }
    }

    @Test func aLongerColorLabelDoesNotRearrangeTheControls() async throws {
        let model = PreviewFixtures.makeModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 960, height: 900))
        defer { app.close() }
        for width in [960.0, 1_140, 1_440] {
            await app.resize(to: NSSize(width: width, height: 900))
            // Red and purple.
            try await app.select("beach.jpg")
            let slider = try #require(try app.controls(["AXSlider"])["Thumbnail size"])
            let sort = try #require(try app.menus()["Filename"])
            func labelMiddle() throws -> CGFloat {
                let label = try #require(try app.element("AXMenuButton", hasPrefix: "Color label for"))
                return try #require(label.value(forKey: "accessibilityFrame") as? NSRect).midX
            }
            let red = try labelMiddle()
            try await app.select("clip.mkv")
            #expect(
                try app.controls(["AXSlider"])["Thumbnail size"] == slider,
                "photo label in a window of \(width)"
            )
            #expect(abs(try labelMiddle() - red) <= 1, "the label in a window of \(width)")
            // The frame that VoiceOver gets differs by a point after the first update.
            let updated = try #require(try app.menus()["Filename"])
            #expect(abs(updated.midX - sort.midX) <= 1 && abs(updated.midY - sort.midY) <= 1)
        }
    }

    @Test func selectedItemThatCannotBeReadIsNotCalledLoading() {
        func text(_ name: String?, selected: Int64?) -> String {
            LibrarySummaryText.itemName(name, selectedID: selected, unavailableIDs: [2])
        }
        #expect(text(nil, selected: nil) == "Nothing selected")
        #expect(text("beach.jpg", selected: 1) == "beach.jpg")
        #expect(text(nil, selected: 1) == "Loading…")
        #expect(text(nil, selected: 2) == "Unavailable")
    }

    @Test func folderPaneOpensAtItsIdealWidthAndKeepsMine() async throws {
        for width in [960.0, 1_440] {
            let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: width, height: 600))
            defer { app.close() }
            #expect(try app.folderPaneWidth() == 260)

            // What dragging its edge does.
            try app.splitView().setPosition(230, ofDividerAt: 0)
            await app.settle()
            #expect(try app.folderPaneWidth() == 230)
            await app.resize(to: NSSize(width: 1_000, height: 600))
            #expect(try app.folderPaneWidth() == 230)
            // Opening a folder or a status change updates the views around it.
            app.model.libraryWork.begin(.rescanningFolder)
            await app.settle()
            #expect(try app.folderPaneWidth() == 230)

            try app.splitView().setPosition(290, ofDividerAt: 0)
            await app.settle()
            #expect(try app.folderPaneWidth() == 290)
        }
    }
}
#endif
