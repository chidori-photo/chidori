// Scenarios: features/browsing/library-window.feature, "Messages and the filter row don't move the photos",
// with "A permanent scroll bar that appears with a message", "Another width of the window below
// messages" and "The sidebar below messages", and "New photos don't move the ones at the start either" in
// features/browsing/folder-refresh.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// What the user can do to the bars over the photos.
private enum BarChange: CaseIterable {
    case oneMessage, threeMessages, longMessage, filterRow, fewerMessages, onlyFilterRow, nothing

    @MainActor
    func apply(to model: AppModel) {
        model.sortError = [.oneMessage, .threeMessages, .longMessage, .filterRow].contains(self) ? .notChanged(.sorting) : nil
        model.rescanError = [.threeMessages, .longMessage, .filterRow, .fewerMessages].contains(self) ? .volumeDisconnected : nil
        let hasPhotoMessage = [.threeMessages, .longMessage, .filterRow].contains(self)
        model.mediaActionError = hasPhotoMessage ? .fileNotFound : nil
        model.mediaActionErrorItemName = !hasPhotoMessage ? nil
            : self == .longMessage ? String(repeating: "a long name ", count: 20) + ".jpg" : "beach.jpg"
        model.filtering.showsBar = [.filterRow, .fewerMessages, .onlyFilterRow].contains(self)
    }
}

/// Where the user has scrolled to.
private enum GridPlace: CaseIterable {
    case start, middle, end, fewPhotos
}

private struct WindowKind: CustomTestStringConvertible {
    let testDescription: String
    let size: NSSize
    var showsPanel = false
    /// Nil for those that this Mac shows.
    var scrollBars: NSScroller.Style?
    /// Nil for those of this Mac's display.
    var pixelsPerPoint: CGFloat?

    static let all = [
        WindowKind(testDescription: "smallest", size: HostedApp.smallest),
        WindowKind(testDescription: "smallest with the right panel", size: HostedApp.smallest, showsPanel: true),
        WindowKind(testDescription: "large", size: NSSize(width: 1_440, height: 850), showsPanel: true),
    ]

    /// Each of them on a Mac that hides scroll bars, and on one that always shows them.
    static let allWithEitherScrollBars = all.flatMap { kind in PreferredScrollBars.all.map(kind.with) }

    func with(_ scrollBars: NSScroller.Style) -> WindowKind {
        WindowKind(
            testDescription: testDescription + (scrollBars == .legacy ? ", permanent scroll bars" : ""),
            size: size, showsPanel: showsPanel, scrollBars: scrollBars)
    }
}

@MainActor
private extension HostedApp {
    /// Opens a folder with numbered photos.
    static func open(_ kind: WindowKind = WindowKind.all[2], photos: Int = 200) async throws -> HostedApp {
        let model = PreviewFixtures.makeModel()
        model.showsRightPanel = kind.showsPanel
        let app = await HostedApp(
            model, size: kind.size, scrollBars: kind.scrollBars, pixelsPerPoint: kind.pixelsPerPoint)
        try await app.showPhotos(photos)
        return app
    }

    func go(to place: GridPlace) async throws {
        switch place {
        case .start, .fewPhotos: break
        case .middle: try scrollGrid(to: 1_330)
        case .end: try await scrollGrid(toEnd: true)
        }
        await settle()
    }

    /// Where these photos are in the window.
    func places(of photos: [Int]) throws -> [NSRect] {
        try photos.map { try cellFrame(ofItem: $0) }
    }

    /// The photos in the grid's area, whether something covers them or not.
    func photosInArea() throws -> [Int] {
        let area = try gridFrame()
        return try grid().indexPathsForVisibleItems().map(\.item).sorted()
            .filter { try cellFrame(ofItem: $0).intersects(area) }
    }

    /// Opens Loupe view with one of these photos that nothing covers, so that the grid needn't
    /// scroll to it afterward.
    func showLoupeAndGoBack(from photos: [Int], meanwhile change: () -> Void = {}) async throws {
        let photo: Int = try #require(try photos.first { try isUncovered($0) })
        try await click(photo, in: grid())
        model.openLoupe()
        await settle()
        try #require(largePhoto != nil)
        change()
        await settle()
        model.closeLoupe()
        await waitUntil { self.largePhoto == nil }
        await settle()
    }

    var showsAnyBar: Bool {
        get throws { try barsEnd() < window.contentLayoutRect.maxY }
    }
}

/// Where the user has scrolled to, as far as it decides how far the photos may be scrolled.
/// The test knows it from what the user did.
@MainActor
private struct UserPlace {
    /// How much the bars covered then. In the space that a bar left behind it is as much as
    /// is still left of that.
    let covered: CGFloat
    /// How far below the window's toolbar the first row began then, if they were at the start,
    /// or would have begun there.
    private let startThen: CGFloat

    init(_ app: HostedApp, after place: UserPlace? = nil) throws {
        let bars = try app.window.contentLayoutRect.maxY - app.barsEnd()
        let start = try app.gridStart()
        // On the way back to the start, they don't leave it.
        let isAtStart = start >= min(bars, place?.startThen ?? bars) - 0.5
        startThen = isAtStart ? start : bars
        covered = try isAtStart || start < bars && !app.isAtEnd() ? start : bars
    }
}

@MainActor
private extension HostedApp {
    /// How far below the window's toolbar the space above the first row begins. It is
    /// negative once that is scrolled out of view.
    func gridStart() throws -> CGFloat {
        try window.contentLayoutRect.maxY - cellFrame(ofItem: 0).maxY - ThumbnailGridMetrics.gridInset
    }

    /// Where the last photo ends when the grid is scrolled to its end.
    func photosEnd() throws -> CGFloat {
        try gridFrame().minY + ThumbnailGridMetrics.gridToolbarHeight + ThumbnailGridMetrics.gridInset
    }

    /// Whether a whole cell is between the bars and the grid's toolbar.
    func isUncovered(_ index: Int) throws -> Bool {
        let cell = try cellFrame(ofItem: index)
        return try cell.maxY <= barsEnd() && cell.minY >= gridFrame().minY + ThumbnailGridMetrics.gridToolbarHeight
    }

    /// How much more space than usual is below the last row. It is negative as long as I can
    /// scroll on.
    func spaceAfterEnd() throws -> CGFloat {
        let last = try grid().numberOfItems(inSection: 0) - 1
        return try cellFrame(ofItem: last).minY - photosEnd()
    }

    /// Whether there is no more space than usual below the last row.
    func isAtEnd() throws -> Bool { try spaceAfterEnd() <= 0.5 }

    /// How far below the messages and the filter row the first row begins.
    func firstRowBelowBars() throws -> CGFloat { try barsEnd() - cellFrame(ofItem: 0).maxY }

