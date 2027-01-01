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
        let photo = try cellFrame(ofItem: 2 * model.gridRow.columns)
        let title = try titleFrame(window.title).union(titleFrame(window.subtitle))
        try await scrollGrid(by: title.midY - photo.midY)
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
        let status = try titleField(window.subtitle)
        #expect(status.textColor == .labelColor, "\(moment)", sourceLocation: sourceLocation)
        #expect(status.allowsExpansionToolTips, "\(moment)", sourceLocation: sourceLocation)
        #expect(try titleField(window.title).allowsExpansionToolTips, "\(moment)", sourceLocation: sourceLocation)
    }

    /// Opens a folder with this name instead.
    func renameFolder(to name: String) async throws {
        let contents = try #require(model.folderContents)
        let folder = try #require(contents.folder)
        model.folderContents = OpenFolderContents(
            folder: try Folder(
                id: folder.id, volumeID: folder.volumeID, parentID: folder.parentID,
                path: try RelativePath(name), indexState: folder.indexState, lastCheckedAt: folder.lastCheckedAt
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
        let gray = try loadedThumbnail(.square, color: NSColor(white: 0.5, alpha: 1))
        for photos in PhotosBeneath.allCases + [nil] {
            let model = PreviewFixtures.makeModel()
            for number in 1...200 {
                model.thumbnails[Int64(10_000 + number)] = try photos?.thumbnail(number) ?? gray
            }
            let app = await HostedApp(model, size: NSSize(width: 1_100, height: 648))
            defer { app.close() }
            app.window.appearance = NSAppearance(named: appearance)
            try await app.showPhotos(200)
            app.window.isInFront = true
            try await app.scrollPhotosBehindTheTitle()
            let texts = [app.window.title, app.window.subtitle]
            let title = try app.titleFrame(app.window.title)
            try #require(try app.cellFrame(ofItem: 2 * app.model.gridRow.columns).intersects(title), "a photo is beneath it")
            let picture = try await app.window.picture(showing: texts.map(app.titleFrame))
            // Below the texts, from one end of the photos to the other: another photo can be beneath
            // each letter.
            let (toolbar, grid) = (app.window.contentLayoutRect.maxY, try app.gridFrame())
            let free = NSRect(x: grid.minX + 2, y: toolbar + 2, width: grid.width - 4, height: 5)
            for text in texts {
                let frame = try app.titleFrame(text)
                let contrast = min(picture.contrast(in: frame), picture.leastContrast(ofTextIn: frame, over: free))
                #expect(contrast >= 4.5, "“\(text)” has \(contrast) over \(photos?.rawValue ?? "gray") photos")
            }
        }
    }

    @Test(.likeOnTheMaintainersMac, arguments: [NSScroller.Style.overlay, .legacy])
    func thePhotosGoOnBeneathTheTitleAndTheButtonsStayAtTheRight(scrollBars: NSScroller.Style) async throws {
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
                let toolbar = app.window.contentLayoutRect.maxY
                #expect(photos.maxY == app.window.frame.height && photos.maxY > toolbar, "\(size)")
                // The bar that makes the title readable is as high as the toolbar, not higher.
                #expect(try app.strongBars(over: app.grid(), atTop: true) == [
                    NSRect(x: photos.minX, y: toolbar, width: photos.width, height: photos.maxY - toolbar)
                ], "\(size)")
                #expect(try photos.minX == app.folderPaneWidth() && photos.maxX == size.width, "not beneath the sidebar")
                #expect(try photos.minY < app.uncoveredGridFrame().minY, "they go on under their own toolbar")
                #expect(try app.showsWholeCell(ofItem: toEnd ? 399 : 0), "\(size)")
            }
            try await app.scrollGrid(toEnd: false)
            #expect(try app.window.contentLayoutRect.maxY - app.cellFrame(ofItem: 0).maxY == ThumbnailGridMetrics.gridInset)

            let title = try app.titleFrame(app.window.title)
            let status = try app.titleFrame(app.window.subtitle)
            #expect(title.minX == status.minX && title.minY >= status.maxY)
            #expect(try (0...20).contains(title.minX - app.folderPaneWidth()), "beside the sidebar")
            let buttons = try app.toolbarButtons()
            #expect(buttons.count == 4)
            #expect(buttons.values.allSatisfy { $0.minX > max(title.maxX, status.maxX) })
            #expect(try #require(buttons["Show Right Panel"]).maxX == size.width - 8, "\(size)")
        }
    }

    @Test func theStatusHasTheColorOfAllText() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        #expect(try app.titleField(app.window.subtitle).textColor == .labelColor)
        try await app.showPhotos(3)
        #expect(try app.titleField("3 photos").textColor == .labelColor)
    }

    /// Without a folder there is no status, and macOS makes the text for it later. In full
    /// screen, the toolbar is in a window of its own then. The test moves it there itself,
    /// because full screen would take over the display.
    @Test(arguments: [false, true])
    func aStatusThatAppearsLaterHasTheColorOfAllText(isFullScreen: Bool) async throws {
        let model = PreviewFixtures.makeModel()
        let contents = try #require(model.folderContents)
        model.folderContents = nil
        model.selectedSource = nil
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
        model.selectedSource = .folder(try #require(contents.folder).id)
        await app.settle()
        let place = isFullScreen ? other.contentView : nil
        #expect(try app.titleField(app.window.subtitle, in: place).textColor == .labelColor)
    }

    /// They keep their place below it, unlike when a message comes: that covers them.
    @Test(arguments: [0.0, 700])
    func thePhotosMoveAlongWithTheToolbarThatIHide(scrolled: Double) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_100, height: 648))
        defer { app.close() }
        try await app.showPhotos(400)
        try await app.scrollGrid(by: scrolled)
        let photo = try app.photosInView().range.lowerBound
        func distance() throws -> CGFloat { try app.window.contentLayoutRect.maxY - app.cellFrame(ofItem: photo).maxY }
        let (before, toolbar) = (try distance(), app.window.contentLayoutRect.maxY)
        for isVisible in [false, true] {
            app.window.toggleToolbarShown(nil)
            await app.settle()
            try #require((app.window.contentLayoutRect.maxY == toolbar) == isVisible)
            #expect(try distance() == before, "shown: \(isVisible)")
            #expect(try app.strongBars(over: app.grid(), atTop: true).map(\.minY) == [app.window.contentLayoutRect.maxY])
        }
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
        let status = try app.titleFrame(app.window.subtitle)
        let contrast = try await app.window.picture(showing: [status]).contrast(in: status)
        #expect(contrast >= 4.5, "\(contrast)")
    }

    /// Real full screen would take over the display, so this does what macOS could do on
    /// the way: it gives the status its gray again, and says that it is done.
    @Test(arguments: [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification])
    func theStatusStaysReadableAfterFullScreen(change: Notification.Name) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        let status = try app.titleField(app.window.subtitle)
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
        try #require(try app.titleField(app.window.subtitle).superview).superview?.addSubview(field)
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
        if isIndexing {
            model.libraryWork.end(.rescanningFolder)
        } else {
            model.libraryWork.begin(.rescanningFolder)
        }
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
            expectSameButtons(try app.toolbarButtons(), as: buttons, "turned on, \(time)")
            await app.setReduceMotion(false)
            expectSameButtons(try app.toolbarButtons(), as: buttons, "turned off, \(time)")
        }
        model.libraryWork.end(.indexing)
        model.libraryWork.end(.rescanningFolder)
        await app.settle()
        #expect(try app.movingSymbols().isEmpty, "done")
        expectSameButtons(
            try app.toolbarButtons().filter { $0.key == "Index Details" }, as: ["Index Details": details], "done")
    }

    @Test(.enabled("macOS draws no windows while the display sleeps") { PretendWindow.canBePictured })
    func withReduceMotionTheSymbolOfTheDetailsStaysWhileSomethingRuns() async throws {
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
        app.model.libraryWork.begin(.rescanningFolder)
        await app.settle()
        #expect(try await picture().largestDifference(from: idle, in: details) < 32)
    }

    @Test func aLongTitleIsShortenedAndCanStillBeRead() async throws {
        let model = PreviewFixtures.makeIndexingModel()
        for showsPanel in [false, true] {
            model.showsRightPanel = showsPanel
            let app = await HostedApp(model)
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
                expectSameButtons(try app.toolbarButtons(), as: buttons, "no button moves or goes away")
                #expect(buttons.count == 4)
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
