// Scenarios: features/thumbnails/loading-photos.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// MARK: - Where the photo will be

/// A photo as the catalog has it, and as it is seen.
private struct TurnedPhoto {
    let width, height: Int
    let orientation: PhotoOrientation
    let seen: (width: Int, height: Int)

    static let all = [
        TurnedPhoto(width: 6_000, height: 4_000, orientation: .up, seen: (6_000, 4_000)),
        TurnedPhoto(width: 4_000, height: 6_000, orientation: .down, seen: (4_000, 6_000)),
        TurnedPhoto(width: 3_024, height: 3_024, orientation: .up, seen: (3_024, 3_024)),
        TurnedPhoto(width: 6_000, height: 4_000, orientation: .right, seen: (4_000, 6_000)),
        TurnedPhoto(width: 6_000, height: 4_000, orientation: .leftMirrored, seen: (4_000, 6_000)),
        TurnedPhoto(width: 12_000, height: 1_500, orientation: .up, seen: (12_000, 1_500)),
    ]
}

/// The thumbnail that ImageIO makes of such a photo, with whole pixels.
@MainActor
private func thumbnail(of size: (width: Int, height: Int)) throws -> ThumbnailState {
    let scale = 512 / Double(max(size.width, size.height))
    return try busyThumbnail(
        width: Int((Double(size.width) * scale).rounded()), height: Int((Double(size.height) * scale).rounded()))
}

@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func thePlainAreaHasTheShapeOfThePhotoAsItIsSeen(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    for photo in TurnedPhoto.all {
        let seen = photo.seen
        let item = try cellItem(pixels: (photo.width, photo.height), orientation: photo.orientation)
        // The same cell for all, as while scrolling.
        shown.show(item, .loading)
        let plain = try shown.picture()
        let square = plain.thumbnail
        let scale = place.side / Double(max(seen.width, seen.height))
        let (width, height) = (Double(seen.width) * scale, Double(seen.height) * scale)
        let expected = CGRect(x: square.midX - width / 2, y: square.midY - height / 2, width: width, height: height)
        let gray = plain[square.midX, square.midY]
        let area = try #require(plain.bounds(in: square) { $0 == gray })
        for (edge, expectedEdge) in [
            (area.minX, expected.minX), (area.maxX, expected.maxX), (area.minY, expected.minY), (area.maxY, expected.maxY),
        ] {
            #expect(abs(edge - expectedEdge) <= 0.5, "\(seen): \(area), not \(expected)")
        }
        #expect(gray.saturation < 0.05)
        // One gray for the area and one for the square: no symbol and no word.
        #expect(plain.colors(in: square).count == (seen.width == seen.height ? 1 : 2), "\(seen)")
        #expect(shown.cell.line?.stringValue == "")

        shown.show(item, try thumbnail(of: seen))
        let photo = try shown.picture()
        if area.minY > square.minY + 1 {
            #expect(photo[square.midX, square.minY] == plain[square.midX, square.minY], "the square stays as it is")
        }
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func withoutItsSizeAPhotoHasThePlainSquare(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let shows: [() throws -> Void] = [
        { shown.show(try cellItem(), .loading) },
        { shown.show(try cellItem(pixels: (0, 0)), nil) },
        { shown.cell.configurePlaceholder(itemID: 2, layout: place.layout) },
    ]
    for show in shows {
        shown.show(try cellItem(label: .red, rating: .rejected, hasKeywords: true), try loadedThumbnail(.landscape))
        try show()
        let picture = try shown.picture()
        #expect(picture.colors(in: picture.thumbnail).count == 1)
        #expect(shown.cell.line?.stringValue == "")
    }
    // The last one has no name yet either, and doesn't say so.
    let texts = shown.cell.view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
    #expect(texts == ["", ""])
}

/// The thumbnail has whole pixels, so its shape differs a little from the photo's.
@MainActor
@Test(arguments: CellPlace.allCases)
func theBadgesStayWhenThePhotoArrives(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    func badges() throws -> [CGRect?] {
        [try shown.frame { $0.keywordBadge }, try shown.frame { $0.videoBadge }, try shown.frame { $0.missingBadge }]
    }
    for (width, height) in [(6_000, 4_000), (4_000, 6_000), (6_048, 4_024), (4_032, 3_024), (1_920, 1_080), (1_080, 1_920), (9_000, 1_111)] {
        let item = try cellItem(kind: .video, pixels: (width, height), isMissing: true, hasKeywords: true)
        shown.show(item, .loading)
        let before = try badges()
        #expect(before.allSatisfy { $0 != nil })
        let scale = 512 / Double(max(width, height))
        for rounding in [FloatingPointRoundingRule.down, .up] {
            shown.show(item, try busyThumbnail(
                width: Int((Double(width) * scale).rounded(rounding)), height: Int((Double(height) * scale).rounded(rounding))))
            #expect(try badges() == before, "\(width) by \(height)")
        }
    }
}

/// A video in the filmstrip is hardly higher than both together.
@MainActor
@Test(arguments: CellPlace.allCases)
func theSymbolOfAPhotoThatLoadsIsBesideTheBadges(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    for (width, height) in [(1_920, 1_080), (1_080, 1_920), (9_000, 2_000), (3_000, 3_000)] {
        shown.showLoading(try cellItem(kind: .video, pixels: (width, height), hasKeywords: true))
        let symbol = try #require(try shown.frame { cell in
            cell.pictureView?.subviews.first { ($0 as? NSImageView)?.image === PlaceholderSymbol.video.image }
        })
        #expect(abs(symbol.midX - (4 + place.side / 2)) <= 1)
        #expect(CGRect(x: 4, y: 4, width: place.side, height: place.side).contains(symbol), "\(symbol)")
        let badges = [try shown.frame { $0.keywordBadge }, try shown.frame { $0.videoBadge }].compactMap(\.self)
        #expect(badges.count == 2 && badges.allSatisfy { !$0.intersects(symbol) }, "\(symbol) and \(badges)")
        if place == .largestInGrid {
            #expect(abs(symbol.midY - (4 + place.side / 2)) <= 1, "in the middle, where there is room")
        }
    }
}