    func gridClip() throws -> NSClipView { try #require(try grid().enclosingScrollView).contentView }
}

/// The photos in view before others come or go.
@MainActor
private struct PhotosBefore {
    let photos: [Int]
    let places: [NSRect]
    /// The numbers and upper edges of those that are at least half in view, beginning with the
    /// one that is to stay.
    private let candidates: [(number: Int, top: CGFloat)]

    init(_ app: HostedApp, _ numbers: ClosedRange<Int>) throws {
        photos = try app.photosInArea()
        places = try app.places(of: photos)
        let uncovered = try app.uncoveredGridFrame()
        let activeIndex = app.model.selection.activeID.map { Int($0) - 10_000 - numbers.lowerBound }
        candidates = zip(photos, places)
            .filter { HostedApp.isHalf($0.1, in: uncovered) }
            .sorted { ($0.0 == activeIndex ? -1 : $0.0) < ($1.0 == activeIndex ? -1 : $1.0) }
            .map { (numbers.lowerBound + $0.0, $0.1.maxY) }
    }

    /// The first of the photos that is still there stays, unless that would leave a space at
    /// either end that the user didn't have.
    func expectKept(
        in app: HostedApp, _ numbers: ClosedRange<Int>, _ place: inout UserPlace, _ steps: String
    ) throws {
        guard let kept = candidates.first(where: { numbers.contains($0.number) }) else {
            // The grid is scrolled as far as before, or as far as the others allow.
            let bars = try app.window.contentLayoutRect.maxY - app.barsEnd()
            if try app.spaceAfterEnd() > 0.5 {
                #expect(try app.gridStart() >= min(bars, place.covered) - 0.5, "\(steps)")
            }
            return
        }
        let distance = try app.cellFrame(ofItem: kept.number - numbers.lowerBound).maxY - kept.top
        guard abs(distance) > 0.5 else { return }
        // Where the photos would be if it had stayed.
        let bars = try app.window.contentLayoutRect.maxY - app.barsEnd()
        let start = try app.gridStart() + distance
        let end = try app.cellFrame(ofItem: numbers.count - 1).minY - distance - app.photosEnd()
        let mayStay = start <= max(bars, place.covered) + 0.5
            && (start >= min(bars, place.covered) - 0.5 || end <= 0.5)
        #expect(!mayStay, "\(kept.number) moved by \(distance): \(steps)")
        let isAtEitherEnd = try abs(app.gridStart() - bars) <= 0.5 || app.isAtEnd()
        #expect(isAtEitherEnd, "\(steps)")
        place = try UserPlace(app, after: place)
    }
}

/// What stops right after it began (`Motion.stopped`).
private enum Stopped {
    case coming, going, both
}

/// What doesn't stop is in its place at once.
@MainActor
private func withStoppedMotion(
    _ stopped: Stopped = .both, isReduced: Bool = false, _ body: () async throws -> Void
) async throws {
    let before = (Motion.timeScale, Motion.isReduced)
    defer { (Motion.timeScale, Motion.isReduced) = before }
    (Motion.timeScale, Motion.isReduced) = (
        (stopped == .going ? 0 : Motion.stopped, stopped == .coming ? 0 : Motion.stopped), { isReduced })
    try await body()
}

extension WindowTests {
    // MARK: - The photos stay

    @Test(arguments: WindowKind.allWithEitherScrollBars, GridPlace.allCases)
    fileprivate func noPhotoMovesWhenMessagesOrTheFilterRowComeAndGo(kind: WindowKind, place: GridPlace) async throws {
        let app = try await HostedApp.open(kind, photos: place == .fewPhotos ? 3 : 200)
        defer { app.close() }
        try await app.go(to: place)
        let photos = try app.photosInArea()
        try #require(!photos.isEmpty)
        let before = try app.places(of: photos)
        for change in BarChange.allCases + BarChange.allCases.reversed() + [.nothing] {
            change.apply(to: app.model)
            await app.settle()
            #expect(try app.places(of: photos) == before, "\(change)")
            #expect(try app.gridFrame().maxY == app.window.frame.height, "the grid keeps its place")
        }
    }

    /// Both while they come and while they go, whether they slide or fade.
    @Test(arguments: [false, true])
    func noPhotoMovesWhileAMessageIsOnItsWay(isReduced: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.go(to: .middle)
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        try await withStoppedMotion(isReduced: isReduced) { () async throws in
            // It moves all the time, so this can't wait until the window comes to rest.
            app.model.sortError = .notChanged(.sorting)
            app.model.filtering.showsBar = true
            await waitUntil { app.messageArea != nil }
            await waitUntilMainThreadIsIdle()
            #expect(try app.places(of: photos) == before, "while it comes")
            app.model.sortError = nil
            app.model.filtering.showsBar = false
            await waitUntil { (try? app.buttons()["Dismiss Sort Message"]) == nil }
            await waitUntilMainThreadIsIdle()
            #expect(app.messageArea != nil)
            #expect(try app.places(of: photos) == before, "while it goes")
        }
    }

    /// The sidebar gives the photos another width, and the messages fewer lines.
    ///
    /// - Parameter inSteps: Whether it comes back as macOS shows it on a display, a little farther
    ///   at a time. Otherwise it is there after the first step.
    @Test(arguments: PreferredScrollBars.all, [false, true])
    func hidingTheSidebarBelowAMessageEndsWhereItBegan(scrollBars: NSScroller.Style, inSteps: Bool) async throws {
        let app = try await HostedApp.open(
            WindowKind(testDescription: "", size: NSSize(width: 1_440, height: 850), scrollBars: scrollBars))
        defer { app.close() }
        try await app.go(to: .middle)
        BarChange.longMessage.apply(to: app.model)
        await app.settle()
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        try await app.toggleSidebar(photosStartAt: 0)
        if inSteps {
            try #require(try app.splitView().delegate as? NSSplitViewController).toggleSidebar(nil)
            await waitUntil { (try? app.splitView().inLiveResize) == true || (try? app.gridFrame().minX) == 260 }
            // A busy Mac can be done with its own steps by now.
            if try app.splitView().inLiveResize {
                for width in stride(from: 1, to: 260, by: 7) { try app.slideSidebar(to: CGFloat(width)) }
            }
            try app.finishSliding()
            await waitUntil { (try? app.gridFrame().minX) == 260 }
            await app.settle()
        } else {
            try await app.toggleSidebar(photosStartAt: 260)
        }
        #expect(try app.places(of: photos) == before)
    }

