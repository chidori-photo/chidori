// Covers "New photos don't move the ones at the start either" and the scenarios about the button
// for new photos above in features/browsing/folder-refresh.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private extension HostedApp {
    /// Opens a folder with the photos from `first` on. A refresh that finds a lower number has
    /// found new photos that come first.
    static func open(
        from first: Int = 5_000, to last: Int = 5_300, size: NSSize = NSSize(width: 960, height: 900)
    ) async throws -> HostedApp {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
        try await app.showPhotos(numbers: first...last)
        return app
    }

    /// How many photos are in a row.
    var columns: Int {
        get throws {
            let first = try cellFrame(ofItem: 0).minY
            return try (0..<min(50, grid().numberOfItems(inSection: 0))).prefix { try cellFrame(ofItem: $0).minY == first }.count
        }
    }

    /// The button for new photos above: what it says, and where it is in the window.
    func newPhotosButton() throws -> (text: String, frame: NSRect)? {
        try buttons().first { $0.key.hasSuffix(" above") }.map { ($0.key, window.convertFromScreen($0.value)) }
    }

    func newPhotosText() throws -> String? { try newPhotosButton()?.text }

    func pressNewPhotosButton() async throws {
        let text = try #require(try newPhotosText())
        let button = try #require(try element("AXButton", text))
        _ = button.perform(Selector(("accessibilityPerformPress")))
        await settle()
    }

    /// The same photos as numbers, with the places of their cells.
    func places(ofNumbers numbers: [Int]) throws -> [NSRect] {
        let itemIDs = model.folderContents?.snapshot.itemIDs ?? []
        return try numbers.map { number in
            let index = try #require(itemIDs.firstIndex(of: Int64(10_000 + number)))
            return try cellFrame(ofItem: index)
        }
    }

    func numbersInView() throws -> [Int] {
        let itemIDs = model.folderContents?.snapshot.itemIDs ?? []
        return try photosInView().range.map { Int(itemIDs[$0]) - 10_000 }
    }

    /// Whether the grid is at its start, with the whole first row below the messages.
    func isAtStart() throws -> Bool {
        try abs(barsEnd() - cellFrame(ofItem: 0).maxY - ThumbnailGridMetrics.gridInset) < 1
    }

    /// What the mouse would hit at this place in the window.
    func view(at point: NSPoint) throws -> NSView? {
        let content = try #require(window.contentView)
        return content.hitTest(content.superview?.convert(point, from: nil) ?? point)
    }
}

/// What lies over the grid, and whether it came or went since the folder opened.
private enum Bars: CaseIterable {
    case none, messageCame, filterRowCame, messageWent
}

extension WindowTests {
    // MARK: - The number

