// Scenarios: features/browsing/loupe-view.feature, features/browsing/large-photos.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriApp

private let windowSize = NSSize(width: 1_200, height: 850)

@MainActor
private func openApp(
    _ loader: NumberedPhotoLoader = NumberedPhotoLoader(), photos: Int = 200, size: NSSize = windowSize,
    scrollBars: NSScroller.Style? = nil
) async throws -> HostedApp {
    let app = await HostedApp(try makeLoupeModel(loader), size: size, scrollBars: scrollBars)
    try await app.showNumberedPhotos(photos)
    return app
}

@MainActor
private extension HostedApp {
    /// From 1, like the names of the photos.
    var activeNumber: Int? { model.selection.activeID.map { Int($0) - 10_000 } }
    var selectedNumbers: [Int] { model.selection.itemIDs.map { Int($0) - 10_000 }.sorted() }

    func openLoupe(at number: Int) async throws {
        model.selectItem(Int64(10_000 + number))
        model.openLoupe()
        await waitUntil { self.largePhoto?.accessibilityLabel()?.hasPrefix("photo-\(number).jpg") == true }
        // Most tests go on to measure the layout.
        await settle()
    }

    func showsGrid() -> Bool {
        views(NSCollectionView.self).contains { $0.accessibilityLabel()?.hasPrefix("Items in") == true }
    }

    var menuItemsWithKeys: [String: String] {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        return Dictionary(menu.items.map { ($0.keyEquivalent, $0.title) }, uniquingKeysWith: { first, _ in first })
    }
}

