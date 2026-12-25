// Scenarios: features/browsing/library-window.feature, "Messages and the filter row don't move the photos"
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

    static let all = [
        WindowKind(testDescription: "smallest", size: HostedApp.smallest),
        WindowKind(testDescription: "smallest with the right panel", size: HostedApp.smallest, showsPanel: true),
        WindowKind(testDescription: "large", size: NSSize(width: 1_440, height: 850), showsPanel: true),
    ]
}

@MainActor
private extension HostedApp {
    /// Opens a folder with numbered photos.
    static func open(_ kind: WindowKind = WindowKind.all[2], photos: Int = 200) async throws -> HostedApp {
        let model = PreviewFixtures.makeModel()
        model.showsRightPanel = kind.showsPanel
        let app = await HostedApp(model, size: kind.size)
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

    /// The view under the mouse at this place in the window.
    func viewUnderMouse(at point: NSPoint) throws -> NSView? {
        let content = try #require(window.contentView)
        return content.hitTest(content.superview?.convert(point, from: nil) ?? point)
    }

    /// Goes to a button as Tab does with Keyboard Navigation on. That is a setting of the
    /// whole Mac, so this looks for the button itself.
    func focusButton(_ name: String) async throws {
        // SwiftUI has a view for each control that Tab goes to, but only once macOS has looked
        // for the next one.
        window.selectNextKeyView(nil)
        await settle()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        for view in all(try #require(window.contentView)) where "\(type(of: view))".contains("KeyViewProxy") {
            window.makeFirstResponder(view)
            await settle()
            if try focusedButtons().keys.contains(name) { return }
        }
        try #require(try focusedButtons().keys.contains(name))
    }

    var showsAnyBar: Bool {
        get throws { try barsEnd() < window.contentLayoutRect.maxY }
    }
}

/// What stops right after it began. It would take half an hour.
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
        (stopped == .going ? 0 : 10_000, stopped == .coming ? 0 : 10_000), { isReduced })
    try await body()
}

extension WindowTests {
    // MARK: - The photos stay

    @Test(arguments: WindowKind.all, GridPlace.allCases)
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
            #expect(try app.gridFrame().maxY == app.window.contentLayoutRect.maxY, "the grid keeps its place")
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
    @Test func hidingTheSidebarBelowAMessageEndsWhereItBegan() async throws {
        let app = try await HostedApp.open(WindowKind(testDescription: "", size: NSSize(width: 1_440, height: 850)))
        defer { app.close() }
        try await app.go(to: .middle)
        BarChange.longMessage.apply(to: app.model)
        await app.settle()
        let photos = try app.photosInArea()
        let before = try app.places(of: photos)
        try await app.toggleSidebar(photosStartAt: 0)
        try await app.toggleSidebar(photosStartAt: 260)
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
    @Test func aMessageInAFolderThatIsAtItsStartSavesTheStart() async throws {
        let first = try await HostedApp.open()
        defer { first.close() }
        let model = PreviewFixtures.makeModel()
        model.folderContents = first.model.folderContents
        let app = await HostedApp(model, size: WindowKind.all[2].size)
        defer { app.close() }
        try #require(model.browserScrollAnchors[.grid] == nil)
        BarChange.oneMessage.apply(to: model)
        await app.settle()
        model.folderSnapshotRevision += 1
        await app.settle()
        let saved = try #require(model.browserScrollAnchors[.grid])
        #expect(saved.itemID == 10_001)
        #expect(saved.offsetY == ThumbnailGridMetrics.gridInset)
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

    @Test func theTextOfAnEmptyFolderIsNotCovered() async throws {
        let model = PreviewFixtures.makeModel(selection: .emptyFolder)
        let app = await HostedApp(model)
        defer { app.close() }
        BarChange.filterRow.apply(to: model)
        await app.settle()
        let texts = try app.controls(["AXStaticText"]) { $0.value(forKey: "accessibilityValue") as? String ?? "" }
        let text = try #require(texts.first { $0.key.hasPrefix("No supported media items") })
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
        let app = try await HostedApp.open()
        defer { app.close() }
        app.model.filtering.showsBar = true
        await app.settle()
        try await withStoppedMotion(.coming, isReduced: isReduced) { () async throws in
            app.model.sortError = .notChanged(.sorting)
            await waitUntil { app.messageArea != nil }
            app.model.sortError = nil
            await app.settle()
            #expect(app.messageArea == nil)
        }
        try await withStoppedMotion(.going, isReduced: isReduced) { () async throws in
            app.model.sortError = .notChanged(.sorting)
            await app.settle()
            app.model.sortError = nil
            await waitUntil { (try? app.buttons()["Dismiss Sort Message"]) == nil }
            await waitUntilMainThreadIsIdle()
            #expect(app.messageArea != nil)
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
        let title = NSRect(x: grid.minX, y: grid.maxY, width: 200, height: app.window.frame.height - grid.maxY)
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
            await waitUntil { (try? app.buttons()["Red label"]) != nil }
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
                app.model.thumbnailStates[Int64(10_000 + number)] = try loadedThumbnail(.square, color: photo)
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