    /// The messages have fewer lines in a wider window. So they and the grid change in the same
    /// layout, and what macOS scrolls for one of them isn't my scrolling. Neither is that it
    /// scrolls to whole pixels, which are larger on a display with one for each point.
    @Test(.likeOnTheMaintainersMac, arguments: [
        (GridPlace.middle, false, 2), (.middle, true, 2), (.middle, true, 1), (.end, false, 2),
    ], PreferredScrollBars.all)
    fileprivate func aWiderWindowBelowMessagesAndBackEndsWhereItBegan(
        step: (place: GridPlace, hasSmallerPhotos: Bool, pixelsPerPoint: CGFloat), scrollBars: NSScroller.Style
    ) async throws {
        var kind = WindowKind.all[1].with(scrollBars)
        kind.pixelsPerPoint = step.pixelsPerPoint
        let app = try await HostedApp.open(kind)
        defer { app.close() }
        try await app.go(to: step.place)
        BarChange.threeMessages.apply(to: app.model)
        await app.settle()
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        let barsEnd = try app.barsEnd()
        let side = app.model.thumbnailSize
        if step.hasSmallerPhotos {
            app.model.thumbnailSize = ThumbnailGridMetrics.minimumSide
            await app.waitForChosenSize()
            await app.settle()
        }
        await app.resize(to: NSSize(width: kind.size.width + 150, height: kind.size.height))
        try #require(try app.barsEnd() > barsEnd, "they have fewer lines")
        await app.resize(to: kind.size)
        app.model.thumbnailSize = side
        await app.waitForChosenSize()
        await app.settle()
        #expect(try app.places(of: photos) == before)
    }

    /// Otherwise the photos would begin a little lower each time chidori opens: at the start,
    /// and where I scrolled to.
    @Test(arguments: [GridPlace.start, .middle])
    fileprivate func aMessageDoesNotChangeTheSavedPlace(place: GridPlace) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.go(to: place)
        /// How far the grid is scrolled if it returns there without any message.
        func savedOffset() throws -> CGFloat {
            let anchor = try #require(app.model.browserScrollAnchors[.grid])
            let index = IndexPath(item: Int(anchor.itemID) - 10_001, section: 0)
            return try #require(app.grid().layoutAttributesForItem(at: index)).frame.minY - anchor.offsetY
        }
        for change in [BarChange.oneMessage, .filterRow, .fewerMessages] {
            change.apply(to: app.model)
            await app.settle()
            #expect(try savedOffset() == (place == .start ? 0 : 1_330), "\(change)")
            // As a refresh does, after which other photos can be in view.
            app.model.folderSnapshotRevision += 1
            await app.settle()
            #expect(try savedOffset() == (place == .start ? 0 : 1_330), "\(change), then a refresh")
        }
    }

    /// A folder that nobody scrolled yet has no saved place. The first message must not make
    /// one that begins lower.
    @Test(.likeOnTheMaintainersMac) func aMessageInAFolderThatIsAtItsStartSavesTheStart() async throws {
        let first = try await HostedApp.open()
        defer { first.close() }
        let model = PreviewFixtures.makeModel()
        model.folderContents = first.model.folderContents
        let app = await HostedApp(model, size: WindowKind.all[2].size)
        defer { app.close() }
        try #require(model.browserScrollAnchors[.grid] == nil)
        // What covered the folder from before doesn't matter.
        model.barsAtGridAnchor = BarsOverGrid(covered: 122)
        BarChange.oneMessage.apply(to: model)
        await app.settle()
        model.folderSnapshotRevision += 1
        await app.settle()
        let saved = try #require(model.browserScrollAnchors[.grid])
        #expect(saved.itemID == 10_001)
        #expect(saved.offsetY == ThumbnailGridMetrics.gridInset)
    }