extension WindowTests {
    @Test(arguments: ["Return", "Space", "double-click", "menu"])
    func aPhotoOpensInPlaceOfTheGrid(how: String) async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.click(2, in: try app.grid())
        switch how {
        case "Return": try await app.press(.returnKey)
        case "Space": try await app.press(.space)
        case "menu": try await app.choose("Loupe")
        default: try await app.click(2, in: try app.grid(), clickCount: 2)
        }
        await waitUntil { app.largePhoto != nil }
        // Asked before, because a failure prints all that is in the expression: 10,000 lines.
        let showsGrid = app.showsGrid()
        #expect(!showsGrid)
        #expect(app.filmstrip != nil)
        #expect(try app.folderPaneWidth() == 260)
        #expect(app.selectedNumbers == [3])
        #expect(app.window.firstResponder === app.largePhoto)
        await waitUntil { app.sharpNumber == 3 }
        // Nothing covers it.
        #expect(try app.largePhotoFrame().maxY <= app.window.contentLayoutRect.maxY)
        #expect(try app.largePhotoFrame().minX >= 260)
    }

    @Test func theViewMenuShowsTheKeys() async throws {
        let app = try await openApp()
        defer { app.close() }
        #expect(app.menuItemsWithKeys["g"] == "Grid")
        #expect(app.menuItemsWithKeys["e"] == "Loupe")
        #expect(app.menuItemsWithKeys["z"] == "Zoom to 100%")
        try await app.openLoupe(at: 1)
        try await app.choose("Zoom to 100%")
        #expect(app.menuItemsWithKeys["z"] == "Zoom to Fit")
    }

    @Test func withoutASelectionItOpensWhatISee() async throws {
        let app = try await openApp()
        defer { app.close() }
        try app.scrollGrid(to: 2_000)
        await app.settle()
        let first = try app.photosInView().range.lowerBound + 1
        try #require(first > 1)
        app.model.openLoupe()
        #expect(app.activeNumber == first)
        await waitUntil { app.largePhoto != nil }
    }

    @Test(arguments: ["Escape", "menu"], [NSScroller.Style.overlay, .legacy])
    func theGridComesBackAsItWas(how: String, scrollBars: NSScroller.Style) async throws {
        let app = try await openApp(scrollBars: scrollBars)
        defer { app.close() }
        // The selected photo is completely in view. Otherwise the grid would scroll to it.
        try app.scrollGrid(to: 2_082)
        await app.settle()
        // Rows are lower beside a permanent scroll bar, so the first one could still be cut off.
        try await app.scrollGrid(by: try app.photosInView().distance - 8)
        let before = try app.photosInView()
        let first = before.range.lowerBound
        try await app.click(first + 1, in: try app.grid())
        try await app.click(first + 3, in: try app.grid(), .command)
        let selection = app.model.selection
        try await app.press(.space)
        await waitUntil { app.largePhoto != nil }

        if how == "Escape" {
            try await app.press(.escape)
        } else {
            try await app.choose("Grid")
        }
        await waitUntil { app.largePhoto == nil && (try? app.photosInView().range) == before.range }
        #expect(app.model.selection == selection)
        #expect(abs(try app.photosInView().distance - before.distance) < 1)
        #expect(app.window.firstResponder === (try app.grid()))
    }

    @Test func theGridShowsThePhotoIWentTo() async throws {
        let app = try await openApp()
        defer { app.close() }
        for number in [200, 90, 1] {
            try await app.openLoupe(at: 100)
            app.model.selectItem(Int64(10_000 + number))
            try await app.press(.escape)
            await waitUntil { (try? app.showsWholeCell(ofItem: number - 1)) == true }
        }
        // Also just below the edge, where a part of it is in view.
        try await app.scrollGrid(toEnd: false)
        let last = try app.photosInView().range.upperBound + 1
        let hidden = try #require((1...20).map { last + $0 }.first { try !app.showsWholeCell(ofItem: $0 - 1) })
        try await app.openLoupe(at: 1)
        app.model.selectItem(Int64(10_000 + hidden))
        try await app.press(.escape)
        await waitUntil { (try? app.showsWholeCell(ofItem: hidden - 1)) == true }
    }

    /// The smallest window has no filmstrip that could take the keyboard.
    @Test func withNothingSelectedIStillGetBack() async throws {
        let app = try await openApp(size: HostedApp.smallest)
        defer { app.close() }
        try await app.openLoupe(at: 1)
        app.model.selectItem(nil)
        await waitUntil { app.largePhoto?.accessibilityLabel() == "No photo selected" }
        try await app.press(.escape)
        await waitUntil { app.showsGrid() }
    }

    @Test func anotherFolderOpensInTheGrid() async throws {
        let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: windowSize)
        defer { app.close() }
        app.model.openLoupe()
        await waitUntil { app.largePhoto != nil }
        let videos = try #require(PreviewFixtures.folderID(for: .videos, in: app.model.folderRows))
        await app.model.selectFolder(videos)
        #expect(app.model.loupe == nil)
    }

    @Test func anEmptyFolderHasNoLargePhoto() async throws {
        let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: windowSize)
        defer { app.close() }
        app.model.openLoupe()
        await waitUntil { app.largePhoto != nil }
        // As after a check, when all its photos were deleted on the NAS.
        let folder = try #require(app.model.folderContents?.folder)
        app.model.showFolderContents(FolderContents(
            folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: []), items: []))
        #expect(app.model.loupe == nil)
    }

    @Test func theArrowKeysFollowTheOrderOfTheView() async throws {
        let app = try await openApp(photos: 5)
        defer { app.close() }
        let contents = try #require(app.model.folderContents)
        app.model.folderContents = OpenFolderContents(
            folder: try #require(contents.folder),
            snapshot: try MediaIDSnapshot(
                folderID: try #require(contents.folder).id, itemIDs: [3, 1, 5, 2, 4].map { 10_000 + $0 }),
            loadedItems: contents.loadedItems
        )
        app.model.folderSnapshotRevision += 1
        try await app.openLoupe(at: 1)
        var seen: [Int?] = []
        for _ in 1...4 {
            try await app.press(.right)
            seen.append(app.activeNumber)
            #expect(app.selectedNumbers.count == 1)
        }
        #expect(seen == [5, 2, 4, 4], "it stops at the end")
        await waitUntil { app.sharpNumber == 4 }
        for _ in 1...5 { try await app.press(.left) }
        #expect(app.activeNumber == 3)
        await waitUntil { app.sharpNumber == 3 }
        // The filmstrip follows, and its keys do the same.
        let filmstrip = try #require(app.filmstrip)
        await waitUntil { app.selectedCells(in: filmstrip) == [0] }
        app.window.makeFirstResponder(filmstrip)
        try await app.press(.right)
        #expect(app.activeNumber == 1)
        try await app.press(.escape)
        await waitUntil { app.showsGrid() }
        #expect(app.selectedNumbers == [1])
    }

    @Test func theArrowKeysStayWithinSeveralSelectedPhotos() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.openLoupe(at: 7)
        for number in [2, 20] { app.model.toggleItem(Int64(10_000 + number)) }
        await app.settle()
        var seen: [Int?] = []
        for key in [HostedApp.Key.right, .right, .left, .left, .left] {
            try await app.press(key)
            seen.append(app.activeNumber)
        }
        #expect(seen == [20, 20, 7, 2, 2])
        #expect(app.selectedNumbers == [2, 7, 20])
        try await app.choose("Next Photo")
        #expect(app.activeNumber == 7 && app.selectedNumbers == [2, 7, 20])
        try await app.choose("Last Photo")
        #expect(app.selectedNumbers == [200])
        await waitUntil { app.sharpNumber == 200 }
        // In the grid, the same key leaves the selection.
        try await app.press(.escape)
        app.model.toggleItem(10_002)
        await app.settle()
        try await app.choose("Previous Photo")
        #expect(app.selectedNumbers == [199])
    }

    @Test func keysGoToWhatHasTheKeyboard() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.openLoupe(at: 1)
        let letter = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: app.window.windowNumber, context: nil, characters: "g",
            charactersIgnoringModifiers: "g", isARepeat: false, keyCode: 5))
        var runs = 0
        SelectionMenuItems.ifForPhotos(event: letter) { runs += 1 }
        #expect(runs == 1, "the large photo has the keyboard")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(field)
        app.window.makeFirstResponder(field)
        SelectionMenuItems.ifForPhotos(event: letter) { runs += 1 }
        #expect(runs == 1)
        #expect(field.currentEditor()?.string == "g")

        // Another window, such as the settings.
        let other = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100),
                             styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let elsewhere = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: other.windowNumber, context: nil, characters: "g",
            charactersIgnoringModifiers: "g", isARepeat: false, keyCode: 5))
        SelectionMenuItems.ifForPhotos(event: elsewhere) { runs += 1 }
        #expect(runs == 1)
    }

    @Test func theSharpPhotoTakesThePlaceOfItsThumbnail() async throws {
        let loader = NumberedPhotoLoader()
        let gate = AppTestGate()
        defer { gate.open() }
        loader.block(with: gate)
        // Smaller than the photo at any resolution, so the photo isn't enlarged.
        let app = try await openApp(loader, size: NSSize(width: 760, height: 700))
        defer { app.close() }
        for number in 1...3 {
            app.model.thumbnails[Int64(10_000 + number)] = PreviewFixtures.loadedThumbnail(seed: 1)
        }
        try await app.openLoupe(at: 1)
        #expect(app.drawnImage?.width == 320, "the thumbnail")
        let before = try app.largePhotoFrame()
        #expect(before.width > 320)
        gate.open()
        await waitUntil { app.sharpNumber == 1 }
        await app.settle()
        let after = try app.largePhotoFrame()
        for (old, new) in [(before.minX, after.minX), (before.minY, after.minY),
                           (before.width, after.width), (before.height, after.height)] {
            #expect(abs(old - new) <= 1)
        }
        // Each pixel of the photo is one of the display.
        #expect(app.drawnImage?.width == Int((after.width * app.window.backingScaleFactor).rounded()))
    }

    @Test(arguments: [1, 2] as [CGFloat])
    func itFollowsTheResolutionOfTheDisplay(scale: CGFloat) async throws {
        let loader = NumberedPhotoLoader()
        let model = try makeLoupeModel(loader)
        model.openLoupe()
        let contents = try #require(model.folderContents)
        try #require(model.loupe != nil)
        let window = OffscreenWindow(
            LoupeView(model: model, contents: contents).environment(\.displayScale, scale),
            width: 600, height: 500)
        defer { window.close() }
        let box = try #require(PixelSize(width: Int(600 * scale), height: Int(500 * scale)))
        await waitUntil { loader.decodedSizes.contains(.fit(box)) }
    }

    /// What changes the photos before and after the one shown, but not that one.
    enum NeighborChange: CaseIterable {
        case theirDetailsArrive, othersAreSelected
    }

    @Test(arguments: NeighborChange.allCases, [false, true])
    func onlyOtherNeighborsDoNotReadThePhotoAgain(change: NeighborChange, isZoomed: Bool) async throws {
        func names(_ numbers: [Int]) -> [String] { numbers.map { "photo-\($0).jpg" } }
        let loader = NumberedPhotoLoader()
        let gate = AppTestGate()
        defer { gate.open() }
        // The whole photo has fewer pixels here than at 100%, at any resolution.
        let app = try await openApp(loader, size: NSSize(width: 760, height: 700))
        defer { app.close() }
        let loadedItems = try #require(app.model.folderContents).loadedItems
        let details = try [4, 6].map { try #require(loadedItems[Int64(10_000 + $0)]) }
        if change == .theirDetailsArrive {
            details.forEach { loadedItems.remove($0.id) }
        }
        var expected = [5]
        if isZoomed {
            try await app.openLoupe(at: 5)
            expected += change == .theirDetailsArrive ? [] : [6, 4]
            await waitUntil { app.sharpNumber == 5 && loader.reads == names(expected) }
            loader.block(with: gate)
            try await app.press(.space)
            expected.append(5)
        } else {
            loader.block(with: gate)
            try await app.openLoupe(at: 5)
        }
        await waitUntil { loader.reads == names(expected) }

        switch change {
        case .theirDetailsArrive: app.model.showReadItems(details)
        case .othersAreSelected: [2, 9].forEach { app.model.toggleItem(Int64(10_000 + $0)) }
        }
        await app.settle()
        // Answered only after what the view has asked for by now.
        _ = await app.model.environment?.largePhotos.callCount
        gate.open()
        expected += change == .theirDetailsArrive ? [6, 4] : [9, 2]
        await waitUntil {
            app.sharpNumber == 5 && loader.reads.last == names(expected).last
                && (app.drawnImage?.width == NumberedPhotoLoader.fullSize.width) == isZoomed
        }
        #expect(loader.reads == names(expected))
    }

    @Test func aNewThumbnailOrOtherDetailsDoNotSearchTheFolderAgain() async throws {
        let loader = NumberedPhotoLoader()
        let gate = AppTestGate()
        defer { gate.open() }
        loader.block(with: gate)
        let model = try makeLoupeModel(loader)
        let contents = try #require(model.folderContents)
        let photo = try #require(contents.items.first { $0.displayName == "beach.jpg" })
        model.selectItem(photo.id)
        model.thumbnails.removeAll()
        model.loupe = LoupeState()
        let search = LoupeNeighborSearch()
        let window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
            styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(
            rootView: VStack {
                LoupeView(model: model, contents: contents, neighborSearch: search)
                GridToolbar(model: model, neighborSearch: search)
            })
        func shown() -> LoupePhotoView? {
            func find(_ view: NSView) -> LoupePhotoView? {
                view as? LoupePhotoView ?? view.subviews.lazy.compactMap(find).first
            }
            window.layoutIfNeeded()
            let shown = window.contentView.flatMap(find)
            shown?.displayIfNeeded()
            return shown
        }
        await waitUntil { shown()?.accessibilityLabel()?.hasPrefix("beach.jpg") == true }

        // Each change is seen in the window, so the view was built again for it.
        for seed in [1, 2, 3] as [Int64] {
            let thumbnail = PreviewFixtures.loadedThumbnail(seed: seed)
            guard case .loaded(let decoded) = thumbnail else {
                Issue.record("not loaded")
                return
            }
            model.thumbnails[photo.id] = thumbnail
            await waitUntil { shown()?.drawnImage === decoded.cgImage }
        }
        await model.chooseSelectedItemLabel(.purple)
        await waitUntil { shown()?.accessibilityLabel()?.hasSuffix("Purple label") == true }
        #expect(search.count == 1, "the toolbar doesn't look for the photo either")
    }

    @Test func theNeighborsFollowTheOrderAndTheSelection() async throws {
        let loader = NumberedPhotoLoader()
        let app = try await openApp(loader, photos: 9)
        defer { app.close() }
        func names(_ numbers: [Int]) -> [String] { numbers.map { "photo-\($0).jpg" } }
        try await app.openLoupe(at: 5)
        await waitUntil { loader.reads == names([5, 6, 4]) }

        let contents = try #require(app.model.folderContents)
        app.model.folderContents = OpenFolderContents(
            folder: try #require(contents.folder),
            snapshot: try MediaIDSnapshot(
                folderID: try #require(contents.folder).id, itemIDs: [1, 2, 5, 9, 3, 4, 6, 7, 8].map { 10_000 + $0 }),
            loadedItems: contents.loadedItems
        )
        app.model.folderSnapshotRevision += 1
        await waitUntil { loader.reads == names([5, 6, 4, 9, 2]) }

        app.model.toggleItem(10_008)
        await waitUntil { loader.reads == names([5, 6, 4, 9, 2, 8]) }
        #expect(app.activeNumber == 5)
    }

    /// Inside a view of AppKit's, SwiftUI can build the large photo again for a change of the model
    /// before it gets the new order from the views around it.
    @Test func theNeighborsFollowAnOrderThatArrivesAfterItsRevision() async throws {
        let model = try makeLoupeModel(NumberedPhotoLoader())
        let before = try #require(model.folderContents)
        let ids = before.snapshot.itemIDs
        try #require(ids.count > 3)
        model.selectItem(ids[1])
        let search = LoupeNeighborSearch()
        #expect(search.neighbors(in: before, of: model) == (ids[2], ids[0]))

        let folder = try #require(before.folder)
        let after = OpenFolderContents(
            folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: ids.reversed()),
            loadedItems: before.loadedItems)
        model.folderContents = after
        model.folderSnapshotRevision += 1
        #expect(search.neighbors(in: before, of: model) == (ids[2], ids[0]))
        #expect(search.neighbors(in: after, of: model) == (ids[0], ids[2]))
        #expect(search.neighbors(in: after, of: model) == (ids[0], ids[2]))
        #expect(search.count == 2, "each order is searched once")
    }

    @Test func goingToAnotherPhotoEndsTheReadAtOnce() async throws {
        let loader = NumberedPhotoLoader()
        let gate = AppTestGate()
        defer { gate.open() }
        loader.block(with: gate)
        let app = try await openApp(loader)
        defer { app.close() }
        try await app.openLoupe(at: 5)
        await waitUntil { loader.reads == ["photo-5.jpg"] }
        try await app.press(.right)
        // Only one photo is read at a time, and the gate is still closed.
        await waitUntil { loader.reads == ["photo-5.jpg", "photo-6.jpg"] }
        gate.open()
        await waitUntil { app.sharpNumber == 6 }
    }

    @Test func zoomingShowsEveryPixelAndTheWholePhotoAgain() async throws {
        // At 100%, the photo is larger than this window at any resolution.
        let app = try await openApp(size: NSSize(width: 760, height: 700))
        defer { app.close() }
        try await app.openLoupe(at: 1)
        await waitUntil { app.sharpNumber == 1 }
        await app.settle()
        let fitting = try app.largePhotoFrame()
        let full = NumberedPhotoLoader.fullSize
        func press(_ how: String) async throws {
            switch how {
            case "Space": try await app.press(.space)
            case "click": try await app.useMouse(from: NSPoint(x: fitting.midX, y: fitting.midY))
            default: try await app.choose(app.model.loupe?.level == .full ? "Zoom to Fit" : "Zoom to 100%")
            }
        }
        for how in ["Space", "click", "menu"] {
            try await press(how)
            await waitUntil { app.drawnImage?.width == full.width }
            #expect(try app.largePhotoFrame().width == CGFloat(full.width) / app.window.backingScaleFactor, "\(how)")
            try await press(how)
            await waitUntil { app.drawnImage?.width != full.width }
            #expect(try app.largePhotoFrame() == fitting, "\(how)")
        }
    }

    @Test func smallPhotosAreEnlargedUnlessITurnThatOff() async throws {
        // The photo has room in this window at any resolution.
        let app = try await openApp(size: NSSize(width: 2_600, height: 1_900))
        defer { app.close() }
        try await app.openLoupe(at: 1)
        await waitUntil { app.sharpNumber == 1 }
        await app.settle()
        let photo = try #require(app.largePhoto)
        let area = try #require(photo.enclosingScrollView).frame.size
        let enlarged = photo.frame.size
        let own = CGFloat(NumberedPhotoLoader.fullSize.width) / app.window.backingScaleFactor
        #expect(enlarged.width > own)
        #expect(abs(enlarged.width - area.width) < 1 || abs(enlarged.height - area.height) < 1)
        #expect(enlarged.width <= area.width && enlarged.height <= area.height, "nothing is cut off")
        #expect(abs(enlarged.width / enlarged.height - 4.0 / 3) < 0.001)
        #expect(photo.cursor == .zoomOut, "100% is smaller")

        try await app.press(.space)
        await waitUntil { photo.frame.width == own }
        try await app.press(.space)
        await waitUntil { photo.frame.size == enlarged }
        try await app.choose("Enlarge Small Photos")
        await waitUntil { photo.frame.width == own }
        #expect(photo.cursor == .zoomIn)
        try await app.choose("Enlarge Small Photos")
        await waitUntil { photo.frame.size == enlarged }
    }

    @Test(arguments: PreferredScrollBars.all)
    func zoomingKeepsWhatIClickedUnderThePointer(scrollBars: NSScroller.Style) async throws {
        // Low enough that the zoomed photo is higher than its area and can be dragged. The area
        // is the same for either, or the click could leave less than 30 points to the photo's edge.
        let height = 600 + HostedApp.spaceForScrollBar(scrollBars)
        let app = try await openApp(size: NSSize(width: 760, height: height), scrollBars: scrollBars)
        defer { app.close() }
        try await app.openLoupe(at: 1)
        await waitUntil { app.sharpNumber == 1 }
        await app.settle()
        func place(_ point: NSPoint) throws -> NSPoint {
            let frame = try app.largePhotoFrame()
            return NSPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
        }
        let fitting = try app.largePhotoFrame()
        let point = NSPoint(x: fitting.minX + fitting.width * 0.4, y: fitting.minY + fitting.height * 0.6)
        let before = try place(point)
        try await app.useMouse(from: point)
        let after = try place(point)
        #expect(abs(before.x - after.x) < 0.005 && abs(before.y - after.y) < 0.005)
        #expect(try app.largePhotoFrame().width > fitting.width)

        let start = try app.largePhotoFrame()
        try await app.useMouse(from: point, to: NSPoint(x: point.x + 30, y: point.y - 20))
        let dragged = try app.largePhotoFrame()
        #expect(abs(dragged.minX - start.minX - 30) < 1)
        #expect(abs(dragged.minY - start.minY + 20) < 1)
        #expect(app.model.loupe?.level == .full, "dragging isn't a click")
        // No further than to the edge of the photo.
        try await app.useMouse(from: point, to: NSPoint(x: point.x + 5_000, y: point.y))
        let area = try #require(app.largePhoto?.enclosingScrollView)
        #expect(abs(try app.largePhotoFrame().minX - area.convert(area.bounds, to: nil).minX) < 1)
    }

    @Test func thePhotoStaysInTheMiddleWhenTheWindowGetsAnotherSize() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.openLoupe(at: 1)
        for size in [HostedApp.smallest, NSSize(width: 1_500, height: 700)] {
            await app.resize(to: size)
            let area = try #require(app.largePhoto?.enclosingScrollView)
            let frame = try app.largePhotoFrame()
            let whole = area.convert(area.bounds, to: nil)
            #expect(whole.insetBy(dx: -1, dy: -1).contains(frame), "\(size)")
            #expect(abs(frame.midX - whole.midX) <= 1 && abs(frame.midY - whole.midY) <= 1, "\(size)")
        }
    }

    @Test func resizingTheWindowLoadsThePhotoOnlyAtTheEnd() async throws {
        let loader = NumberedPhotoLoader()
        let app = try await openApp(loader)
        defer { app.close() }
        try await app.openLoupe(at: 1)
        await waitUntil { app.sharpNumber == 1 && loader.reads.contains("photo-2.jpg") }
        await app.settle()
        let before = Set(loader.decodedSizes)
        let width = try app.largePhotoFrame().width
        let area = try #require(app.largePhoto?.enclosingScrollView)
        // What macOS calls while the user drags the edge of the window.
        area.viewWillStartLiveResize()
        await app.resize(to: NSSize(width: 800, height: 700))
        #expect(try app.largePhotoFrame().width < width, "the photo in memory gets smaller")
        #expect(Set(loader.decodedSizes) == before)
        area.viewDidEndLiveResize()
        await waitUntil { Set(loader.decodedSizes) != before }
    }

    /// AppKit slides the sidebar as it resizes a window: in steps, between the same two
    /// calls.
    @Test func slidingTheSidebarLoadsThePhotoOnlyAtTheEnd() async throws {
        let loader = NumberedPhotoLoader()
        let app = try await openApp(loader)
        defer { app.close() }
        try await app.openLoupe(at: 1)
        await waitUntil { app.sharpNumber == 1 && loader.reads.contains("photo-2.jpg") }
        await app.settle()
        let before = Set(loader.decodedSizes)
        let area = try #require(app.largePhoto?.enclosingScrollView)
        var widths: Set<CGFloat> = []
        area.postsFrameChangedNotifications = true
        let observer = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: area, queue: nil
        ) { _ in
            // AppKit changes its views on the main thread only.
            MainActor.assumeIsolated { _ = widths.insert(area.frame.width) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let controller = try #require(try app.splitView().delegate as? NSSplitViewController)
        controller.toggleSidebar(nil)
        await waitUntil { area.inLiveResize || widths.count > 1 }
        // Another size while it slides, and time to load the photo for it too early.
        await app.resize(to: NSSize(width: windowSize.width - 50, height: windowSize.height))
        // With a display, AppKit slides it alone. That can be over by now, and if the Mac was busy, it
        // skipped all steps between the first and the last.
        let isStillSliding = area.inLiveResize
        if isStillSliding {
            for width in [200.0, 100] { try app.slideSidebar(to: width) }
            try app.finishSliding()
        }
        await waitUntil { app.drawnImage != nil && Set(loader.decodedSizes) != before && !area.inLiveResize }
        await app.settle()
        #expect(widths.count > (isStillSliding ? 2 : 1), "it slides")
        #expect(area.convert(area.bounds, to: nil).minX <= 4, "beside the edge of the window")
        let scale = app.window.backingScaleFactor
        let box = try #require(PixelSize(width: Int(area.frame.width * scale), height: Int(area.frame.height * scale)))
        #expect(Set(loader.decodedSizes).subtracting(before) == [.fit(box)])
    }

    @Test func goingBackFreesTheMemory() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.openLoupe(at: 1)
        await waitUntil { app.sharpNumber == 1 }
        let photos = try #require(app.model.environment).largePhotos
        try await app.press(.escape)
        // The view asks for it in a task, so this waits for that.
        let end = ContinuousClock.now + hangLimit
        while await photos.cachedBytes > 0, ContinuousClock.now < end { await Task.yield() }
        #expect(await photos.cachedBytes == 0)
    }

    @Test(arguments: [LargePhotoError.missing, .damaged, .disconnected, .tooSlow, .noMemory])
    func aPhotoThatCannotBeShownKeepsItsThumbnailAndSaysWhy(error: LargePhotoError) async throws {
        let loader = NumberedPhotoLoader()
        loader.fail("photo-2.jpg", with: error)
        let app = try await openApp(loader)
        defer { app.close() }
        app.model.thumbnails[10_002] = PreviewFixtures.loadedThumbnail(seed: 2)
        try await app.openLoupe(at: 2)
        let message = try #require(LoupeText.messageBelowPhoto(for: error))
        func isBelowThePhoto() throws -> Bool {
            let text = try app.controls(["AXStaticText"], named: {
                $0.value(forKey: "accessibilityValue") as? String ?? ""
            })[message]
            return try text.map { try app.window.convertFromScreen($0).maxY <= app.largePhotoFrame().minY + 1 } ?? false
        }
        await waitUntil { (try? isBelowThePhoto()) == true && app.drawnImage?.width == 320 }
        try await app.press(.right)
        await waitUntil { app.sharpNumber == 3 }
        #expect(try !app.texts().contains(message))
    }

    /// In the smallest window, between the widest sidebar there and the right panel.
    @Test(arguments: [LargePhotoError.missing, .disconnected, .tooSlow, .unreadable, .damaged, .tooLarge, .noMemory])
    func theLineBelowThePhotoIsNotCutOff(error: LargePhotoError) async throws {
        let loader = NumberedPhotoLoader()
        loader.fail("photo-2.jpg", with: error)
        let app = try await openApp(loader, size: HostedApp.smallest)
        defer { app.close() }
        try await app.resizePhotos(to: HostedApp.narrowestPhotos, height: HostedApp.smallest.height)
        try await app.openLoupe(at: 2)
        let message = try #require(LoupeText.messageBelowPhoto(for: error))
        await waitUntil { (try? app.texts().contains(message)) == true }
        await app.settle()
        let text = app.window.convertFromScreen(try #require(try app.textFrames()[message]))
        let needed = NSAttributedString(
            string: message, attributes: [.font: NSFont.preferredFont(forTextStyle: .callout)]
        ).boundingRect(with: NSSize(width: text.width + 1, height: .infinity), options: .usesLineFragmentOrigin)
        #expect(text.height >= needed.height.rounded(.down), "\(text.size) for \(needed.size)")
        let column = try app.photoColumn()
        #expect(text.minX >= column.start + 16)
        let button = try app.buttons()["Try Again"].map(app.window.convertFromScreen)
        #expect((button != nil) == LoupeText.canTryAgain(after: error))
        #expect((button ?? text).maxX <= column.end - 16)
        #expect(button.map { $0.minX > text.maxX } ?? true)
        // Between the photo and the toolbar.
        #expect(try text.maxY <= app.largePhotoFrame().minY + 1)
        #expect(try text.minY >= app.photoToolbar().values.map(\.maxY).max() ?? 0)
    }

    @Test func withoutPhotoAndThumbnailTheSymbolSaysThatItFailed() async throws {
        let loader = NumberedPhotoLoader()
        loader.fail("beach.jpg", with: .damaged)
        let gate = AppTestGate()
        defer { gate.open() }
        loader.block(with: gate)
        let model = try makeLoupeModel(loader)
        let contents = try #require(model.folderContents)
        func id(_ name: String) throws -> Int64 {
            try #require(contents.snapshot.itemIDs.first { contents.loadedItems[$0]?.displayName == name })
        }
        let (photo, video) = (try id("beach.jpg"), try id("clip.mkv"))
        model.thumbnails[photo] = .loading
        model.thumbnails[video] = .loading
        model.selectItem(photo)
        model.loupe = LoupeState()
        // Loupe view alone, because only the window server can draw a window with glass.
        let size = NSSize(width: 400, height: 300)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: LoupeView(model: model, contents: contents)
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host

        /// The middle of Loupe view while the thumbnail of the item has this state.
        func symbol(of id: Int64, _ state: ThumbnailState) async throws -> Data {
            model.selectItem(id)
            model.thumbnails[id] = state
            for _ in 0..<5 {
                window.layoutIfNeeded()
                await waitUntilMainThreadIsIdle()
            }
            let middle = NSRect(x: 160, y: 100, width: 80, height: 100)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: middle))
            host.cacheDisplay(in: middle, to: bitmap)
            #expect(model.thumbnails[id] == state)
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }
        let loadingPhoto = try await symbol(of: photo, .loading)
        await waitUntil { loader.reads.contains("beach.jpg") }
        #expect(try await symbol(of: photo, .unavailable) == loadingPhoto, "the photo itself can still come")

        gate.open()
        await waitUntil { model.loupe?.failedItem?.id == photo }
        // The line below the photo that says why moves the symbol a little.
        let withoutPhoto = try await symbol(of: photo, .loading)
        #expect(try await symbol(of: photo, .unavailable) != withoutPhoto)
        #expect(try await symbol(of: photo, .loading) == withoutPhoto, "the same picture each time")

        // A video is never loaded itself.
        let loadingVideo = try await symbol(of: video, .loading)
        #expect(loadingVideo != loadingPhoto)
        await waitUntil { model.loupe?.failedItem?.id == video }
        #expect(try await symbol(of: video, .unavailable) != loadingVideo)
    }

    @Test(arguments: [LargePhotoError.tooSlow, .noMemory])
    func tryingAgainLoadsThePhoto(after error: LargePhotoError) async throws {
        let loader = NumberedPhotoLoader()
        loader.fail("photo-2.jpg", with: error)
        let app = try await openApp(loader)
        defer { app.close() }
        try await app.openLoupe(at: 2)
        await waitUntil { (try? app.buttons().keys.contains("Try Again")) == true }
        loader.fail("photo-2.jpg", with: nil)
        try await app.pressButton("Try Again")
        await waitUntil { app.sharpNumber == 2 }
        #expect(try !app.buttons().keys.contains("Try Again"))
    }

    @Test func aVideoShowsItsStillAndOpensInThePlayer() async throws {
        let loader = NumberedPhotoLoader()
        let performer = FakeMediaItemActionPerformer()
        for size in [HostedApp.smallest, windowSize] {
            let app = await HostedApp(try makeLoupeModel(loader, performer: performer), size: size)
            defer { app.close() }
            try await app.select("clip.mkv")
            app.model.openLoupe()
            await waitUntil { app.drawnImage?.width == 320 }
            try await app.press(.space)
            #expect(app.model.loupe?.level == .fit, "or the next photo would open at 100%")
            let button = try #require(try app.buttons()["Open in External Player"], "\(size)")
            #expect(button.maxX <= app.window.frame.maxX)
            let count = performer.performed.count
            try await app.pressButton("Open in External Player")
            await waitUntil { performer.performed.count == count + 1 }
            #expect(performer.performed.last?.action == .openVideoExternally)
            #expect(performer.performed.last?.item.displayName == "clip.mkv")
        }
        #expect(!loader.reads.contains("clip.mkv"))
    }

    @Test func aLabelGoesToAllSelectedPhotosAndNoOther() async throws {
        let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: windowSize)
        defer { app.close() }
        let model = app.model
        try await app.select("beach.jpg")
        let all = try #require(model.folderContents?.snapshot.itemIDs)
        model.selectAllItems(activating: nil)
        model.toggleItem(try #require(all.last))
        let selection = model.selection
        model.openLoupe()
        await app.settle()
        let store = try #require(model.environment).catalogStore
        func labels() throws -> [Int64: ChidoriDomain.Label?] {
            Dictionary(uniqueKeysWithValues: try store.mediaItems(ids: all).map { ($0.id, $0.colorLabel) })
        }
        let before = try labels()
        await model.chooseSelectedItemLabel(.purple)
        #expect(model.labelToConfirm == nil)
        #expect(try labels() == before.reduce(into: [:]) { $0[$1.key] = selection.contains($1.key) ? .purple : $1.value })
        #expect(model.selection == selection)
        await model.takeBack(.undo).value
        #expect(try labels() == before)
    }

    /// As the grid does for so many.
    @Test func aLabelForManyPhotosAsksFirst() async throws {
        let app = try await openApp()
        defer { app.close() }
        func isLabelMenu(for target: String) -> Bool {
            (try? app.buttons().keys.contains("Color label for \(target)")) == true
        }
        app.model.openLoupe()
        await waitUntil { isLabelMenu(for: "photo-1.jpg") }
        app.model.selectAllItems(activating: nil)
        await waitUntil { isLabelMenu(for: "200 photos and videos") }
        await app.model.chooseSelectedItemLabel(.red)
        #expect(app.model.labelToConfirm?.photos.count == 200)
        #expect(app.model.loupe != nil)
    }

    @Test func voiceOverDescribesThePhoto() async throws {
        let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: windowSize)
        defer { app.close() }
        try await app.select("beach.jpg")
        app.model.openLoupe()
        await waitUntil { app.largePhoto?.accessibilityLabel()?.hasPrefix("beach.jpg, Photo, ") == true }
        let photo = try #require(app.largePhoto)
        #expect(photo.accessibilityRole() == .image)
        let beach = try #require(photo.accessibilityLabel())
        #expect(beach.contains("2023") && beach.hasSuffix("Red label"))
        #expect(app.model.selectionAnnouncement == beach)
        #expect(try app.controls(["AXImage"]).keys.contains(beach), "found from the window")
        #expect(try app.buttons().keys.contains("Zoom to 100%"))
        #expect(photo.accessibilityPerformPress())
        await waitUntil { (try? app.buttons().keys.contains("Zoom to Fit")) == true }

        try await app.select("sunset.jpg")
        let sunset = try #require(app.model.selectionAnnouncement)
        #expect(sunset.hasPrefix("sunset.jpg, Photo, ") && sunset.hasSuffix("Yellow label"))
        await waitUntil { photo.accessibilityLabel() == sunset }
        // Its details are still on their way.
        app.model.selection = MediaSelection(99_999)
        #expect(app.model.selectionAnnouncement == nil)
    }
}