    @Test(arguments: Bars.allCases)
    fileprivate func atTheStartNewPhotosMoveNoneAndAreCounted(bars: Bars) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        switch bars {
        case .none: break
        case .messageCame: app.model.sortError = .notChanged(.sorting)
        case .filterRowCame: app.model.filtering.showsBar = true
        case .messageWent:
            app.model.sortError = .notChanged(.sorting)
            await app.settle()
            try await app.scrollGrid(toEnd: false)
            app.model.sortError = nil
        }
        await app.settle()
        let columns = try app.columns
        let numbers = try app.numbersInView()
        let before = try app.places(ofNumbers: numbers)
        #expect(try app.newPhotosText() == nil)
        // Whole rows, so that every photo also keeps its column.
        var first = 5_000
        for rows in [1, 2, 30] {
            first -= rows * columns
            try await app.showPhotos(numbers: first...5_300)
            #expect(try app.places(ofNumbers: numbers) == before, "\(rows) rows")
            #expect(try app.newPhotosText() == "\((5_000 - first).formatted()) new photos above")
        }
        // Below the bars, over the photos.
        let button = try #require(try app.newPhotosButton()).frame
        #expect(try button.maxY < app.barsEnd() && button.maxY > app.barsEnd() - 20, "\(button)")
        #expect(try abs(button.midX - app.gridFrame().midX) < 1)
        #expect(try app.gridFrame().maxY == app.window.contentLayoutRect.maxY, "nothing is pushed")
    }

    @Test func theNumberFollowsEachRefreshAndIsSaidOnce() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 2_000)
        await app.settle()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        app.window.makeFirstResponder(try app.grid())
        for (first, text) in [
            (4_988, "12 new photos above"), (3_988, "\(1_012.formatted()) new photos above"),
            (3_988, "\(1_012.formatted()) new photos above"), (4_999, "1 new photo above"),
            (5_000, nil), (5_004, nil),
        ] {
            try await app.showPhotos(numbers: first...5_300)
            #expect(try app.newPhotosText() == text)
            #expect(app.window.firstResponder === (try app.grid()))
        }
        #expect(await announcements.said(in: app) == ["12 new photos above"])
        // Later ones are news again.
        try await app.showPhotos(numbers: 5_002...5_300)
        #expect(await announcements.said(in: app) == ["2 new photos above"])
    }

    /// What I see isn't above, although it is new.
    @Test func newPhotosInViewAreNotCounted() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        let columns = try app.columns
        try #require(columns > 2)
        try await app.showPhotos(numbers: 4_999...5_300)
        #expect(try app.newPhotosText() == nil, "it is in the first row")
        #expect(try app.isAtStart())
        try await app.showPhotos(numbers: (4_999 - columns)...5_300)
        // The former first photo is in the second row now, after one of the new ones.
        #expect(try app.newPhotosText() == "\(columns) new photos above")
    }

    /// Photos after the ones in view are found while I scroll there.
    @Test func newPhotosBelowAreNotCounted() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 2_000)
        await app.settle()
        try await app.showPhotos(numbers: 5_000...5_900)
        #expect(try app.newPhotosText() == nil)
    }

    @Test func whileAllPhotosFitNewOnesAppearInTheirPlace() async throws {
        let app = try await HostedApp.open(to: 5_001)
        defer { app.close() }
        // At least a row of new ones.
        try await app.showPhotos(numbers: 4_997...5_001)
        try #require(try app.columns <= 3 && app.showsWholeCell(ofItem: 4))
        #expect(try app.newPhotosText() == nil)
        #expect(try app.isAtStart())
    }

    // MARK: - The button

    @Test(arguments: [false, true])
    func aClickGoesToTheStartAndKeepsMySelection(hasMessage: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        app.model.sortError = hasMessage ? .notChanged(.sorting) : nil
        app.model.selectItem(15_100)
        await app.settle()
        app.window.makeFirstResponder(try app.grid())
        let contents = try #require(app.model.folderContents)
        app.model.showFolderContents(FolderContents(
            folder: contents.folder,
            snapshot: try MediaIDSnapshot(folderID: contents.folder.id, itemIDs: (14_900...15_300).map { Int64($0) }),
            items: []))
        await app.settle()
        #expect(try app.newPhotosText() == "100 new photos above")
        try await app.pressNewPhotosButton()
        #expect(try app.isAtStart())
        #expect(try app.newPhotosText() == nil)
        #expect(app.model.selection == MediaSelection(15_100))
        #expect(app.window.firstResponder === (try app.grid()))
        // That is my place now: nothing moves when the message goes, or after Loupe view.
        let place = try app.cellFrame(ofItem: 0)
        app.model.sortError = nil
        await app.settle()
        #expect(try app.cellFrame(ofItem: 0) == place)
        #expect(app.model.browserScrollAnchors[.grid]?.itemID == 14_900)
    }

    /// - Parameter isSelected: Whether the first photo is the active one already.
    @Test(arguments: [false, true])
    func homeGoesToTheStartToo(isSelected: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 4_000)
        await app.settle()
        try await app.showPhotos(numbers: 4_900...5_300)
        if isSelected {
            app.model.selection = MediaSelection(14_900)
            await app.settle()
            try app.scrollGrid(to: 4_000)
            await app.settle()
        }
        app.window.makeFirstResponder(try app.grid())
        app.window.isInFront = true
        app.model.selectFirstItem()
        await app.settle()
        #expect(try app.isAtStart())
        #expect(try app.newPhotosText() == nil)
        #expect(app.model.selection == MediaSelection(14_900))
    }

    @Test func scrollingToTheStartTakesItAway() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 4_000)
        await app.settle()
        try await app.showPhotos(numbers: 4_900...5_300)
        try await app.scrollGrid(by: -20)
        #expect(try app.newPhotosText() == "100 new photos above")
        try await app.scrollGrid(by: 300)
        #expect(try app.newPhotosText() == "100 new photos above")
        try await app.scrollGrid(toEnd: false)
        #expect(try app.newPhotosText() == nil)
        try app.scrollGrid(to: 4_000)
        await app.settle()
        #expect(try app.newPhotosText() == nil, "I have been there")
    }

    /// In a wider window, the rows with the new photos can be in view.
    @Test func aWiderWindowThatShowsTheNewPhotosTakesItAway() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        let columns = try app.columns
        try await app.showPhotos(numbers: (5_000 - columns)...5_300)
        try #require(try app.newPhotosText() != nil)
        await app.resize(to: NSSize(width: 2_600, height: 900))
        try #require(try app.columns > columns)
        #expect(try app.newPhotosText() == nil)
    }

    @Test func clicksBesideTheButtonGoToThePhotos() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.showPhotos(numbers: 4_900...5_300)
        let button = try #require(try app.newPhotosButton()).frame
        let grid = try app.grid()
        let middle = NSPoint(x: button.midX, y: button.midY)
        #expect(try app.view(at: middle)?.isDescendant(of: grid) == false)
        for point in [
            NSPoint(x: button.minX - 6, y: button.midY), NSPoint(x: button.maxX + 6, y: button.midY),
            NSPoint(x: button.midX, y: button.minY - 6), NSPoint(x: try app.gridFrame().minX + 30, y: button.midY),
        ] {
            #expect(try app.view(at: point)?.isDescendant(of: grid) == true, "\(point) beside \(button)")
        }
    }

    // MARK: - No longer news

    fileprivate enum OtherView: CaseIterable {
        case folder, order, filter, subfolders
    }

    @Test(arguments: OtherView.allCases)
    fileprivate func anotherViewTakesItAway(view: OtherView) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        let model = app.model
        try app.scrollGrid(to: 4_000)
        await app.settle()
        try await app.showPhotos(numbers: 4_900...5_300)
        try #require(try app.newPhotosText() == "100 new photos above")
        var choice = model.orderChoice
        let contents = try #require(model.folderContents)
        switch view {
        case .folder:
            let folder = try #require(model.folderList.rows.first {
                $0.folder.id != contents.folder.id && $0.folder.indexState == .indexed
            }).folder
            model.showFolderContents(FolderContents(
                folder: folder,
                snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: (14_000...15_300).map { Int64($0) }),
                items: []))
        case .order:
            choice.sortOrder = choice.sortOrder == .filename ? .captureDate : .filename
            model.use(choice)
            try await app.showPhotos(numbers: 4_800...5_300)
        case .filter:
            model.probeFilter { _, _ in Set((14_900...15_300).filter { $0 % 3 != 0 }.map { Int64($0) }) }
            await model.filter(labels: [nil])
            await app.settle()
            #expect(try app.newPhotosText() == nil, "with a filter")
            await model.filter()
        case .subfolders:
            choice.showsSubfolders.toggle()
            model.use(choice)
            try await app.showPhotos(numbers: 4_800...5_300)
        }
        await app.settle()
        #expect(try app.newPhotosText() == nil)
    }

    /// The label of a photo above changes, and nothing new arrives.
    @Test func aPhotoThatFitsTheFilterAgainIsNotNew() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        let model = app.model
        func find(_ fits: @escaping @Sendable (Int64) -> Bool) {
            model.probeFilter { [model] _, _ in
                Set(await model.folderContents?.allItems.itemIDs ?? []).filter(fits)
            }
        }
        find { $0 % 3 != 0 && $0 > 15_020 }
        await model.filter(labels: [nil])
        await app.settle()
        try app.scrollGrid(to: 2_000)
        await app.settle()
        find { $0 % 3 != 0 }
        await model.filterAfterChange(.labels)
        await app.settle()
        #expect(try app.newPhotosText() == nil)

        // But new ones are.
        let contents = try #require(model.folderContents)
        model.showFolderContents(FolderContents(
            folder: contents.folder,
            snapshot: try MediaIDSnapshot(folderID: contents.folder.id, itemIDs: (14_970...15_300).map { Int64($0) }),
            items: []))
        await model.waitForFilter()
        await app.settle()
        #expect(try app.newPhotosText() == "20 new photos above")
        // Those that I label disappear, and aren't above anymore.
        find { $0 % 3 != 0 && $0 >= 14_976 }
        await model.filterAfterChange(.labels)
        await app.settle()
        #expect(try app.newPhotosText() == "16 new photos above")
    }

    // MARK: - Loupe view

    @Test(arguments: [false, true])
    func afterLoupeViewItSaysWhatArrivedMeanwhile(isScrolled: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        let model = app.model
        let columns = try app.columns
        func refresh(from first: Int) async throws {
            let folder = try #require(model.folderContents).folder
            let itemIDs = (first...5_300).map { Int64(10_000 + $0) }
            model.showFolderContents(FolderContents(
                folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: itemIDs), items: []))
            await app.settle()
        }
        func openLoupe() async throws {
            model.openLoupe()
            await app.settle()
            try #require(app.largePhoto != nil)
            #expect(try app.newPhotosText() == nil)
        }
        func goBack() async {
            model.closeLoupe()
            await waitUntil { app.largePhoto == nil }
            await app.settle()
        }
        if isScrolled {
            try app.scrollGrid(to: 4_000)
            await app.settle()
        }
        let numbers = try app.numbersInView()
        let before = try app.places(ofNumbers: numbers)
        let whole = try #require(try app.photosInView().range.first { try app.showsWholeCell(ofItem: $0) })
        try await app.click(whole, in: app.grid())

        try await openLoupe()
        try await refresh(from: 5_000 - columns)
        #expect(try app.newPhotosText() == nil)
        try await refresh(from: 5_000 - 5 * columns)
        await goBack()
        #expect(try app.places(ofNumbers: numbers) == before)
        #expect(try app.newPhotosText() == "\(5 * columns) new photos above")
        // The same photos aren't counted again.
        try await openLoupe()
        await goBack()
        #expect(try app.newPhotosText() == "\(5 * columns) new photos above")
        try await refresh(from: 5_000 - 6 * columns)
        #expect(try app.newPhotosText() == "\(6 * columns) new photos above")
        try await openLoupe()
        try await refresh(from: 5_000 - 4 * columns)
        await goBack()
        #expect(try app.newPhotosText() == "\(4 * columns) new photos above")

        // Nobody knows how many of them are above another photo.
        try await openLoupe()
        model.selectItem(model.folderContents?.snapshot.itemIDs[3 * columns])
        await goBack()
        #expect(try app.newPhotosText() == nil)
    }

    // MARK: - How it looks

    /// Its own motion, whatever the messages do.
    @Test(arguments: [false, true])
    func theButtonSlidesInOrFadesWithReduceMotion(isReduced: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.showPhotos(numbers: 4_900...5_300)
        let end = try #require(try app.newPhotosButton()).frame
        try await app.scrollGrid(toEnd: false)
        #expect(try app.newPhotosButton() == nil)
        let before = (Motion.timeScale, Motion.isReduced)
        defer { (Motion.timeScale, Motion.isReduced) = before }
        // It would take half an hour, so it stops where it begins.
        (Motion.timeScale, Motion.isReduced) = ((10_000, 0), { isReduced })
        try await app.showPhotos(numbers: 4_800...5_300)
        await waitUntil { (try? app.newPhotosButton()) != nil }
        let start = try #require(try app.newPhotosButton()).frame
        #expect(isReduced ? start == end : start.minY > end.minY + 20, "from \(start) to \(end)")
        try await app.scrollGrid(toEnd: false)
        #expect(try app.newPhotosButton() == nil, "it leaves in a time of its own")
    }

    @Test(.enabled(if: PretendWindow.canBePictured, "The display is asleep"), arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theButtonCanBeReadOverAnyPhoto(appearance: NSAppearance.Name) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        app.window.appearance = NSAppearance(named: appearance)
        for photo in [NSColor.white, .black] {
            for number in 4_800...5_300 {
                app.model.thumbnailStates[Int64(10_000 + number)] = try loadedThumbnail(.square, color: photo)
            }
            try app.scrollGrid(to: 2_000)
            await app.settle()
            try await app.showPhotos(numbers: 4_900...5_300)
            // Over the photos themselves, and not over the space between two rows.
            let row = try app.photosInView().range.lowerBound
            try await app.scrollGrid(by: app.barsEnd() - app.cellFrame(ofItem: row).maxY + 20)
            let frame = try #require(try app.newPhotosButton()).frame
            let picture = try await app.window.picture(showing: [frame])
            let image = NSBitmapImageRep(cgImage: picture.image)
            try image.representation(using: .png, properties: [:])?.write(to: URL(filePath: "/tmp/chidori-533/contrast-\(appearance.rawValue)-\(photo == .white ? "white" : "black").png"))
            #expect(picture.contrast(in: frame) >= 4.5, "over \(photo)")
            try await app.showPhotos(numbers: 5_000...5_300)
        }
    }
}
#endif