    /// Whatever else happens after a message came or went, the photos are still in their place.
    @Test(arguments: WindowKind.allWithEitherScrollBars, GridPlace.allCases.flatMap { [($0, true), ($0, false)] })
    fileprivate func aRefreshAndLoupeViewLeaveThePhotosWhereTheyAre(
        kind: WindowKind, step: (place: GridPlace, comes: Bool)
    ) async throws {
        let (place, comes) = step
        let app = try await HostedApp.open(kind, photos: place == .fewPhotos ? 3 : 200)
        defer { app.close() }
        BarChange.filterRow.apply(to: app.model)
        await app.settle()
        // Below the bars, or without any.
        if comes { BarChange.nothing.apply(to: app.model) }
        try await app.scrollGrid(toEnd: place == .end)
        if place == .middle { try app.scrollGrid(to: 1_330) }
        await app.settle()
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        (comes ? BarChange.oneMessage : .nothing).apply(to: app.model)
        await app.settle()
        app.model.folderSnapshotRevision += 1
        await app.settle()
        #expect(try app.places(of: photos) == before, "a refresh")
        let uncovered = try app.uncoveredGridFrame()
        let whole = try #require(
            try photos.first { try app.showsWholeCell(ofItem: $0) }
                ?? photos.first { HostedApp.isHalf(try app.cellFrame(ofItem: $0), in: uncovered) })
        try await app.click(whole, in: app.grid())
        try #require(try app.places(of: photos) == before, "a click")
        // A photo that is partly covered would be shown whole.
        if try app.showsWholeCell(ofItem: whole) {
            app.model.openLoupe()
            await app.settle()
            try #require(app.largePhoto != nil)
            app.model.closeLoupe()
            await waitUntil { app.largePhoto == nil }
            await app.settle()
            #expect(try app.places(of: photos) == before, "Loupe view and back")
            app.model.folderSnapshotRevision += 1
            await app.settle()
            #expect(try app.places(of: photos) == before, "a refresh after that")
        }
        BarChange.nothing.apply(to: app.model)
        await app.settle()
        app.model.folderSnapshotRevision += 1
        await app.settle()
        #expect(try app.places(of: photos) == before, "without the message")
    }

    /// The same as without messages: the last photos end where the grid does.
    @Test(arguments: [BarChange.nothing, .oneMessage, .filterRow])
    fileprivate func theGridIsNotEmptyWhenMostPhotosAreGone(bars: BarChange) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.go(to: .end)
        bars.apply(to: app.model)
        await app.settle()
        try await app.showPhotos(60)
        let last = try app.cellFrame(ofItem: 59)
        #expect(try app.photosInArea().last == 59)
        try await app.scrollGrid(toEnd: true)
        #expect(try app.cellFrame(ofItem: 59) == last, "at its end")
        try await app.showPhotos(3)
        #expect(try app.photosInArea() == [0, 1, 2])
        // Also if none of those that I saw is left.
        try await app.showPhotos(60)
        try await app.scrollGrid(toEnd: true)
        BarChange.threeMessages.apply(to: app.model)
        await app.settle()
        try await app.showPhotos(3)
        #expect(try app.firstRowBelowBars() == ThumbnailGridMetrics.gridInset)
    }

    /// With the space that a message left above the first row, or with a noted photo that is
    /// mostly covered now.
    @Test(arguments: [GridPlace.start, .middle], [true, false])
    fileprivate func anotherWidthOrSizeAndBackEndsWhereItBegan(place: GridPlace, isSidebar: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        if place == .start {
            BarChange.filterRow.apply(to: app.model)
            await app.settle()
            try await app.scrollGrid(toEnd: false)
            BarChange.nothing.apply(to: app.model)
        } else {
            try await app.go(to: .middle)
            app.model.sortError = .notChanged(.sorting)
            app.model.filtering.showsBar = true
        }
        await app.settle()
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        if isSidebar {
            try await app.toggleSidebar(photosStartAt: 0)
            if place == .start {
                #expect(try app.cellFrame(ofItem: 0).maxY == before[0].maxY)
            }
            try await app.toggleSidebar(photosStartAt: 260)
        } else {
            let size = app.model.thumbnailSize
            for size in [size + 40, size] {
                app.model.thumbnailSize = size
                await app.waitForChosenSize()
                await app.settle()
            }
        }
        #expect(try app.places(of: photos) == before)
    }

    /// The filmstrip gave way to the messages, and the last photos stayed where they were. They
    /// stay above the lower edge at each step, as without a message.
    @Test(.likeOnTheMaintainersMac) func inATallerWindowTheLastPhotosStayAboveItsLowerEdge() async throws {
        let app = try await HostedApp.open(WindowKind.all[0])
        defer { app.close() }
        try await app.scrollGrid(toEnd: true)
        try #require(app.filmstrip != nil)
        BarChange.filterRow.apply(to: app.model)
        await app.settle()
        let last = try app.cellFrame(ofItem: 199)
        // What macOS asks before the grid gets its new height.
        let clip = try app.gridClip()
        var taller = clip.bounds
        taller.size.height += 5
        #expect(clip.constrainBoundsRect(taller).minY == clip.bounds.minY - 5)
        var size = HostedApp.smallest
        for _ in 1...4 {
            size.height += 5
            await app.resize(to: size)
            try #require(app.filmstrip == nil)
            #expect(try app.cellFrame(ofItem: 199) == last, "\(size.height)")
        }
    }

    /// With a trackpad, macOS lets the photos follow the fingers beyond the end, and then
    /// brings them back to where its clip view says that the content begins or ends. It bounces
    /// only for real fingers, so this looks at what it goes by.
    @Test(arguments: [GridPlace.start, .end])
    fileprivate func photosThatIPullTooFarGoBackToWhereTheyWere(place: GridPlace) async throws {
        let app = try await HostedApp.open(WindowKind.all[0])
        defer { app.close() }
        if place == .start {
            BarChange.filterRow.apply(to: app.model)
            await app.settle()
            try await app.scrollGrid(toEnd: false)
            BarChange.nothing.apply(to: app.model)
        } else {
            try await app.scrollGrid(toEnd: true)
            // One message alone leaves room for the filmstrip.
            BarChange.threeMessages.apply(to: app.model)
            await app.settle()
            try #require(app.filmstrip == nil)
        }
        await app.settle()
        let clip = try app.gridClip()
        /// Where macOS would let the photos come to rest.
        func edge() -> CGFloat {
            place == .start ? clip.documentRect.minY - clip.contentInsets.top
                : clip.documentRect.maxY + clip.contentInsets.bottom - clip.bounds.height
        }
        let origin = clip.bounds.origin.y
        #expect(edge() == origin)
        let outward: CGFloat = place == .start ? -1 : 1
        for distance in [CGFloat(8), 30, 12] {
            try app.scrollGrid(to: origin + app.windowToolbarHeight + outward * distance)
            await app.settle()
            #expect(clip.constrainBoundsRect(clip.bounds).minY == origin, "\(distance)")
            #expect(edge() == origin, "\(distance)")
        }
        // Without the space once I have scrolled away.
        try app.scrollGrid(to: 1_330)
        await app.settle()
        #expect(edge() == (place == .start ? -app.windowToolbarHeight : clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: 1_000_000)).minY))
        #expect(abs(edge() - origin) > 20)
    }

    /// Whatever happens in whatever order, the photos in view stay, and the grid is never
    /// empty while it has photos.
    ///
    /// The first twelve seeds have each kind of window with few and many photos, and with either
    /// kind of scroll bars. Half of all seeds have a display with one pixel for each point.
    @Test(.likeOnTheMaintainersMac, arguments: layoutSeeds(1...24, inMerge: 12))
    func thePhotosStayThroughAnyOrderOfChanges(seed: UInt64) async throws {
        var random = SplitMix64(seed: seed)
        var kind = WindowKind.all[Int(seed) % WindowKind.all.count]
            .with((seed - 1) / 6 % 2 == 0 ? .overlay : .legacy)
        kind.pixelsPerPoint = seed / 4 % 2 == 0 ? 2 : 1
        var numbers = 100...(seed.isMultiple(of: 2) ? 103 : 300)
        let app = try await HostedApp.open(kind, photos: 1)
        defer { app.close() }
        try await app.showPhotos(numbers: numbers)
        try await app.scrollGrid(toEnd: false)
        var place = try UserPlace(app)
        var size = kind.size
        var steps: [String] = []
        for _ in 1...40 {
            let before = try PhotosBefore(app, numbers)
            let step = Int.random(in: 0..<9, using: &random)
            switch step {
            case 0, 1:
                let bars = BarChange.allCases.randomElement(using: &random)!
                steps.append("\(bars)")
                bars.apply(to: app.model)
                await app.settle()
                #expect(try app.places(of: before.photos) == before.places, "\(steps)")
            case 2:
                let distance = CGFloat([-10_000, -300, -20, 20, 300, 10_000].randomElement(using: &random)!)
                steps.append("scroll by \(distance)")
                try await app.scrollGrid(by: distance)
                place = try UserPlace(app, after: place)
            case 3, 4:
                let first = max(1, numbers.lowerBound + [-90, -7, -1, 0, 0, 1, 7, 90].randomElement(using: &random)!)
                let last = numbers.upperBound + [-150, -9, -1, 0, 0, 1, 9, 150].randomElement(using: &random)!
                numbers = first...max(first, last)
                steps.append("photos \(numbers)")
                try await app.showPhotos(numbers: numbers)
                try before.expectKept(in: app, numbers, &place, "\(steps)")
            case 5:
                steps.append("refresh")
                app.model.folderSnapshotRevision += 1
                await app.settle()
                #expect(try app.places(of: before.photos) == before.places, "\(steps)")
            case 6:
                let side = app.model.thumbnailSize
                steps.append("another size and width, and back")
                app.model.thumbnailSize = ThumbnailGridMetrics.minimumSide
                await app.waitForChosenSize()
                await app.settle()
                #expect(try !app.photosInArea().isEmpty, "\(steps)")
                await app.resize(to: NSSize(width: size.width + 150, height: size.height))
                #expect(try !app.photosInArea().isEmpty, "\(steps)")
                await app.resize(to: size)
                app.model.thumbnailSize = side
                await app.waitForChosenSize()
                await app.settle()
                #expect(try app.places(of: before.photos) == before.places, "\(steps)")
            case 7:
                size.height = kind.size.height + [0, 5, 40, 200].randomElement(using: &random)!
                steps.append("height \(size.height)")
                let (start, space) = (try app.gridStart(), try app.spaceAfterEnd())
                await app.resize(to: size)
                // They stay below the window's toolbar, but a taller window shows no more space
                // after the last one as long as there are photos before those in view.
                let moved = try app.gridStart() - start
                let spaceNow = try app.spaceAfterEnd()
                #expect(moved >= 0, "\(steps)")
                if moved > 0 {
                    #expect(spaceNow >= -0.5, "moved by \(moved) with \(spaceNow) left: \(steps)")
                    place = try UserPlace(app, after: place)
                }
                if spaceNow > max(0, space) + 0.5 {
                    #expect(try app.gridStart() >= min(place.covered, start) - 0.5, "\(spaceNow) after \(space): \(steps)")
                }
            default:
                // Any other photo would be brought into view afterward.
                guard let index = try before.photos.filter({ try app.isUncovered($0) })
                    .randomElement(using: &random) else { continue }
                let bars = Bool.random(using: &random) ? BarChange.allCases.randomElement(using: &random) : nil
                steps.append("Loupe view of \(index) and back, \(bars.map { "\($0)" } ?? "the same bars")")
                try await app.click(index, in: app.grid())
                app.model.openLoupe()
                await app.settle()
                bars?.apply(to: app.model)
                await app.settle()
                app.model.closeLoupe()
                await waitUntil { app.largePhoto == nil }
                await app.settle()
                if try app.places(of: before.photos) != before.places {
                    // The bars that came would have covered it, or the filmstrip that is back.
                    let cell = before.places[try #require(before.photos.firstIndex(of: index))]
                    let end = try app.gridFrame().minY + ThumbnailGridMetrics.gridToolbarHeight
                    #expect(try cell.maxY > app.barsEnd() || cell.minY < end, "\(steps)")
                    place = try UserPlace(app, after: place)
                }
            }
            #expect(try !app.photosInArea().isEmpty, "\(steps)")
        }
    }

    /// At launch, messages can come before the grid has gone to the place from last time, or
    /// at the same moment.
    @Test(arguments: [false, true])
    func thePlaceFromLastTimeIsNotLostWhenMessagesCome(isWindowOpen: Bool) async throws {
        let first = try await HostedApp.open()
        defer { first.close() }
        let model = PreviewFixtures.makeModel()
        model.folderContents = first.model.folderContents
        func returnToPlace() {
            let anchor = BrowserScrollAnchor(itemID: 10_101, offsetX: 0, offsetY: 10)
            model.browserScrollAnchors[.grid] = anchor
            model.scrollRestoreToken += 1
            model.gridScrollRestore = BrowserScrollRestore(anchor: anchor, token: model.scrollRestoreToken)
            BarChange.filterRow.apply(to: model)
        }
        if !isWindowOpen { returnToPlace() }
        let app = await HostedApp(model, size: WindowKind.all[2].size)
        defer { app.close() }
        if isWindowOpen {
            returnToPlace()
            await app.settle()
        }
        #expect(model.gridScrollRestore == nil)
        #expect(try app.barsEnd() - app.cellFrame(ofItem: 100).maxY == 10)
        // That is its place from now on.
        let size = model.thumbnailSize
        for size in [size + 40, size] {
            model.thumbnailSize = size
            await app.waitForChosenSize()
            await app.settle()
        }
        #expect(try app.barsEnd() - app.cellFrame(ofItem: 100).maxY == 10)
    }

    /// A folder that nobody scrolled has no noted place. What covered the folder from before
    /// doesn't matter.
    @Test(.likeOnTheMaintainersMac) func aMessageInLoupeViewLeavesAnUnscrolledGridAtItsStart() async throws {
        let first = try await HostedApp.open()
        defer { first.close() }
        let model = PreviewFixtures.makeModel()
        model.folderContents = first.model.folderContents
        let app = await HostedApp(model, size: WindowKind.all[2].size)
        defer { app.close() }
        try #require(model.browserScrollAnchors[.grid] == nil)
        model.barsAtGridAnchor = BarsOverGrid(covered: 122)
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        // One in the second row, which the message doesn't cover.
        let start = try app.cellFrame(ofItem: 0)
        let second = try #require(try photos.first { try app.cellFrame(ofItem: $0).maxY <= start.minY })
        try await app.click(second, in: app.grid())
        model.openLoupe()
        await app.settle()
        BarChange.oneMessage.apply(to: model)
        await app.settle()
        model.closeLoupe()
        await waitUntil { app.largePhoto == nil }
        await app.settle()
        #expect(try app.places(of: photos) == before)
    }

    /// With smaller thumbnails, all photos fit, so the place that I scrolled to is gone for
    /// the time being. A message moves nothing there either.
    @Test(arguments: PreferredScrollBars.all)
    func noPhotoMovesForAMessageWhileAllPhotosFit(scrollBars: NSScroller.Style) async throws {
        let app = try await HostedApp.open(WindowKind.all[2].with(scrollBars), photos: 20)
        defer { app.close() }
        try await app.scrollGrid(toEnd: true)
        try #require(try app.gridStart() < 0, "they don't all fit before")
        BarChange.oneMessage.apply(to: app.model)
        await app.settle()
        app.model.thumbnailSize = ThumbnailGridMetrics.minimumSide
        await app.waitForChosenSize()
        await app.settle()
        let photos = try app.photosInArea()
        try #require(photos.count == 20)
        let before = try app.places(of: photos)
        for change in [BarChange.nothing, .filterRow, .nothing] {
            change.apply(to: app.model)
            await app.settle()
            #expect(try app.places(of: photos) == before, "\(change)")
        }
        for _ in 1...2 {
            app.model.folderSnapshotRevision += 1
            await app.settle()
            #expect(try app.places(of: photos) == before, "a refresh")
        }
        try await app.showLoupeAndGoBack(from: photos)
        #expect(try app.places(of: photos) == before, "Loupe view and back")
    }

    /// A filter brings the grid back to its place, here without a scroll bar. Where I scroll
    /// after that is my place, also when a message then needs one.
    @Test(arguments: PreferredScrollBars.all)
    func noPhotoMovesForAMessageAfterIScrolledFilteredPhotos(scrollBars: NSScroller.Style) async throws {
        let app = try await HostedApp.open(WindowKind.all[0].with(scrollBars), photos: 16)
        defer { app.close() }
        app.model.thumbnailSize = ThumbnailGridMetrics.minimumSide
        await app.waitForChosenSize()
        // The space of the filter row stays above the photos until I scroll.
        BarChange.filterRow.apply(to: app.model)
        await app.settle()
        try await app.scrollGrid(toEnd: false)
        BarChange.nothing.apply(to: app.model)
        await app.settle()
        app.model.probeFilter { _, _ in Set(10_001...10_008) }
        await app.model.filter(labels: [nil])
        await app.settle()
        let start = try app.gridStart()
        try await app.scrollGrid(by: 300)
        try #require(try app.gridStart() < start)
        let photos = try app.photosInArea()
        try #require(photos.count == 8)
        let before = try app.places(of: photos)
        let width = try app.gridClip().bounds.width
        for change in [BarChange.oneMessage, .threeMessages] {
            change.apply(to: app.model)
            await app.settle()
            #expect(try app.places(of: photos) == before, "\(change)")
        }
        try #require(try (app.gridClip().bounds.width < width) == (scrollBars == .legacy), "a scroll bar appeared")
    }

    /// Too few photos are left to stay where they were, so they begin below the bars. That is
    /// their place from then on, also if the bars go in Loupe view.
    @Test func photosThatHadToMoveStayInTheirNewPlace() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.go(to: .middle)
        BarChange.filterRow.apply(to: app.model)
        await app.settle()
        // The row at the top is gone with all before it, and the next one stays in view.
        let next = try #require(try app.photosInView().range.first {
            try app.cellFrame(ofItem: $0).maxY < app.uncoveredGridFrame().maxY - 200
        })
        try await app.showPhotos(numbers: next + 1...200)
        #expect(try app.barsEnd() - app.cellFrame(ofItem: 0).maxY == ThumbnailGridMetrics.gridInset)
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        try await app.showLoupeAndGoBack(from: photos) { BarChange.nothing.apply(to: app.model) }
        #expect(try app.places(of: photos) == before)
    }

    /// The last photos stay above the space of the filmstrip that gave way to messages. That
    /// is still their place if the filter row comes while smaller ones all fit.
    @Test func thePlaceAtTheEndIsKeptWhileAllPhotosFit() async throws {
        let app = try await HostedApp.open(WindowKind.all[0], photos: 6)
        defer { app.close() }
        try await app.scrollGrid(toEnd: true)
        try #require(app.filmstrip != nil)
        let size = app.model.thumbnailSize
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        BarChange.threeMessages.apply(to: app.model)
        await app.settle()
        try #require(app.filmstrip == nil)
        app.model.thumbnailSize = ThumbnailGridMetrics.minimumSide
        await app.waitForChosenSize()
        await app.settle()
        BarChange.filterRow.apply(to: app.model)
        await app.settle()
        app.model.thumbnailSize = size
        await app.waitForChosenSize()
        await app.settle()
        #expect(try app.places(of: photos) == before)
    }

    /// The refresh notes the place anew. It is still the one that I scrolled to below the
    /// message, whose first photo is another one than without it.
    @Test func anotherSizeAndBackEndsWhereItBeganAlsoAfterAMessageAndARefresh() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        BarChange.filterRow.apply(to: app.model)
        await app.settle()
        try app.scrollGrid(to: 1_330)
        BarChange.nothing.apply(to: app.model)
        await app.settle()
        app.model.folderSnapshotRevision += 1
        await app.settle()
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        let size = app.model.thumbnailSize
        for size in [size + 40, size] {
            app.model.thumbnailSize = size
            await app.waitForChosenSize()
            await app.settle()
        }
        #expect(try app.places(of: photos) == before)
    }

    // MARK: - Every photo can be reached

    @Test func atTheTopAMessageCoversTheFirstRowUntilIScrollUp() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        BarChange.filterRow.apply(to: app.model)
        await app.settle()
        #expect(try !app.showsWholeCell(ofItem: 0))
        try await app.scrollGrid(toEnd: false)
        #expect(try app.showsWholeCell(ofItem: 0))

        // The photos stay there without the messages too, until I have scrolled down.
        let place = try app.cellFrame(ofItem: 0)
        BarChange.nothing.apply(to: app.model)
        await app.settle()
        #expect(try app.cellFrame(ofItem: 0) == place)
        try await app.scrollGrid(by: -20)
        #expect(try app.cellFrame(ofItem: 0) == place, "there is nothing farther up")
        try app.scrollGrid(to: 300)
        try await app.scrollGrid(toEnd: false)
        #expect(try app.window.contentLayoutRect.maxY - app.cellFrame(ofItem: 0).maxY == ThumbnailGridMetrics.gridInset)
    }

    @Test(arguments: WindowKind.all)
    fileprivate func aFolderThatOpensWithMessagesStartsBelowThem(kind: WindowKind) async throws {
        let model = PreviewFixtures.makeModel()
        model.showsRightPanel = kind.showsPanel
        BarChange.filterRow.apply(to: model)
        let app = await HostedApp(model, size: kind.size)
        defer { app.close() }
        #expect(try app.showsAnyBar)
        #expect(try app.barsEnd() - app.cellFrame(ofItem: 0).maxY == ThumbnailGridMetrics.gridInset)
        #expect(try app.showsWholeCell(ofItem: 0))
    }

    @Test(arguments: WindowKind.all)
    fileprivate func theArrowKeysLeaveNoPhotoBelowAMessage(kind: WindowKind) async throws {
        let app = try await HostedApp.open(kind, photos: 60)
        defer { app.close() }
        BarChange.filterRow.apply(to: app.model)
        app.model.selectItem(10_020)
        await app.settle()
        #expect(try app.showsWholeCell(ofItem: 19), "selected elsewhere")
        app.window.makeFirstResponder(try app.grid())
        for key in [HostedApp.Key.down, .down, .right, .up, .up, .up, .left, .up] {
            try await app.press(key)
            let index = Int(try #require(app.model.selectedItemID)) - 10_001
            #expect(try app.showsWholeCell(ofItem: index), "photo \(index) after \(key)")
        }
    }

    // MARK: - The mouse, the keyboard and VoiceOver

    @Test func noClickGoesThroughAMessage() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.go(to: .middle)
        for change in [BarChange.oneMessage, .filterRow, .onlyFilterRow] {
            change.apply(to: app.model)
            await app.settle()
            let grid = try app.gridFrame()
            let end = try app.barsEnd()
            try #require(end < grid.maxY)
            for y in stride(from: end + 1, to: grid.maxY, by: 4) {
                for x in stride(from: grid.minX + 2, to: grid.maxX, by: 30) {
                    let view = try #require(try app.viewUnderMouse(at: NSPoint(x: x, y: y)))
                    #expect(try !view.isDescendant(of: #require(app.grid().enclosingScrollView)), "\(x), \(y)")
                }
            }
            // Right below it, the photos get the click.
            let below = try #require(try app.viewUnderMouse(at: NSPoint(x: grid.midX, y: end - 1)))
            #expect(try below.isDescendant(of: app.grid()), "\(change)")
        }
    }

    @Test func voiceOverReadsTheMessagesThenTheFilterThenThePhotos() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        BarChange.filterRow.apply(to: app.model)
        await app.settle()
        let names = try app.namesInVoiceOverOrder().filter {
            ["Messages", "Filter", "Items in Photos", "Photo toolbar", "Filmstrip"].contains($0)
        }
        #expect(names == ["Messages", "Filter", "Items in Photos", "Photo toolbar", "Filmstrip"])
    }

    /// Escape dismisses a message and leaves the keyboard where it was.
    @Test func escapeDismissesAMessageAndLeavesThePhotosAlone() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.go(to: .middle)
        app.model.sortError = .notChanged(.sorting)
        app.window.makeFirstResponder(try app.grid())
        await app.settle()
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        #expect(app.window.performKeyEquivalent(with: try app.keyEvent(.escape)))
        await app.settle()
        #expect(app.model.sortError == nil)
        #expect(app.window.firstResponder === (try app.grid()))
        #expect(try app.places(of: photos) == before)
    }

    /// As when I hide a panel that has the keyboard.
    @Test(arguments: [false, true])
    func thePhotosTakeTheKeyboardOfAMessageThatIsGone(isLoupe: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        app.model.selectItem(10_002)
        if isLoupe { app.model.openLoupe() }
        BarChange.filterRow.apply(to: app.model)
        await app.settle()
        func photos() throws -> NSView { try isLoupe ? #require(app.largePhoto) : app.grid() }
        try await app.focusButton("Dismiss Sort Message")
        // Another one goes, and the keyboard stays.
        app.model.rescanError = nil
        await app.settle()
        #expect(try app.focusedButtons().keys.contains("Dismiss Sort Message"))
        app.model.sortError = nil
        await app.settle()
        #expect(app.window.firstResponder === (try photos()))
    }

    /// Many messages scroll in the smallest window. A new danger is above them, so it would be
    /// out of view.
    @Test(arguments: [WindowKind.all[1], WindowKind.all[2]])
    fileprivate func aDangerIsSeenAtOnceAndLeavesPhotosAndKeyboardAlone(kind: WindowKind) async throws {
        let app = try await HostedApp.open(kind)
        defer { app.close() }
        try await app.go(to: .middle)
        BarChange.longMessage.apply(to: app.model)
        app.model.labelError = .failed
        app.model.folderListingError = .init(folderName: "Trips", reason: .timedOut)
        await app.settle()
        try await app.focusButton("Dismiss Photo Message")
        let area = try #require(app.messageArea)
        if kind.showsPanel, kind.size == HostedApp.smallest {
            try #require(area.contentView.bounds.minY > 0, "the first messages are out of view")
        }
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)

        app.model.catalogBackupStatus = CatalogBackupStatus(folder: PreviewFixtures.backupFolder, isCatalogDamaged: true)
        await app.settle()

        let visible = area.convert(area.bounds, to: nil)
        #expect(area.contentView.bounds.minY == 0)
        let texts = try app.controls(["AXStaticText"], inside: "Messages") {
            $0.value(forKey: "accessibilityValue") as? String ?? ""
        }
        let danger = try #require(texts.first { $0.key.hasPrefix("Urgent: The catalog is damaged.") })
        let buttons = try app.buttons()
        for name in ["Show Backups in Finder", "How to Restore"] {
            let frame = try #require(buttons[name])
            #expect(visible.contains(app.window.convertFromScreen(frame)), "\(name)")
        }
        #expect(visible.contains(app.window.convertFromScreen(danger.value)))
        #expect(try app.focusedButtons().keys.contains("Dismiss Photo Message"))
        #expect(try app.places(of: photos) == before)
        #expect(try app.photosInArea() == photos)
    }

    @Test func aMessageThatHadTheKeyboardBeforeTakesItFromNobody() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        app.model.sortError = .notChanged(.sorting)
        await app.settle()
        try await app.focusButton("Dismiss Sort Message")
        let filmstrip = try #require(app.filmstrip)
        app.window.makeFirstResponder(filmstrip)
        await app.settle()
        app.model.sortError = nil
        await app.settle()
        #expect(app.window.firstResponder === filmstrip)
    }

    // MARK: - What isn't the grid

    /// Nothing covers the large photo, and the grid is where it was when it comes back.
    @Test func inLoupeViewTheMessagesStandAboveThePhoto() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.go(to: .middle)
        BarChange.oneMessage.apply(to: app.model)
        app.model.selectItem(Int64(10_001 + (try app.photosInView().range.lowerBound + 9)))
        await app.settle()
        try #require(try app.showsWholeCell(ofItem: Int(try #require(app.model.selectedItemID)) - 10_001))
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        app.model.openLoupe()
        await app.settle()
        for change in [BarChange.filterRow, .oneMessage, .onlyFilterRow] {
            change.apply(to: app.model)
            await app.settle()
            let photo = try #require(app.largePhoto?.enclosingScrollView)
            #expect(try app.showsAnyBar)
            #expect(try photo.convert(photo.bounds, to: nil).maxY <= app.barsEnd(), "\(change)")
        }
        app.model.closeLoupe()
        await waitUntil { app.largePhoto == nil }
        await app.settle()
        #expect(try app.places(of: photos) == before)
    }

    /// The grid shows the photo that I looked at, whatever covers its place now.
    @Test func thePhotoOfLoupeViewIsNotBelowAMessageThatCameThere() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.click(0, in: app.grid())
        app.model.openLoupe()
        await app.settle()
        BarChange.filterRow.apply(to: app.model)
        await app.settle()
        app.model.closeLoupe()
        await waitUntil { app.largePhoto == nil }
        await app.settle()
        #expect(try app.showsWholeCell(ofItem: 0))
    }

    @Test func theTextOfAnEmptyFolderIsNotCovered() async throws {
        let model = PreviewFixtures.makeModel(selection: .emptyFolder)
        let app = await HostedApp(model)
        defer { app.close() }
        BarChange.filterRow.apply(to: model)
        await app.settle()
        let texts = try app.controls(["AXStaticText"]) { $0.value(forKey: "accessibilityValue") as? String ?? "" }
        let text = try #require(texts.first { $0.key.hasPrefix("No photos or videos") })
        #expect(try app.window.convertFromScreen(text.value).maxY <= app.barsEnd())
    }

    // MARK: - How they come and go

    /// The rules of the motion grammar in DESIGN.md.
    @Test(arguments: [false, true])
    func aMessageSlidesInOrFadesWithReduceMotion(isReduced: Bool) async throws {
        #expect(Motion.arrival == 0.18)
        #expect(Motion.departure == 0.12)
        let app = try await HostedApp.open()
        defer { app.close() }
        app.model.sortError = .notChanged(.sorting)
        await app.settle()
        func lowerEdge() throws -> CGFloat {
            let area = try #require(app.messageArea)
            return area.convert(area.bounds, to: nil).minY
        }
        let end = try lowerEdge()
        app.model.sortError = nil
        await app.settle()
        #expect(app.messageArea == nil)
        try await withStoppedMotion(isReduced: isReduced) { () async throws in
            app.model.sortError = .notChanged(.sorting)
            await waitUntil { app.messageArea != nil }
            await waitUntilMainThreadIsIdle()
            // It begins under the window's toolbar, or is in its place and only fades in.
            let start = try lowerEdge()
            #expect(isReduced ? start == end : start > end + 20)
        }
    }

    /// What goes takes less time than what comes, so each has a time of its own.
    @Test(arguments: [false, true])
    func aMessageHasOneTimeForComingAndAnotherForGoing(isReduced: Bool) async throws {
        /// In a window of its own each time. The filter row is still on its way after the first
        /// part, so `settle` in the second one could take a minute.
        func openWithFilterRow() async throws -> HostedApp {
            let app = try await HostedApp.open()
            app.model.filtering.showsBar = true
            await app.settle()
            return app
        }
        let coming = try await openWithFilterRow()
        defer { coming.close() }
        try await withStoppedMotion(.coming, isReduced: isReduced) { () async throws in
            coming.model.sortError = .notChanged(.sorting)
            await waitUntil { coming.messageArea != nil }
            coming.model.sortError = nil
            await waitUntil { coming.messageArea == nil }
        }
        let going = try await openWithFilterRow()
        defer { going.close() }
        try await withStoppedMotion(.going, isReduced: isReduced) { () async throws in
            going.model.sortError = .notChanged(.sorting)
            await going.settle()
            going.model.sortError = nil
            await waitUntil { (try? going.buttons()["Dismiss Sort Message"]) == nil }
            await waitUntilMainThreadIsIdle()
            #expect(going.messageArea != nil)
        }
    }

    /// The same if the filter row comes at the moment when the message goes.
    @Test(arguments: [false, true])
    func aMessageGoesFasterAlsoWhileSomethingElseComes(isReduced: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        app.model.sortError = .notChanged(.sorting)
        await app.settle()
        try await withStoppedMotion(.coming, isReduced: isReduced) { () async throws in
            app.model.sortError = nil
            app.model.filtering.showsBar = true
            await waitUntil { (try? app.buttons()["Color labels"]) != nil }
            await waitUntil { app.messageArea == nil }
        }
    }

    /// The large photo makes room at once, so a message on its way would lie over it.
    @Test func inLoupeViewAMessageIsThereAndGoneAtOnce() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        app.model.selectItem(10_002)
        app.model.openLoupe()
        await app.settle()
        try await withStoppedMotion { () async throws in
            app.model.sortError = .notChanged(.sorting)
            await app.settle()
            let area = try #require(app.messageArea)
            #expect(area.convert(area.bounds, to: nil).maxY <= app.window.contentLayoutRect.maxY)
            app.model.sortError = nil
            await app.settle()
            #expect(app.messageArea == nil)
        }
    }

    /// At first, nothing of it can be seen: neither through the title of the window nor
    /// through the messages that are there already.
    @Test(.enabled(if: PretendWindow.canBePictured, "The display is asleep"))
    func whatComesIsHiddenBehindWhatIsAboveIt() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        // Without the scroll bar, which shows for a moment.
        let grid = try app.gridFrame()
        let column = NSRect(
            x: grid.minX, y: grid.minY, width: grid.width - 20, height: app.window.frame.height - grid.minY)
        let title = NSRect(x: grid.minX, y: app.window.contentLayoutRect.maxY, width: 200, height: app.windowToolbarHeight)
        var before = try await app.window.picture(showing: [title])
        try await withStoppedMotion { () async throws in
            app.model.sortError = .notChanged(.sorting)
            await waitUntil { app.messageArea != nil }
            let now = try await app.window.picture(showing: [title])
            #expect(now.largestDifference(from: before, in: column) < 20, "a message")
        }
        app.model.sortError = nil
        await app.settle()
        app.model.rescanError = .volumeDisconnected
        await app.settle()
        before = try await app.window.picture(showing: [title])
        try await withStoppedMotion { () async throws in
            app.model.filtering.showsBar = true
            await waitUntil { (try? app.buttons()["Color labels"]) != nil }
            let now = try await app.window.picture(showing: [title])
            #expect(now.largestDifference(from: before, in: column) < 20, "the filter row")
        }
    }

    @Test(.enabled(if: PretendWindow.canBePictured, "The display is asleep"), arguments: [NSAppearance.Name.aqua, .darkAqua])
    func messagesCanBeReadOverAnyPhoto(appearance: NSAppearance.Name) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        app.window.appearance = NSAppearance(named: appearance)
        for photo in [NSColor.white, .black] {
            for number in 1...200 {
                app.model.thumbnails[Int64(10_000 + number)] = try loadedThumbnail(.square, color: photo)
            }
            try app.scrollGrid(to: 1_330)
            BarChange.filterRow.apply(to: app.model)
            await app.settle()
            let texts = try app.controls(["AXStaticText"], inside: "Messages") {
                $0.value(forKey: "accessibilityValue") as? String ?? ""
            }
            let count = try #require(app.controls(["AXStaticText"], inside: "Filter").values.first)
            let frames = (Array(texts.values) + [count]).map(app.window.convertFromScreen)
            #expect(texts.count == 3)
            let picture = try await app.window.picture(showing: frames)
            for frame in frames {
                #expect(picture.contrast(in: frame) >= 4.5, "\(frame) over \(photo)")
            }
        }
    }
}
#endif