/// As with a file that changed since it was indexed.
@Test func aThumbnailOfAnotherShapeCountsMoreThanTheCatalog() throws {
    let thumbnail = try #require(PixelSize(width: 512, height: 341))
    #expect(ThumbnailArea.shape(ofThumbnail: thumbnail, photo: nil) == thumbnail)
    let photo = try #require(PixelSize(width: 6_000, height: 4_000))
    #expect(ThumbnailArea.shape(ofThumbnail: thumbnail, photo: photo) == photo)
    for other in [(4_000, 6_000), (4_000, 3_000), (512, 512)] {
        #expect(ThumbnailArea.shape(ofThumbnail: thumbnail, photo: PixelSize(width: other.0, height: other.1)) == thumbnail)
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func theLineBelowAPhotoSaysNothingAboutLoading(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    for (label, rating) in [(nil, .unrated), (.red, .unrated), (.purple, .stars(.five)), (nil, .rejected)] as [(ChidoriDomain.Label?, Rating)] {
        for isMissing in [false, true] {
            let item = try cellItem(isMissing: isMissing, label: label, rating: rating)
            var lines: Set<NSAttributedString> = []
            for state in [nil, .loading, try loadedThumbnail(.landscape)] as [ThumbnailState?] {
                shown.show(item, state)
                shown.cell.showsLoadingSymbol = true
                _ = try shown.picture()
                lines.insert(try #require(shown.cell.line).attributedStringValue)
            }
            #expect(lines.count == 1, "\(lines.map(\.string))")
        }
    }
}

// MARK: - A second of waiting

/// Time for one view that passes only when the test says so.
@MainActor
private final class TestClock {
    private let waiting: WaitingPhotos
    private(set) var now = ContinuousClock.now
    private var sleepers: [(end: ContinuousClock.Instant, wake: CheckedContinuation<Void, Never>)] = []

    var sleeperCount: Int { sleepers.count }

    init(_ waiting: WaitingPhotos) {
        self.waiting = waiting
        waiting.now = { [weak self] in self?.now ?? .now }
        waiting.sleep = { [weak self] in await self?.sleep($0) }
    }

    private func sleep(_ duration: Duration) async {
        let end = now + duration
        await withCheckedContinuation { sleepers.append((end, $0)) }
    }

    func advance(by duration: Duration) async {
        // A timer that was just started sleeps from now on and not from later.
        await waitUntilTimerSleeps()
        now += duration
        let awake = sleepers.filter { $0.end <= now }
        sleepers.removeAll { $0.end <= now }
        awake.forEach { $0.wake.resume() }
        await waitUntilTimerSleeps()
    }

    private func waitUntilTimerSleeps() async {
        await waitUntil { !self.waiting.isTiming || !self.sleepers.isEmpty }
    }

    /// So that no task waits forever.
    func end() {
        sleepers.forEach { $0.wake.resume() }
        sleepers.removeAll()
    }
}

@MainActor
@Test func photosThatWaitForASecondShareOneTimer() async {
    let waiting = WaitingPhotos()
    let clock = TestClock(waiting)
    defer { clock.end() }
    var looks = 0
    waiting.onLongWait = { looks += 1 }
    for id in 1...300 as ClosedRange<Int64> { waiting.begin(id) }
    await clock.advance(by: .milliseconds(900))
    #expect(clock.sleeperCount == 1)
    for id in 301...400 as ClosedRange<Int64> { waiting.begin(id) }
    // Once more changes nothing.
    waiting.begin(1)
    waiting.end(2)
    #expect((1...400).allSatisfy { !waiting.isWaitingLong($0) })

    await clock.advance(by: .milliseconds(100))
    #expect(looks == 1 && clock.sleeperCount == 1)
    #expect((1...400).filter { waiting.isWaitingLong($0) } == [1] + Array(3...300))
    await clock.advance(by: .milliseconds(890))
    #expect(looks == 1)
    await clock.advance(by: .milliseconds(10))
    #expect(looks == 2 && waiting.isWaitingLong(400))
    #expect(!waiting.isTiming && clock.sleeperCount == 0, "nothing is left to look for")

    // The user goes on and comes back, and waits anew.
    waiting.keep(only: [5])
    waiting.begin(6)
    #expect(waiting.isWaitingLong(5) && !waiting.isWaitingLong(6))
}

@MainActor
@Test func photosThatBeganAtDifferentMomentsGetTheirSymbolsTogether() async {
    let waiting = WaitingPhotos()
    let clock = TestClock(waiting)
    defer { clock.end() }
    var looks = 0
    waiting.onLongWait = { looks += 1 }
    for id in 1...100 as ClosedRange<Int64> {
        waiting.begin(id)
        await clock.advance(by: .milliseconds(10))
    }
    #expect(looks == 1)
    for _ in 1...100 { await clock.advance(by: .milliseconds(10)) }
    #expect(looks <= 5, "\(looks)")
    #expect((1...100).allSatisfy { waiting.isWaitingLong($0) }, "250 ms late at most")
}

/// A folder whose thumbnails never arrive by themselves, in one view.
@MainActor
private struct WaitingFolder {
    let folder: LargeFolder
    let view: SmallGrid
    let clock: TestClock

    var model: AppModel { folder.model }

    init(_ layout: ThumbnailGridViewLayout, names: [String] = (0..<100).map { String(format: "%03d.jpg", $0) }) async throws {
        folder = try await LargeFolder(names: names)
        folder.model.thumbnails.source = .never
        folder.model.releaseThumbnails()
        view = SmallGrid(model: folder.model, layout: layout)
        clock = TestClock(view.coordinator.waiting)
        await settle()
    }

    func remove() {
        view.coordinator.tearDown()
        clock.end()
        folder.remove()
    }

    /// Passes changes on, as SwiftUI does, until the details of all photos in view are there.
    func settle() async {
        await waitUntil {
            view.update()
            return !view.shownItemIDs.isEmpty && view.shownItemIDs.allSatisfy { folder.item($0) != nil }
        }
        await waitUntilMainThreadIsIdle()
        view.update()
    }

    var cells: [ThumbnailCollectionItem] {
        view.collectionView.indexPathsForVisibleItems().sorted().compactMap {
            view.collectionView.item(at: $0) as? ThumbnailCollectionItem
        }
    }

    /// What loading it does in the end.
    func arrive(_ cell: ThumbnailCollectionItem) throws {
        model.thumbnails[try #require(cell.representedItemID)] = try loadedThumbnail(.landscape)
        view.update()
    }

    func arriveAll() throws {
        for id in try #require(model.folderContents).snapshot.itemIDs {
            model.thumbnails[id] = try loadedThumbnail(.landscape)
        }
        view.update()
    }
}

private extension ThumbnailSource {
    static let never = ThumbnailSource(
        cached: { _ in
            try await Task.sleep(for: .seconds(100_000))
            return nil
        },
        makeRequest: { _ in throw CancellationError() }, load: { _, _ in throw CancellationError() },
        decode: { _, _, _ in throw CancellationError() })
}

private let layouts = [ThumbnailGridViewLayout.grid, .filmstrip]

@MainActor
@Test(arguments: layouts)
func aPhotoGetsASymbolAfterASecond(layout: ThumbnailGridViewLayout) async throws {
    let waiting = try await WaitingFolder(layout)
    defer { waiting.remove() }
    try #require(waiting.cells.count > 2 && waiting.cells.allSatisfy { $0.isWaiting })
    try waiting.arrive(waiting.cells[0])
    await waiting.clock.advance(by: .milliseconds(999))
    #expect(waiting.cells.allSatisfy { !$0.showsLoadingSymbol })
    await waiting.clock.advance(by: .milliseconds(251))
    #expect(waiting.cells.map(\.showsLoadingSymbol) == waiting.cells.indices.map { $0 > 0 }, "but the one that is there")

    // The photos stay in view, but AppKit gives them other cells.
    waiting.model.folderSnapshotRevision += 1
    await waiting.settle()
    #expect(waiting.cells.map(\.showsLoadingSymbol) == waiting.cells.indices.map { $0 > 0 })
    try waiting.arrive(waiting.cells[1])
    #expect(!waiting.cells[1].showsLoadingSymbol)

    // Others begin to wait when they come into view.
    layout == .grid ? waiting.view.scroll(toOffset: 2_000) : waiting.view.scroll(toDistance: 2_000)
    await waiting.settle()
    try #require(waiting.cells.allSatisfy { $0.isWaiting })
    #expect(waiting.cells.allSatisfy { !$0.showsLoadingSymbol })
    await waiting.clock.advance(by: .milliseconds(1_250))
    #expect(waiting.cells.allSatisfy { $0.showsLoadingSymbol })
    #expect(waiting.clock.sleeperCount == 0)
}

// MARK: - The fade

@MainActor
private func scrolledByUser(_ view: SmallGrid) {
    NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: view.scrollView)
}

extension WindowTests {
    private func withFades(isReduced: Bool = false, _ body: () async throws -> Void) async throws {
        let before = (Motion.timeScale, Motion.isReduced)
        defer { (Motion.timeScale, Motion.isReduced) = before }
        (Motion.timeScale, Motion.isReduced) = ((1, 1), { isReduced })
        try await body()
    }

    @Test(arguments: layouts, [false, true])
    func aPhotoThatIWaitedForFadesIn(layout: ThumbnailGridViewLayout, isReduced: Bool) async throws {
        try await withFades(isReduced: isReduced) {
            let waiting = try await WaitingFolder(layout)
            defer { waiting.remove() }
            try #require(waiting.cells.count > 2)
            try waiting.arrive(waiting.cells[1])
            #expect(waiting.cells.map(\.isFadingIn) == waiting.cells.indices.map { $0 == 1 && !isReduced })
            #expect(waiting.cells[1].pictureView?.image != nil, "it is there at once, whatever moves")
            let fade = waiting.cells[1].pictureView?.layer?.animation(forKey: kCATransition)
            #expect(isReduced || fade?.duration == 0.1)
        }
    }

    @Test(arguments: layouts)
    func whileIScrollPhotosAppearAtOnce(layout: ThumbnailGridViewLayout) async throws {
        try await withFades {
            let waiting = try await WaitingFolder(layout)
            defer { waiting.remove() }
            scrolledByUser(waiting.view)
            await waiting.clock.advance(by: .milliseconds(100))
            try waiting.arrive(waiting.cells[0])
            #expect(waiting.cells.allSatisfy { !$0.isFadingIn })
            await waiting.clock.advance(by: .milliseconds(100))
            try waiting.arrive(waiting.cells[1])
            #expect(waiting.cells[1].isFadingIn, "the photos stand still again")
        }
    }

    /// The keys scroll the grid themselves.
    @Test func whileIScrollWithTheKeysPhotosAppearAtOnce() async throws {
        try await withFades {
            let waiting = try await WaitingFolder(.grid)
            defer { waiting.remove() }
            waiting.view.coordinator.move(.right, extending: false)
            try waiting.arrive(waiting.cells[0])
            #expect(waiting.cells[0].isFadingIn, "that scrolled nothing")
            for _ in 0..<10 { waiting.view.coordinator.move(.down, extending: false) }
            await waiting.settle()
            try waiting.arrive(waiting.cells[0])
            #expect(!waiting.cells[0].isFadingIn)
        }
    }

    /// #138: neither photos that were there nor any that arrive with the refresh.
    @Test(arguments: layouts)
    func aRefreshFadesNothing(layout: ThumbnailGridViewLayout) async throws {
        try await withFades {
            let waiting = try await WaitingFolder(layout)
            defer { waiting.remove() }
            let first = waiting.cells[0]
            waiting.model.thumbnails[try #require(first.representedItemID)] = try loadedThumbnail(.landscape)
            waiting.model.folderSnapshotRevision += 1
            await waiting.settle()
            #expect(waiting.cells[0].pictureView?.image != nil)
            #expect(waiting.cells.allSatisfy { !$0.isFadingIn })
            await waiting.model.refreshLibrary()
            await waiting.settle()
            #expect(waiting.cells[0].pictureView?.image != nil)
            #expect(waiting.cells.allSatisfy { !$0.isFadingIn })
        }
    }

    /// The same cells get other photos while the fades of the last ones may still go on.
    @Test(arguments: layouts)
    func aCellThatIsUsedAgainDoesNotFade(layout: ThumbnailGridViewLayout) async throws {
        try await withFades {
            let waiting = try await WaitingFolder(layout)
            defer { waiting.remove() }
            try waiting.arriveAll()
            try #require(waiting.cells.allSatisfy { $0.isFadingIn })
            for place in stride(from: CGFloat(300), through: 3_000, by: 300) {
                layout == .grid ? waiting.view.scroll(toOffset: place) : waiting.view.scroll(toDistance: place)
                await waiting.settle()
            }
            #expect(waiting.cells.allSatisfy { $0.pictureView?.image != nil && !$0.isFadingIn })
        }
    }

    /// A label or a rating is a change of the same photo.
    @Test func onlyThePhotoFades() async throws {
        try await withFades {
            let shown = CellOnScreen(.smallestInGrid)
            defer { shown.close() }
            let photo = try loadedThumbnail(.landscape)
            @MainActor func show(_ item: MediaItem, _ state: ThumbnailState?) {
                shown.cell.configure(item: item, state: state, labels: .colors, layout: .grid, fadesIn: true)
            }
            show(try cellItem(), photo)
            #expect(!shown.cell.isFadingIn, "it was there already")
            show(try cellItem(label: .red), photo)
            #expect(!shown.cell.isFadingIn)
            show(try cellItem(), .loading)
            #expect(!shown.cell.isFadingIn)
            show(try cellItem(), .unavailable)
            #expect(!shown.cell.isFadingIn, "a symbol")
            show(try cellItem(), photo)
            #expect(!shown.cell.isFadingIn, "it didn't look as if it were loading")
            shown.cell.configurePlaceholder(itemID: 2)
            show(try cellItem(), photo)
            #expect(!shown.cell.isFadingIn, "another photo")
            shown.cell.configurePlaceholder(itemID: 1)
            show(try cellItem(), photo)
            #expect(shown.cell.isFadingIn)
            show(try cellItem(label: .red), photo)
            #expect(shown.cell.isFadingIn, "a label doesn't end it")
        }
    }
}
#endif