@Test func aTurnedPhotoHasItsSizeUpright() throws {
    func size(_ orientation: PhotoOrientation) throws -> PixelSize? {
        LoupeLayout.fullSize(of: try MediaItem(
            id: 1, volumeID: 1, folderID: 1, kind: .photo, path: RelativePath("a.jpg"),
            metadata: .photo(PhotoMetadata(width: 40, height: 30, orientation: orientation)),
            fileSize: 1, modifiedAt: 1, dateAdded: 1, contentFingerprint: nil))
    }
    #expect(try size(.down) == PixelSize(width: 40, height: 30))
    #expect(try size(.right) == PixelSize(width: 30, height: 40))
}

@Test func aSmallPhotoKeepsItsSizeUnlessItIsEnlarged() throws {
    let photo = try #require(PixelSize(width: 100, height: 50))
    let area = CGSize(width: 400, height: 400)
    for (scale, width) in [(1, 100), (2, 50)] as [(CGFloat, CGFloat)] {
        let size = LoupeLayout.size(full: photo, loaded: nil, area: area, scale: scale, level: .fit, enlarges: false)
        #expect(size == CGSize(width: width, height: width / 2))
    }
    func enlarged(_ width: Int, _ height: Int, level: ZoomLevel = .fit) throws -> CGSize {
        let photo = try #require(PixelSize(width: width, height: height))
        return LoupeLayout.size(
            full: photo, loaded: photo, area: area, scale: 2, level: level, enlarges: true)
    }
    #expect(try enlarged(100, 50) == CGSize(width: 400, height: 200))
    #expect(try enlarged(50, 100) == CGSize(width: 200, height: 400))
    #expect(try enlarged(100, 50, level: .full) == CGSize(width: 50, height: 25))
    #expect(try enlarged(1_600, 800) == CGSize(width: 400, height: 200), "a large photo fits as before")
}

@MainActor
@Test func chidoriRemembersWhetherItEnlargesSmallPhotos() throws {
    let name = "chidori-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let zoom = LoupeZoom(defaults: defaults)
    #expect(zoom.enlargesSmallPhotos)
    zoom.enlargesSmallPhotos = false
    #expect(!LoupeZoom(defaults: defaults).enlargesSmallPhotos)
    zoom.enlargesSmallPhotos = true
    #expect(LoupeZoom(defaults: defaults).enlargesSmallPhotos)
}
#endif
