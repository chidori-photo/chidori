// Scenarios: features/browsing/smallest-window.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

extension WindowTests {
    @Test func theTestsUseTheSmallestWindow() {
        let app = NSHostingController(rootView: AppShellView(model: PreviewFixtures.makeModel()))
        #expect(app.sizeThatFits(in: .zero) == HostedApp.smallest)
    }

    @Test func smallestWindowShowsAFullRowOfPhotos() async throws {
        let contents = try #require(PreviewFixtures.makeModel().folderContents)
        func show(_ state: IndexState, _ failure: FolderFailure?) -> AppModel {
            let model = PreviewFixtures.makeFailedFoldersModel()
            let folder = contents.folder
            model.folderContents = OpenFolderContents(
                folder: Folder(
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
            ("a problem line and a stale folder", show(.stale, nil)),
            ("a folder that took too long", show(.stale, .timedOut)),
            ("a folder that can't be opened", show(.stale, .permissionDenied)),
            ("a damaged folder", show(.stale, .unreadable)),
        ]
        for (name, model) in cases {
            let app = await HostedApp(model)
            defer { app.close() }
            let height = try app.gridFrame().height
            #expect(try app.showsFullRow(), "\(name): the photos have \(height) points")
        }
    }

    @Test func filmstripMakesRoomForThePhotosInAShortWindow() async throws {
        // The smallest window has room for both, unless a message takes some of it.
        let app = await HostedApp(
            PreviewFixtures.makeFailedFoldersModel(), size: NSSize(width: 720, height: 900)
        )
        defer { app.close() }
        #expect(app.filmstrip != nil)

        // The last photo is out of view when the filmstrip starts at its beginning.
        try await app.select("sunset.jpg")
        await app.resize(to: HostedApp.smallest)
        #expect(app.filmstrip == nil)

        await app.resize(to: NSSize(width: 720, height: 900))
        let filmstrip = try #require(app.filmstrip)
        let last = try #require(app.model.folderContents).snapshot.count - 1
        #expect(filmstrip.selectionIndexPaths == [IndexPath(item: last, section: 0)])
        let cell = try app.cellFrame(ofItem: last, in: filmstrip)
        #expect(filmstrip.convert(filmstrip.visibleRect, to: nil).contains(cell))
    }

    @Test func noButtonTitleIsCutOffInTheNarrowestWindow() async throws {
        let model = PreviewFixtures.makeModel()
        // The widest titles: Capture Date, and a purple label for the video.
        model.folderSortOrder = .captureDate
        let app = await HostedApp(model)
        defer { app.close() }
        try await app.select("clip.mkv")
        let narrow = try app.buttons()
        // Also with the widest sidebar.
        try app.splitView().setPosition(340, ofDividerAt: 0)
        await app.settle()
        let narrowest = try app.buttons()
        let sidebarEnd = app.window.frame.minX + (try app.folderPaneWidth())
        #expect(sidebarEnd > app.window.frame.minX + 260)

        // Wide enough for every title.
        await app.resize(to: NSSize(width: 1_440, height: 500))
        let wide = try app.buttons()

        #expect(narrow.count >= 5)
        #expect(narrowest.count == narrow.count)
        for (label, frame) in narrow {
            let full = try #require(wide[label], "\(label) is missing in a wide window")
            let smallest = try #require(narrowest[label])
            #expect(frame.width >= full.width, "\(label)")
            #expect(smallest.width >= full.width, "\(label) next to the widest sidebar")
            #expect(smallest.maxX <= app.window.frame.minX + HostedApp.smallest.width, "\(label) ends in the window")
            // The button that hides the sidebar is above it.
            #expect(smallest.minX >= sidebarEnd || label == "Hide Sidebar", "\(label) starts beside the sidebar")
        }
    }

    @Test func nothingMovesWhenAPhotoIsSelected() async throws {
        for size in [HostedApp.smallest, NSSize(width: 1_440, height: 900)] {
            let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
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
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 720, height: 900))
        defer { app.close() }
        for width in [720.0, 900, 1_440] {
            await app.resize(to: NSSize(width: width, height: 900))
            // Red and purple.
            try await app.select("beach.jpg")
            let slider = try #require(try app.controls(["AXSlider"])["Thumbnail size"])
            let sort = try #require(try app.menus()["Filename"])
            try await app.select("clip.mkv")
            #expect(
                try app.controls(["AXSlider"])["Thumbnail size"] == slider,
                "photo label in a window of \(width)"
            )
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
        for width in [720.0, 1_440] {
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
            app.model.isRescanning = true
            await app.settle()
            #expect(try app.folderPaneWidth() == 230)

            try app.splitView().setPosition(320, ofDividerAt: 0)
            await app.settle()
            #expect(try app.folderPaneWidth() == 320)
        }
    }
}
#endif
