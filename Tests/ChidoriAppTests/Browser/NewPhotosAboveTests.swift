// Covers "New photos don't move the ones at the start either" and the scenarios about the button
// for new photos above in features/browsing/folder-refresh.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The catalog gives new photos higher IDs than all others. Those with a lower number than
/// 5,000 are new and come first.
private func itemID(_ number: Int) -> Int64 {
    Int64(number < 5_000 ? 21_000 - number : 10_000 + number)
}

@MainActor
private extension HostedApp {
    /// Opens a folder with the photos from `first` on. A refresh that finds a lower number has
    /// found new photos that come first.
    static func open(
        from first: Int = 5_000, to last: Int = 5_300, size: NSSize = NSSize(width: 960, height: 900),
        scrollBars: NSScroller.Style? = nil
    ) async throws -> HostedApp {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: size, scrollBars: scrollBars)
        try await app.show(first...last)
        // As if the folder had just been opened with them.
        app.model.forgetNewPhotos()
        return app
    }

    func show(_ numbers: ClosedRange<Int>, settles: Bool = true) async throws {
        try await showPhotos(numbers: numbers, id: itemID, settles: settles)
    }

    var itemIDs: [Int64] { model.folderContents?.snapshot.itemIDs ?? [] }

    /// Lets a refresh find these photos.
    func refresh(_ itemIDs: [Int64]) async throws {
        let folder = try #require(model.folderContents?.folder)
        model.showFolderContents(FolderContents(
            folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: itemIDs), items: []))
        await settle()
    }

    func refresh(_ change: (inout [Int64]) -> Void) async throws {
        var itemIDs = itemIDs
        change(&itemIDs)
        try await refresh(itemIDs)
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
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
        await settle()
    }

    /// The same photos as numbers, with the places of their cells.
    func places(ofNumbers numbers: [Int]) throws -> [NSRect] {
        return try numbers.map { number in
            let index = try #require(itemIDs.firstIndex(of: itemID(number)))
            return try cellFrame(ofItem: index)
        }
    }

    func numbersInView() throws -> [Int] {
        return try photosInView().range.map { index in Int(itemIDs[index] > 16_000 ? 21_000 - itemIDs[index] : itemIDs[index] - 10_000) }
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

/// Which photos are news, worked out by looking at each one.
@MainActor
private struct NewsByHand {
    private(set) var itemIDs: [Int64]
    private var unseen: Set<Int64> = []
    /// The newest photo that the test has made up.
    var highest: Int64
    private var newest: Int64
    /// The topmost photo at the last look, unless there are others since.
    private var topmost: Int?

    init(_ itemIDs: [Int64]) {
        self.itemIDs = itemIDs
        newest = itemIDs.max() ?? 0
        highest = newest
    }

    /// A refresh finds these photos.
    mutating func find(_ found: [Int64]) {
        guard found != itemIDs else {
            return
        }
        itemIDs = found
        unseen.formUnion(found.filter { $0 > newest })
        newest = max(newest, highest)
        topmost = nil
    }

    /// What the user sees isn't news anymore, nor what is below that once they went up. Returns
    /// how many of the others are above.
    @discardableResult
    mutating func look(at app: HostedApp, isScrolled: Bool = false) throws -> Int {
        try #require(app.itemIDs == itemIDs)
        let inView = try app.photosInView().range
        if isScrolled, inView.lowerBound < topmost ?? 0 {
            unseen.subtract(itemIDs[inView.lowerBound...])
        }
        unseen.subtract(itemIDs[inView])
        topmost = inView.lowerBound
        return itemIDs[..<inView.lowerBound].count(where: unseen.contains)
    }
}

/// Every number that the button gets, in their order.
@MainActor
private final class ShownNumbers {
    private(set) var numbers: [Int] = []
    private let model: AppModel

    init(_ model: AppModel) {
        self.model = model
        observe()
    }

    private func observe() {
        withObservationTracking { _ = model.newPhotosAbove } onChange: { [weak self] in
            // It has the new value only after this.
            Task { @MainActor in
                guard let self else { return }
                self.numbers.append(self.model.newPhotosAbove)
                self.observe()
            }
        }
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
            try await app.show(first...5_300)
            #expect(try app.places(ofNumbers: numbers) == before, "\(rows) rows")
            #expect(try app.newPhotosText() == "\((5_000 - first).formatted()) new photos above")
        }
        // Below the bars, over the photos.
        let button = try #require(try app.newPhotosButton()).frame
        #expect(try button.maxY < app.barsEnd() && button.maxY > app.barsEnd() - 20, "\(button)")
        #expect(try abs(button.midX - app.gridFrame().midX) < 1)
        #expect(try app.gridFrame().maxY == app.window.frame.height, "nothing is pushed")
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
            try await app.show(first...5_300)
            #expect(try app.newPhotosText() == text)
            #expect(app.window.firstResponder === (try app.grid()))
        }
        #expect(await announcements.said(in: app) == ["12 new photos above"])
        // Later ones are news again, but not those that come back.
        try await app.show(4_998...5_300)
        #expect(await announcements.said(in: app) == ["2 new photos above"])
    }

    /// What I see isn't above, although it is new.
    @Test func newPhotosInViewAreNotCounted() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        let columns = try app.columns
        try #require(columns > 2)
        try await app.show(4_999...5_300)
        #expect(try app.newPhotosText() == nil, "it is in the first row")
        #expect(try app.isAtStart())
        try await app.show((4_999 - columns)...5_300)
        // The former first photo is in the second row now, after one of the new ones.
        #expect(try app.newPhotosText() == "\(columns) new photos above")
    }

    /// My photo keeps its place, and the row before it gets a new one. That is in view too.
    @Test func newPhotosBetweenTheTopmostAndMineAreNotCounted() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 2_000)
        await app.settle()
        let (topmost, columns) = (try app.photosInView().range.lowerBound, try app.columns)
        app.model.selectItem(app.itemIDs[topmost + columns])
        await app.settle()
        try #require(try app.photosInView().range.lowerBound == topmost)
        try await app.refresh { $0.insert(20_000, at: topmost + 1) }
        #expect(try app.photosInView().range.contains(topmost + 1))
        #expect(try app.newPhotosText() == nil)
        try await app.refresh { $0.insert(contentsOf: 20_001...20_003, at: 5) }
        #expect(try app.newPhotosText() == "3 new photos above")
    }

    /// Those that I pass on my way up are below then, and no news on my way back.
    @Test func newPhotosThatIPassedAreNotCounted() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 6_000)
        await app.settle()
        let topmost = try app.photosInView().range.lowerBound
        try await app.refresh { itemIDs in
            itemIDs.insert(contentsOf: 20_000..<20_012, at: topmost - 10)
            itemIDs.insert(contentsOf: 20_012..<20_015, at: 1)
        }
        try #require(try app.newPhotosText() == "15 new photos above")
        try app.scrollGrid(to: 1_000)
        await app.settle()
        #expect(try app.newPhotosText() == "3 new photos above")
        try app.scrollGrid(to: 6_000)
        await app.settle()
        #expect(try app.newPhotosText() == "3 new photos above")
    }

    @Test func newPhotosAreCountedAlsoIfOthersGo() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 4_000)
        await app.settle()
        try await app.refresh { $0.replaceSubrange(0..<5, with: 20_000..<20_005) }
        #expect(try app.newPhotosText() == "5 new photos above")
        try await app.refresh { $0.remove(at: 9) }
        #expect(try app.newPhotosText() == "5 new photos above")
    }

    /// chidori recognizes a moved photo, which gets its old ID back.
    @Test func aPhotoThatChidoriRecognizesIsNotNew() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 4_000)
        await app.settle()
        try await app.refresh { $0.insert(500, at: 0) }
        #expect(try app.newPhotosText() == nil)
    }

    /// All photos in view are gone, so none can keep its place. The number stays true, and the
    /// button stays there all the time.
    @Test func theButtonStaysWhenNoPhotoCanKeepItsPlace() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 4_000)
        await app.settle()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        try await app.show(4_988...5_300)
        try #require(try app.newPhotosText() == "12 new photos above")
        let shown = ShownNumbers(app.model)
        let inView = try app.photosInView().range
        try await app.refresh { itemIDs in
            itemIDs.removeSubrange(inView.lowerBound - 3...inView.upperBound + 3)
            itemIDs.insert(contentsOf: 20_500..<20_505, at: 0)
        }
        #expect(try app.newPhotosText() == "17 new photos above")
        #expect(shown.numbers == [17])
        #expect(await announcements.said(in: app) == ["12 new photos above"])
    }

    /// Two rows of large thumbnails are in view there, each less than half, so none tells where I
    /// am.
    @Test func theButtonStaysInALowWindow() async throws {
        let app = try await HostedApp.open(size: HostedApp.smallest)
        defer { app.close() }
        app.model.thumbnailSize = ThumbnailGridMetrics.maximumSide
        await app.waitForChosenSize()
        app.model.sortError = .notChanged(.sorting)
        app.model.rescanError = .volumeDisconnected
        app.model.mediaActionError = .fileNotFound
        app.model.mediaActionErrorItemName = String(repeating: "a long name ", count: 20) + ".jpg"
        app.model.filtering.showsBar = true
        await app.settle()
        try app.scrollGrid(to: 9_000)
        await app.settle()
        let index = try #require(try app.grid().indexPathsForVisibleItems().map(\.item).min())
        try await app.scrollGrid(by: app.uncoveredGridFrame().midY - app.cellFrame(ofItem: index).minY)
        let uncovered = try app.uncoveredGridFrame()
        for cell in try app.grid().indexPathsForVisibleItems().map({ try app.cellFrame(ofItem: $0.item) }) {
            try #require(!HostedApp.isHalf(cell, in: uncovered), "\(cell) in \(uncovered)")
        }
        let shown = ShownNumbers(app.model)
        try await app.show(4_988...5_300)
        try await app.show(4_983...5_300)
        #expect(shown.numbers == [12, 17])
    }

    /// The number is exact whatever happens in whatever order. The test finds it out by looking
    /// at each photo.
    ///
    /// The first six seeds have a window of each height with either kind of scroll bars.
    @Test(arguments: layoutSeeds(1...18, inMerge: 6))
    func theNumberIsExactThroughAnyOrderOfChanges(seed: UInt64) async throws {
        var random = SplitMix64(seed: seed)
        let heights: [CGFloat] = [900, 600, 1_200]
        var size = NSSize(width: 960, height: heights[Int(seed) % heights.count])
        let app = try await HostedApp.open(size: size, scrollBars: (seed - 1) / 3 % 2 == 0 ? .overlay : .legacy)
        defer { app.close() }
        let model = app.model
        try app.scrollGrid(to: 4_000)
        await app.settle()
        var news = NewsByHand(app.itemIDs)
        try news.look(at: app)
        var gone: [Int64] = []
        var steps: [String] = []

        func refresh(keepingActive: Bool = false) async throws {
            var itemIDs = app.itemIDs
            let active = keepingActive ? model.selection.activeID : nil
            if Bool.random(using: &random) {
                let start = Int.random(in: 0..<itemIDs.count, using: &random)
                let count = [1, 5, 40].randomElement(using: &random)!
                let range = start..<min(itemIDs.count, start + count)
                gone += itemIDs[range].filter { $0 != active }
                itemIDs.replaceSubrange(range, with: itemIDs[range].filter { $0 == active })
                steps.append("\(range) go")
            }
            for _ in 0..<Int.random(in: 0...2, using: &random) {
                let start = Int.random(in: 0...itemIDs.count, using: &random)
                let count = Int64([1, 2, 12, 70].randomElement(using: &random)!)
                itemIDs.insert(contentsOf: news.highest + 1...news.highest + count, at: start)
                news.highest += count
                steps.append("\(count) new at \(start)")
            }
            if Bool.random(using: &random), let back = gone.popLast() {
                itemIDs.insert(back, at: Int.random(in: 0...itemIDs.count, using: &random))
                steps.append("\(back) comes back")
            }
            news.find(itemIDs)
            try await app.refresh(itemIDs)
        }

        for _ in 1...40 {
            var isScrolled = false
            switch Int.random(in: 0..<9, using: &random) {
            case 0, 1, 2:
                try await refresh()
            case 3, 4:
                let distance = CGFloat([-10_000, -2_000, -300, -20, 20, 300, 2_000, 10_000].randomElement(using: &random)!)
                steps.append("scroll by \(distance)")
                try await app.scrollGrid(by: distance)
                isScrolled = true
            case 5:
                let index = Bool.random(using: &random)
                    ? try app.photosInView().range.randomElement(using: &random)!
                    : Int.random(in: 0..<app.itemIDs.count, using: &random)
                steps.append("select \(index)")
                model.selectItem(app.itemIDs[index])
                await app.settle()
                isScrolled = true
            case 6:
                size.width = [960, 1_300, 1_800].randomElement(using: &random)!
                steps.append("width \(size.width)")
                await app.resize(to: size)
            case 7:
                model.filtering.showsBar.toggle()
                steps.append("filter row \(model.filtering.showsBar)")
                await app.settle()
            default:
                steps.append("Loupe view")
                if model.selection.activeID == nil {
                    let index = try app.photosInView().range.lowerBound
                    model.selectItem(app.itemIDs[index])
                    await app.settle()
                    try news.look(at: app, isScrolled: true)
                }
                model.openLoupe()
                await app.settle()
                if Bool.random(using: &random) {
                    try await refresh(keepingActive: true)
                }
                if Bool.random(using: &random) {
                    let index = Int.random(in: 0..<app.itemIDs.count, using: &random)
                    steps.append("go to \(index)")
                    model.selectItem(app.itemIDs[index])
                    await app.settle()
                }
                model.closeLoupe()
                await waitUntil { app.largePhoto == nil }
                await app.settle()
                isScrolled = true
            }
            let count = try news.look(at: app, isScrolled: isScrolled)
            try #require(model.newPhotosAbove == count, "\(steps)")
            #expect(try (app.newPhotosButton() != nil) == (count > 0), "\(steps)")
        }
    }

    /// Photos after the ones in view are found while I scroll there.
    @Test func newPhotosBelowAreNotCounted() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 2_000)
        await app.settle()
        try await app.show(5_000...5_900)
        #expect(try app.newPhotosText() == nil)
    }

    @Test func whileAllPhotosFitNewOnesAppearInTheirPlace() async throws {
        let app = try await HostedApp.open(to: 5_001)
        defer { app.close() }
        // At least a row of new ones.
        try await app.show(4_997...5_001)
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
        try await app.refresh((4_900...5_300).map(itemID))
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
        #expect(app.model.browserScrollAnchors[.grid]?.itemID == itemID(4_900))
    }

    /// - Parameter isSelected: Whether the first photo is the active one already.
    @Test(arguments: [false, true])
    func homeGoesToTheStartToo(isSelected: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 4_000)
        await app.settle()
        try await app.show(4_900...5_300)
        if isSelected {
            app.model.selection = MediaSelection(itemID(4_900))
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
        #expect(app.model.selection == MediaSelection(itemID(4_900)))
    }

    @Test func scrollingToTheStartTakesItAway() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try app.scrollGrid(to: 4_000)
        await app.settle()
        try await app.show(4_900...5_300)
        try await app.scrollGrid(by: -20)
        #expect(try app.newPhotosText() == "100 new photos above")
        try await app.scrollGrid(by: 300)
        #expect(try app.newPhotosText() == "100 new photos above")
        try app.scrollGrid(to: 0)
        // Scrolling alone does it, also if nothing has to be loaded there.
        #expect(app.model.newPhotos.count == 0)
        await app.settle()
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
        try await app.show((5_000 - columns)...5_300)
        try #require(try app.newPhotosText() != nil)
        await app.resize(to: NSSize(width: 2_600, height: 900))
        try #require(try app.columns > columns)
        #expect(try app.newPhotosText() == nil)
    }

    /// The rows change, but not what is above the photos that I see.
    ///
    /// - Parameter last: So few photos follow in one case that macOS has to scroll by itself.
    @Test(arguments: [5_030, 5_300])
    func anotherWidthKeepsTheNumber(last: Int) async throws {
        let app = try await HostedApp.open(to: last, size: NSSize(width: 2_000, height: 900))
        defer { app.close() }
        let columns = try app.columns
        try await app.show((5_000 - 10 * columns)...last)
        let text = "\(10 * columns) new photos above"
        try #require(try app.newPhotosText() == text)
        await app.resize(to: NSSize(width: 960, height: 900))
        try #require(try app.columns < columns)
        await app.resize(to: NSSize(width: 2_000, height: 900))
        #expect(try app.newPhotosText() == text)
    }

    /// The messages covered the first row, so I saw only the second one.
    @Test func aMessageThatShowsTheNewPhotosWhenItGoesTakesItAway() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        app.model.sortError = .notChanged(.sorting)
        app.model.rescanError = .volumeDisconnected
        app.model.mediaActionError = .fileNotFound
        app.model.mediaActionErrorItemName = String(repeating: "a long name ", count: 20) + ".jpg"
        app.model.filtering.showsBar = true
        await app.settle()
        // The first row is less than half in view.
        let first = try app.cellFrame(ofItem: 0)
        try await app.scrollGrid(by: first.midY > app.barsEnd() ? 0 : first.height / 2)
        let columns = try app.columns
        try #require(try app.photosInView().range.lowerBound == columns)
        try await app.show((5_000 - columns)...5_300)
        try await app.scrollGrid(by: -first.height - ThumbnailGridMetrics.gridInset)
        try #require(try app.newPhotosText() == "\(columns) new photos above")
        app.model.sortError = nil
        app.model.rescanError = nil
        app.model.mediaActionError = nil
        app.model.filtering.showsBar = false
        await app.settle()
        try #require(try app.photosInView().range.lowerBound == 0)
        #expect(try app.newPhotosText() == nil)
    }

    /// With Keyboard Navigation on, Tab goes from the photos to the next control.
    @Test func tabDoesNotGoToTheButton() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.show(4_900...5_300)
        let button = try #require(try app.newPhotosButton()).frame
        app.window.makeFirstResponder(try app.grid())
        // SwiftUI puts its views into the loop only once macOS has looked for the next one.
        app.window.selectNextKeyView(nil)
        await app.settle()
        var seen: Set<ObjectIdentifier> = []
        var next: NSView? = try app.grid()
        while let view = next, seen.insert(ObjectIdentifier(view)).inserted {
            next = view.nextKeyView
            let frame = view.convert(view.bounds, to: nil)
            #expect(!button.insetBy(dx: -2, dy: -2).contains(frame) || frame.isEmpty, "\(view)")
        }
        try #require(seen.count > 5)
    }

    @Test func clicksBesideTheButtonGoToThePhotos() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.show(4_900...5_300)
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
        try await app.show(4_900...5_300)
        try #require(try app.newPhotosText() == "100 new photos above")
        var choice = model.orderChoice
        let contents = try #require(model.folderContents)
        switch view {
        case .folder:
            let folder = try #require(model.folderList.rows.first {
                $0.folder.id != contents.folder?.id && $0.folder.indexState == .indexed
            }).folder
            model.showFolderContents(FolderContents(
                folder: folder,
                snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: (14_000...15_300).map { Int64($0) }),
                items: []))
            #expect(model.newPhotosAbove == 0, "at once, or the other folder would show it for a moment")
        case .order:
            choice.sortOrder = choice.sortOrder == .filename ? .captureDate : .filename
            model.use(choice)
            try await app.show(4_800...5_300)
        case .filter:
            model.probeFilter { _, _ in Set((4_900...5_300).filter { $0 % 3 != 0 }.map(itemID)) }
            await model.filter(labels: [nil])
            await app.settle()
            #expect(try app.newPhotosText() == nil, "with a filter")
            await model.filter()
        case .subfolders:
            choice.showsSubfolders.toggle()
            model.use(choice)
            try await app.show(4_800...5_300)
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
        // The newest photo of all comes first, and the filter hides it.
        try await app.refresh { $0.insert(16_000, at: 0) }
        find { $0 % 3 != 0 && $0 > 15_020 && $0 != 16_000 }
        await model.filter(labels: [nil])
        await app.settle()
        try app.scrollGrid(to: 2_000)
        await app.settle()
        find { $0 % 3 != 0 }
        await model.updateFilteredPhotos()
        await app.settle()
        try #require(app.itemIDs.first == 16_000)
        #expect(try app.newPhotosText() == nil)

        // But new ones are.
        try await app.refresh((4_970...5_300).map(itemID))
        await model.waitForFilter()
        await app.settle()
        #expect(try app.newPhotosText() == "20 new photos above")
        // Those that I label go with Update, and aren't above anymore.
        find { $0 % 3 != 0 && $0 <= itemID(4_976) }
        await model.updateFilteredPhotos()
        await app.settle()
        #expect(try app.newPhotosText() == "16 new photos above")
    }

    /// A refresh finds only a photo that the filter hides, so the grid shows the same ones.
    @Test func aPhotoThatFitsTheFilterOnlyLaterIsNotNew() async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        let model = app.model
        func find(_ fits: @escaping @Sendable (Int64) -> Bool) {
            model.probeFilter { [model] _, _ in
                Set(await model.folderContents?.allItems.itemIDs ?? []).filter(fits)
            }
        }
        find { $0 % 3 != 0 && $0 != 16_000 }
        await model.filter(labels: [nil])
        await app.settle()
        try app.scrollGrid(to: 2_000)
        await app.settle()
        try await app.refresh { $0.insert(16_000, at: 0) }
        await model.waitForFilter()
        await app.settle()
        try #require(!app.itemIDs.contains(16_000))
        #expect(try app.newPhotosText() == nil)

        find { $0 % 3 != 0 }
        await model.updateFilteredPhotos()
        await app.settle()
        try #require(app.itemIDs.first == 16_000)
        #expect(try app.newPhotosText() == nil)
    }

    // MARK: - Loupe view

    @Test(arguments: [false, true])
    func afterLoupeViewItSaysWhatArrivedMeanwhile(isScrolled: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        let model = app.model
        let columns = try app.columns
        func refresh(from first: Int) async throws { try await app.refresh((first...5_300).map(itemID)) }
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

        // Going back to a photo farther up leaves fewer above.
        try await openLoupe()
        model.selectItem(app.itemIDs[3 * columns])
        await goBack()
        let topmost = try app.photosInView().range.lowerBound
        try #require(topmost > 1 && topmost <= 3 * columns)
        #expect(try app.newPhotosText() == "\(topmost) new photos above")
    }

    /// The grid goes to its former place first, where the new ones are, and on to my photo from
    /// there. I never see them.
    @Test(arguments: PreferredScrollBars.all)
    func afterLoupeViewNewPhotosWhereIWasAreStillNews(scrollBars: NSScroller.Style) async throws {
        let app = try await HostedApp.open(scrollBars: scrollBars)
        defer { app.close() }
        let model = app.model
        try app.scrollGrid(to: 2_000)
        await app.settle()
        let first = try app.photosInView().range.lowerBound
        try await app.click(first + 1, in: app.grid())
        model.openLoupe()
        await app.settle()
        try #require(app.largePhoto != nil)
        try await app.refresh { $0.insert(contentsOf: (4_980..<5_000).map(itemID), at: first) }
        model.selectItem(app.itemIDs.last)
        model.closeLoupe()
        await waitUntil { app.largePhoto == nil }
        await app.settle()
        try #require(try app.photosInView().range.lowerBound >= first + 20)
        #expect(try app.newPhotosText() == "20 new photos above")
    }

    /// What was there when I chose it isn't new, although there was no grid to show it.
    @Test(arguments: [false, true])
    func inLoupeViewAnotherFilterOrOrderBeginsAnew(isFilter: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        let model = app.model
        try app.scrollGrid(to: 4_000)
        await app.settle()
        try await app.click(app.photosInView().range.lowerBound + 1, in: app.grid())
        model.openLoupe()
        await app.settle()
        try await app.refresh((4_900...5_300).map(itemID))
        if isFilter {
            model.probeFilter { [model] _, _ in Set(await model.folderContents?.allItems.itemIDs ?? []) }
            await model.filter(labels: [nil])
        } else {
            var choice = model.orderChoice
            choice.sortOrder = choice.sortOrder == .filename ? .captureDate : .filename
            model.use(choice)
            try await app.refresh((4_900...5_300).map(itemID))
        }
        await app.settle()
        try await app.refresh((4_888...5_300).map(itemID))
        await model.waitForFilter()
        await app.settle()
        model.closeLoupe()
        await waitUntil { app.largePhoto == nil }
        await app.settle()
        #expect(try app.newPhotosText() == "12 new photos above")
    }

    /// A grid that nobody scrolled has noted no place. Its first photo isn't the first anymore.
    @Test(.likeOnTheMaintainersMac) func afterLoupeViewAnUnscrolledGridShowsTheSamePhotos() async throws {
        let first = try await HostedApp.open()
        defer { first.close() }
        let model = PreviewFixtures.makeModel()
        model.folderContents = first.model.folderContents
        model.selection = MediaSelection()
        let app = await HostedApp(model, size: NSSize(width: 960, height: 900))
        defer { app.close() }
        try #require(model.browserScrollAnchors[.grid] == nil)
        let columns = try app.columns
        let numbers = try app.numbersInView()
        let before = try app.places(ofNumbers: numbers)
        try await app.click(0, in: app.grid())
        try #require(model.browserScrollAnchors[.grid] == nil)
        model.openLoupe()
        await app.settle()
        try await app.refresh((5_000 - 2 * columns...5_300).map(itemID))
        model.closeLoupe()
        await waitUntil { app.largePhoto == nil }
        await app.settle()
        #expect(try app.places(ofNumbers: numbers) == before)
        #expect(try app.newPhotosText() == "\(2 * columns) new photos above")
    }

    // MARK: - How it looks

    /// Its own motion, whatever the messages do.
    @Test(arguments: [false, true])
    func theButtonSlidesInOrFadesWithReduceMotion(isReduced: Bool) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        try await app.show(4_900...5_300)
        let end = try #require(try app.newPhotosButton()).frame
        try await app.scrollGrid(toEnd: false)
        #expect(try app.newPhotosButton() == nil)
        let before = (Motion.timeScale, Motion.isReduced)
        defer { (Motion.timeScale, Motion.isReduced) = before }
        // It would take half an hour, so it stops where it begins.
        (Motion.timeScale, Motion.isReduced) = ((Motion.stopped, 0), { isReduced })
        try await app.show(4_800...5_300, settles: false)
        await waitUntil { (try? app.newPhotosButton()) != nil }
        await waitUntilMainThreadIsIdle()
        let start = try #require(try app.newPhotosButton()).frame
        #expect(isReduced ? start == end : start.minY > end.minY + 20, "from \(start) to \(end)")
        try await app.scrollGrid(toEnd: false)
        #expect(try app.newPhotosButton() == nil, "it leaves in a time of its own")
    }

    /// The title of the window must stay readable.
    @Test(.enabled(if: PretendWindow.canBePictured, "The display is asleep"), arguments: [NSScroller.Style.overlay, .legacy])
    func theButtonComesFromBehindTheToolbar(scrollBars: NSScroller.Style) async throws {
        let app = try await HostedApp.open(scrollBars: scrollBars)
        defer { app.close() }
        try await app.show(4_900...5_300)
        let button = try #require(try app.newPhotosButton()).frame
        try await app.scrollGrid(toEnd: false)
        let area = app.window.contentLayoutRect.maxY
        let toolbar = NSRect(x: button.minX, y: area + 1, width: button.width, height: 40)
        let title = NSRect(x: try app.gridFrame().minX, y: area, width: 200, height: 40)
        let scale = Motion.timeScale
        defer { Motion.timeScale = scale }
        Motion.timeScale = (Motion.stopped, 0)
        try await app.show(4_800...5_300, settles: false)
        await waitUntil { (try? app.newPhotosButton()) != nil }
        let now = try await app.window.picture(showing: [title])
        // The photos behind the toolbar shine through, so the same ones have to be there.
        Motion.timeScale = scale
        app.model.forgetNewPhotos()
        await waitUntil { (try? app.newPhotosButton()) == nil }
        await app.settle()
        let without = try await app.window.picture(showing: [title])
        #expect(now.largestDifference(from: without, in: toolbar) < 20)
    }

    @Test(.enabled(if: PretendWindow.canBePictured, "The display is asleep"), arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theButtonCanBeReadOverAnyPhoto(appearance: NSAppearance.Name) async throws {
        let app = try await HostedApp.open()
        defer { app.close() }
        app.window.appearance = NSAppearance(named: appearance)
        for photo in [NSColor.white, .black] {
            for number in 4_800...5_300 {
                app.model.thumbnails[itemID(number)] = try loadedThumbnail(.square, color: photo)
            }
            try app.scrollGrid(to: 2_000)
            await app.settle()
            try await app.show(4_900...5_300)
            // Over the photos themselves, and not over the space between two rows.
            let row = try app.photosInView().range.lowerBound
            try await app.scrollGrid(by: app.barsEnd() - app.cellFrame(ofItem: row).maxY + 20)
            let frame = try #require(try app.newPhotosButton()).frame
            let picture = try await app.window.picture(showing: [frame])
            #expect(picture.contrast(in: frame) >= 4.5, "over \(photo)")
            try await app.show(5_000...5_300)
        }
    }
}
#endif
