// Scenarios: features/browsing/library-window.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private extension HostedApp {
    /// The title or the status in the window's toolbar. macOS draws both, beside the
    /// window's content.
    ///
    /// - Parameter place: Where the toolbar is, if not in the window itself.
    func titleField(_ text: String, in place: NSView? = nil) throws -> NSTextField {
        let content = try #require(window.contentView)
        let frame = try #require(content.superview)
        return try #require(views(NSTextField.self, in: place ?? frame).first {
            $0.stringValue == text && !$0.isDescendant(of: content)
        }, "“\(text)”")
    }

    func titleFrame(_ text: String) throws -> NSRect {
        let field = try titleField(text)
        return field.convert(field.bounds, to: nil)
    }

    /// The buttons at the right of the window's toolbar, in the window, by their names.
    func toolbarButtons() throws -> [String: NSRect] {
        let views = try #require(window.toolbar).items.filter(\.isVisible).compactMap(\.view)
        return try controls(Self.buttonRoles, in: views)
            .filter { !$0.key.hasSuffix("Sidebar") }
            .mapValues(window.convertFromScreen)
    }

    /// Everything in the window that turns. macOS draws it with this view, also for
    /// SwiftUI's `ProgressView`.
    func movingSymbols() throws -> [NSProgressIndicator] {
        views(NSProgressIndicator.self, in: try #require(window.contentView?.superview))
            .filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    /// Scrolls until the third row of photos is behind the title, as far as it can be.
    func scrollPhotosBehindTheTitle() async throws {
        let scrollView = try #require(try grid().enclosingScrollView)
        let photo = try cellFrame(ofItem: 2 * model.gridRow.columns)
        let title = try titleFrame(window.title).union(titleFrame(window.subtitle))
        try scrollGrid(to: scrollView.contentView.bounds.minY + title.midY - photo.midY)
        await settle()
    }

    /// What View > Hide Toolbar and Show Toolbar do.
    func hideAndShowToolbar() async throws {
        let toolbar = try #require(window.toolbar)
        for isVisible in [false, true] {
            window.toggleToolbarShown(nil)
            await settle()
            try #require(toolbar.isVisible == isVisible)
        }
    }

    func expectReadableStatus(_ moment: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let status = try titleField("Indexed")
        #expect(status.textColor == .labelColor, "\(moment)", sourceLocation: sourceLocation)
        #expect(status.allowsExpansionToolTips, "\(moment)", sourceLocation: sourceLocation)
        #expect(try titleField(window.title).allowsExpansionToolTips, "\(moment)", sourceLocation: sourceLocation)
    }

    /// Opens a folder with this name instead.
    func renameFolder(to name: String) async throws {
        let contents = try #require(model.folderContents)
        let folder = contents.folder
        model.folderContents = OpenFolderContents(
            folder: Folder(
                id: folder.id, volumeID: folder.volumeID, parentID: folder.parentID,
                path: try RelativePath(name), indexState: folder.indexState
            ),
            snapshot: contents.snapshot, loadedItems: contents.loadedItems
        )
        await settle()
    }
}

extension WindowTests {
    @Test(
        .enabled("macOS draws no windows while the display sleeps") { PretendWindow.canBePictured },
        arguments: [NSAppearance.Name.aqua, .darkAqua]
    )
    func titleAndStatusAreReadableWhateverPhotosThereAre(appearance: NSAppearance.Name) async throws {
        for brightness in [1, 0.5, 0] {
            let model = PreviewFixtures.makeModel()
            let photo = try thumbnailData(.square, color: NSColor(white: brightness, alpha: 1))
            for id in 10_001...10_200 {
                model.thumbnailStates[Int64(id)] = .loaded(photo)
            }
            let app = await HostedApp(model, size: NSSize(width: 1_100, height: 648))
            defer { app.close() }
            app.window.appearance = NSAppearance(named: appearance)
            try await app.showPhotos(200)
            app.window.isInFront = true
            try await app.scrollPhotosBehindTheTitle()
            let texts = [app.window.title, app.window.subtitle]
            let picture = try await app.window.picture(showing: texts.map(app.titleFrame))
            for text in texts {
                let contrast = picture.contrast(in: try app.titleFrame(text))
                #expect(contrast >= 4.5, "“\(text)” has \(contrast) over photos with a brightness of \(brightness)")
            }
        }
    }

    @Test(arguments: [NSScroller.Style.overlay, .legacy])
    func thePhotosEndBelowTheTitleAndTheButtonsStayAtTheRight(scrollBars: NSScroller.Style) async throws {
        for size in [HostedApp.smallest, NSSize(width: 1_440, height: 848), NSSize(width: 2_560, height: 1_390)] {
            let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
            defer { app.close() }
            try await app.showPhotos(400)
            let scrollView = try #require(try app.grid().enclosingScrollView)
            scrollView.scrollerStyle = scrollBars
            await app.settle()
            for toEnd in [false, true] {
                try await app.scrollGrid(toEnd: toEnd)
                let photos = try app.gridFrame()
                #expect(photos.maxY == app.window.contentLayoutRect.maxY, "\(size)")
                #expect(try photos.minY < app.uncoveredGridFrame().minY, "they go on under their own toolbar")
                #expect(try app.showsWholeCell(ofItem: toEnd ? 399 : 0), "\(size)")
            }
            try await app.scrollGrid(toEnd: false)
            #expect(try app.gridFrame().maxY - app.cellFrame(ofItem: 0).maxY == ThumbnailGridMetrics.gridInset)

            let title = try app.titleFrame(app.window.title)
            let status = try app.titleFrame(app.window.subtitle)
            #expect(title.minX == status.minX && title.minY >= status.maxY)
            #expect(try (0...20).contains(title.minX - app.folderPaneWidth()), "beside the sidebar")
            let buttons = try app.toolbarButtons()
            #expect(buttons.count == 3)
            #expect(buttons.values.allSatisfy { $0.minX > max(title.maxX, status.maxX) })
            #expect(try #require(buttons["Index Details"]).maxX == size.width - 8, "\(size)")
        }
    }

    @Test func theStatusHasTheColorOfAllText() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        #expect(try app.titleField("Indexed").textColor == .labelColor)
        app.model.isRescanning = true
        await app.settle()
        #expect(try app.titleField("Checking for changes").textColor == .labelColor)
    }

    /// Without a folder there is no status, and macOS makes the text for it later. In full
    /// screen, the toolbar is in a window of its own then. The test moves it there itself,
    /// because full screen would take over the display.
    @Test(arguments: [false, true])
    func aStatusThatAppearsLaterHasTheColorOfAllText(isFullScreen: Bool) async throws {
        let model = PreviewFixtures.makeModel()
        let contents = try #require(model.folderContents)
        model.folderContents = nil
        model.selectedFolderID = nil
        let app = await HostedApp(model)
        defer { app.close() }
        #expect(app.window.subtitle == "")
        let other = NSWindow(contentRect: app.window.frame, styleMask: .borderless, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        if isFullScreen {
            let frame = try #require(app.window.contentView?.superview)
            let title = try app.titleField(app.window.title)
            let toolbar = try #require(frame.subviews.first { title.isDescendant(of: $0) })
            try #require(other.contentView).addSubview(toolbar)
        }
        model.folderContents = contents
        model.selectedFolderID = contents.folder.id
        await app.settle()
        let place = isFullScreen ? other.contentView : nil
        #expect(try app.titleField("Indexed", in: place).textColor == .labelColor)
    }

    /// macOS makes new texts for the toolbar when it comes back, in its own gray.
    @Test func theStatusStaysReadableWhenTheToolbarWasHidden() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        for time in 1...2 {
            try await app.hideAndShowToolbar()
            try app.expectReadableStatus("shown again, \(time)")
        }
        // SwiftUI could also give the window its toolbar only later, or another one.
        app.window.toolbar = NSToolbar()
        await app.settle()
        try app.expectReadableStatus("with another toolbar")
    }

    @Test(
        .enabled("macOS draws no windows while the display sleeps") { PretendWindow.canBePictured },
        arguments: [NSAppearance.Name.aqua, .darkAqua]
    )
    func theStatusKeepsItsContrastWhenTheToolbarWasHidden(appearance: NSAppearance.Name) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        app.window.appearance = NSAppearance(named: appearance)
        app.window.isInFront = true
        try await app.hideAndShowToolbar()
        let status = try app.titleFrame("Indexed")
        let contrast = try await app.window.picture(showing: [status]).contrast(in: status)
        #expect(contrast >= 4.5, "\(contrast)")
    }

    /// Real full screen would take over the display, so this does what macOS could do on
    /// the way: it gives the status its gray again, and says that it is done.
    @Test(arguments: [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification])
    func theStatusStaysReadableAfterFullScreen(change: Notification.Name) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        let status = try app.titleField("Indexed")
        status.textColor = .secondaryLabelColor
        status.allowsExpansionToolTips = false
        NotificationCenter.default.post(name: change, object: app.window)
        await app.settle()
        try app.expectReadableStatus(change.rawValue)
    }

    /// Such as a search field that nothing was typed into.
    @Test func withoutAStatusAnEmptyFieldInTheToolbarStaysAsItIs() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        let field = NSTextField(string: "")
        field.textColor = .systemRed
        try #require(try app.titleField("Indexed").superview).superview?.addSubview(field)
        app.window.title = ""
        app.window.subtitle = ""
        await app.settle()
        #expect(field.window === app.window)
        #expect(field.textColor == .systemRed)
        #expect(!field.allowsExpansionToolTips)
    }

    @Test(arguments: [true, false])
    func onlyTheSymbolOfTheDetailsMovesWhileSomethingRuns(isIndexing: Bool) async throws {
        let model = isIndexing ? PreviewFixtures.makeIndexingModel() : PreviewFixtures.makeModel()
        model.isRescanning = !isIndexing
        let app = await HostedApp(model)
        defer { app.close() }
        let buttons = try app.toolbarButtons()
        let details = try #require(buttons["Index Details"])
        for time in 1...2 {
            let moving = try app.movingSymbols()
            #expect(moving.count == 1, "\(time)")
            #expect(moving.allSatisfy { details.contains($0.convert($0.bounds, to: nil)) }, "\(time)")
            await app.setReduceMotion(true)
            #expect(try app.movingSymbols().isEmpty, "turned on, \(time)")
            #expect(try app.toolbarButtons() == buttons, "\(time)")
            await app.setReduceMotion(false)
            #expect(try app.toolbarButtons() == buttons, "\(time)")
        }
        model.isIndexing = false
        model.isRescanning = false
        await app.settle()
        #expect(try app.movingSymbols().isEmpty, "done")
        #expect(try app.toolbarButtons()["Index Details"] == details)
    }

    @Test(.enabled("macOS draws no windows while the display sleeps") { PretendWindow.canBePictured })
    func withReduceMotionAStillSymbolOfItsOwnSaysThatSomethingRuns() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        await app.setReduceMotion(true)
        app.window.isInFront = true
        let details = try #require(try app.toolbarButtons()["Index Details"])
        func picture() async throws -> WindowPicture {
            try #require(try app.movingSymbols().isEmpty)
            let picture = try await app.window.picture(showing: [details])
            #expect(picture.contrast(in: details) >= 4.5)
            return picture
        }
        // Two pictures of the same glass already differ a little, by up to 6 of 255.
        let idle = try await picture()
        #expect(try await picture().largestDifference(from: idle, in: details) < 32)
        app.model.isRescanning = true
        await app.settle()
        #expect(try await picture().largestDifference(from: idle, in: details) > 96)
    }

    @Test func aLongTitleIsShortenedAndCanStillBeRead() async throws {
        let model = PreviewFixtures.makeIndexingModel()
        for showsPanel in [false, true] {
            model.showsRightPanel = showsPanel
            let size = showsPanel ? NSSize(width: RightPanel.smallestWindowWidth, height: 500) : HostedApp.smallest
            let app = await HostedApp(model, size: size)
            defer { app.close() }
            for sidebar in [260.0, 0] {
                if sidebar == 0 {
                    try await app.toggleSidebar(photosStartAt: 0)
                }
                let buttons = try app.toolbarButtons()
                let name = String(repeating: "Trip to the mountains ", count: 12) + "2026"
                try await app.renameFolder(to: name)
                model.indexProgress = IndexProgress(
                    finishedFolderCount: .max, foundFolderCount: .max, mediaCount: .max, isResumed: true)
                await app.settle()
                #expect(app.window.title.hasPrefix(name))
                #expect(try app.toolbarButtons() == buttons, "no button moves or goes away")
                #expect(buttons.count == 3)
                for text in [app.window.title, app.window.subtitle] {
                    let field = try app.titleField(text)
                    let frame = try app.titleFrame(text)
                    #expect(buttons.values.allSatisfy { $0.minX >= frame.maxX })
                    #expect(field.lineBreakMode == .byTruncatingTail)
                    #expect(field.allowsExpansionToolTips, "the whole text is in the tooltip")
                }
            }
        }
    }
}
#endif
