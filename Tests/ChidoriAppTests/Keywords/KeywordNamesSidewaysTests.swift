// Scenarios: features/labeling/keyword-list.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The name of a keyword on each level, long enough to be cut off on all of them.
private func name(_ group: String, _ level: Int) -> String { "\(group)\(level) summer holidays with the whole family" }

/// The path of the keyword on this level, as in `Italy > Rome`.
private func path(_ group: String, _ level: Int) -> String {
    (1...level).map { name(group, $0) }.joined(separator: " > ")
}

/// They stand before the other keywords.
private let groups = ["A", "B", "C", "D"]

/// The panel with nothing but the Keyword List, in a window that takes clicks. All keywords are open.
@MainActor
private func openList(levels: Int = 9, scrollBars: NSScroller.Style? = .overlay) async throws -> HostedApp {
    let (model, _) = try makeKeywordModel()
    try model.createKeywords(groups.map { path($0, levels) }.joined(separator: ","))
    model.expandsKeywording = false
    model.expandsRecentKeywords = false
    model.expandsKeywordList = true
    model.showsRightPanel = true
    await model.readKeywordTree()
    for group in groups {
        for level in 1..<levels { model.keywordList.setOpen(true, try model.keywordID(path(group, level))) }
    }
    model.keywordList.photoCounts = Dictionary(
        uniqueKeysWithValues: try #require(model.keywordTree).keywords.map { ($0.id, 7) })
    try model.select(["harbor.jpg"])
    let app = await HostedApp(model, size: NSSize(width: 1_200, height: 500), scrollBars: scrollBars)
    await app.openForClicks()
    await waitUntil { model.keywordList.marks != nil }
    await app.settle()
    return app
}

private extension HostedApp {
    /// Where the row of a keyword is in the window, and its box.
    func places(_ path: String) throws -> (row: NSRect, box: NSRect) {
        let box = window.convertFromScreen(try keywordBox(path).frame)
        let list = try panelList()
        let row = list.row(at: list.convert(NSPoint(x: box.midX, y: box.midY), from: nil))
        return (list.convert(list.rect(ofRow: row), to: nil), box)
    }

    /// The keywords whose whole rows are in view.
    func pathsInView() throws -> [String] {
        let list = try panelList()
        let visible = list.convert(list.visibleRect, to: nil).intersection(window.contentLayoutRect)
        return try model.keywordList.rows.map(\.path).filter {
            guard hasKeywordBox($0) else { return false }
            return visible.contains(try places($0).row)
        }
    }

    /// Scrolls by points, as with two fingers on a trackpad, or by lines, as with a mouse wheel.
    func scrollList(right: Int32, by unit: CGScrollEventUnit = .pixel) async throws {
        let scrollView = try #require(panelList().enclosingScrollView)
        // AppKit asks them too. If nobody wants it, it would wait for more events, which never come here.
        try #require(sequence(first: scrollView as NSView, next: \.superview).dropFirst().contains {
            $0.wantsForwardedScrollEvents(for: .horizontal)
        }, "Nothing scrolls sideways")
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: unit, wheelCount: 2, wheel1: 0, wheel2: -right, wheel3: 0))
        // Without the modifier keys that someone holds down on this Mac right now.
        event.flags = []
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: unit == .pixel ? 1 : 0)
        scrollView.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        await settle()
    }

    func scrollDown(to y: CGFloat) async throws {
        let clip = try #require(panelList().enclosingScrollView).contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        await settle()
    }

    /// What is drawn there, in the window.
    func pixels(in frame: NSRect) throws -> Data {
        let content = try #require(window.contentView)
        let area = content.convert(frame, from: nil)
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: area))
        content.cacheDisplay(in: area, to: bitmap)
        return Data(bytes: try #require(bitmap.bitmapData), count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    /// What is drawn right beside the box, where the first letters of the name are if none is out of view.
    func nameStart(_ path: String) throws -> Data {
        let box = try places(path).box
        return try pixels(in: NSRect(x: box.maxX, y: box.minY, width: 30, height: box.height))
    }

    func click(at point: NSPoint) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try keywordMouseEvent(type, at: point))
        }
        await settle()
        await model.newestChange?.value
        await waitUntil { [model] in model.selectionKeywordsRevision == model.keywordRevision }
        await settle()
    }
}

/// The parts of a row: beside the box, and where the number is.
private func parts(_ place: (row: NSRect, box: NSRect)) -> (name: NSRect, number: NSRect) {
    // The number ends 16 points before the end of the row, and has one digit.
    let number = NSRect(x: place.row.maxX - 26, y: place.box.minY, width: 12, height: place.box.height)
    let name = NSRect(
        x: place.box.maxX, y: place.box.minY, width: number.minX - place.box.maxX - 4, height: place.box.height)
    return (name, number)
}

extension WindowTests {
    /// Nine levels with the usual step would leave no room for a name.
    @Test(arguments: [(4, 12.0), (9, 6), (12, 5)])
    func deepKeywordsAreIndentedLess(levels: Int, step: Double) async throws {
        let app = try await openList(levels: levels)
        defer { app.close() }
        let boxes = try (1...levels).map { try app.places(path("A", $0)).box }
        for (box, next) in zip(boxes, boxes.dropFirst()) {
            #expect(abs(next.minX - box.minX - step) < 0.1, "\(boxes.map(\.minX))")
        }
        for level in 1...levels {
            let place = try app.places(path("A", level))
            #expect(parts(place).name.width >= 40, "level \(level)")
        }
    }

    @Test func onlyTheNamesOfKeywordsScrollSideways() async throws {
        let app = try await openList()
        defer { app.close() }
        let paths = try app.pathsInView()
        try #require(paths.count > 9)
        let list = try app.panelList()
        let edge = try app.places(path("A", 1)).row.minX
        func pictures() throws -> (above: Data, numbers: [Data], names: [Data]) {
            let places = try paths.map(app.places)
            let first = places[0].row
            let above = NSRect(
                x: first.minX, y: first.maxY, width: first.width,
                height: list.convert(list.visibleRect, to: nil).maxY - first.maxY)
            return (try app.pixels(in: above), try places.map { try app.pixels(in: parts($0).number) },
                    try places.map { try app.pixels(in: parts($0).name) })
        }
        let (before, rows) = (try pictures(), try paths.map { try app.places($0).row })
        for (right, isAtEdge) in [(Int32(9), false), (100, true), (5_000, true)] {
            let last = try pictures()
            try await app.scrollList(right: right)
            let now = try pictures()
            #expect(zip(now.names, last.names).allSatisfy(!=), "after \(right)")
            #expect(now.above == before.above, "after \(right)")
            #expect(now.numbers == before.numbers, "after \(right)")
            #expect(try paths.map { try app.places($0).row } == rows, "after \(right)")
            for path in paths {
                let box = try app.places(path).box
                #expect(box.minX >= edge + 10, "after \(right)")
                if isAtEdge { #expect(box.minX <= edge + 20, "after \(right)") }
            }
        }
        // Scrolling down doesn't scroll sideways.
        try await app.scrollDown(to: 200)
        for path in try app.pathsInView() {
            #expect(try app.places(path).box.minX <= edge + 20)
        }
        // And it goes back to where it was.
        try await app.scrollDown(to: 0)
        try await app.scrollList(right: -9_999)
        #expect(try pictures() == before)
    }

    /// The box lies over the part of the name that is out of view.
    @Test(arguments: [Int32(0), 40, 5_000], [PlaceInKeywordRow.box, .edgeOfBox])
    func aClickOnABoxIsAboutItsRowAlsoWhenScrolledSideways(right: Int32, place: PlaceInKeywordRow) async throws {
        let app = try await openList()
        defer { app.close() }
        try await app.scrollDown(to: 90)
        let top = try #require(try app.pathsInView().first)
        let before = try app.places(top).box
        if right > 0 { try await app.scrollList(right: right) }
        let paths = try app.pathsInView()
        #expect((try app.places(top).box.minX < before.minX) == (right > 0))
        for path in [paths[0], paths[3], paths[paths.count - 1]] {
            // Where it is on the screen counts, not what the test calls it.
            let row = try app.places(path).row
            try await app.click(at: app.point(place, of: path))
            #expect(try app.model.savedKeywords(of: ["harbor.jpg"]) == [[path]])
            #expect(try app.places(path).row == row)
            #expect(app.model.keywordList.highlighted == nil)
            try await app.click(at: app.point(place, of: path))
            #expect(try app.model.savedKeywords(of: ["harbor.jpg"]) == [[]])
        }
    }

    @Test func aClickOnAScrolledNameHighlightsItsKeyword() async throws {
        let app = try await openList()
        defer { app.close() }
        try await app.scrollList(right: 5_000)
        for path in [path("A", 2), path("A", 8)] {
            let place = try app.places(path)
            #expect(place.box.minX <= place.row.minX + 20)
            try await app.click(at: app.point(.name, of: path))
            #expect(app.model.keywordList.highlightedRow?.path == path)
        }
        #expect(try app.model.savedKeywords(of: ["harbor.jpg"]) == [[]])
    }

    @Test func theKeyboardShowsTheStartOfAName() async throws {
        let app = try await openList()
        defer { app.close() }
        let model = app.model
        try await app.scrollList(right: 5_000)
        let (first, deep) = (path("A", 1), path("A", 5))
        let scrolled = try parts(app.places(first)).name
        let end = try app.pixels(in: scrolled)
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        await app.settle()
        #expect(try app.pixels(in: scrolled) == end, "the field isn't a name")
        try await app.press(.down)
        #expect(model.keywordList.highlightedRow?.path == first)
        await app.settle()
        #expect(try app.places(deep).box.minX > app.places(first).box.minX + 10)
        // Its triangle is out of view, but not its first letter.
        var start = try app.nameStart(first)
        try await app.scrollList(right: -9_999)
        #expect(try app.nameStart(first) == start)

        try await app.scrollList(right: 5_000)
        model.startRenamingKeyword(try model.keywordID(deep))
        await waitUntil { app.isInKeywordName }
        await app.settle()
        #expect(try app.places(path("A", 7)).box.minX > app.places(deep).box.minX)
        // The field covers the name, but the one of another keyword on the same level starts there too.
        let beside = path("B", 5)
        try #require(try app.pathsInView().contains(beside))
        start = try app.nameStart(beside)
        try await app.scrollList(right: -9_999)
        #expect(try app.nameStart(beside) == start)
    }

    @Test func aMouseWheelScrollsTheNamesOfKeywordsToo() async throws {
        let app = try await openList()
        defer { app.close() }
        let box = try app.places(path("A", 9)).box
        try await app.scrollList(right: 5, by: .line)
        // A line is several points.
        #expect(try app.places(path("A", 9)).box.minX < box.minX - 5)
    }

    /// SwiftUI's list is inside a view of AppKit, which must hand that on.
    @Test func theKeywordListFollowsLightAndDark() async throws {
        let app = try await openList()
        defer { app.close() }
        let name = try parts(app.places(path("A", 1))).name
        var pictures: [Data] = []
        for look in [NSAppearance.Name.aqua, .darkAqua, .aqua, .darkAqua] {
            app.window.appearance = NSAppearance(named: look)
            await app.settle()
            pictures.append(try app.pixels(in: name))
        }
        #expect(pictures[0] != pictures[1])
        #expect(pictures[0] == pictures[2] && pictures[1] == pictures[3])
    }

    /// Such a scroll bar takes room, and doesn't lie over the last row.
    @Test func aPermanentScrollBarMovesNoKeyword() async throws {
        let app = try await openList(scrollBars: .legacy)
        defer { app.close() }
        let model = app.model
        let list = try app.panelList()
        func bottom() throws -> CGFloat { list.convert(list.visibleRect, to: nil).minY }
        let (deep, row) = (try bottom(), try app.places(path("A", 1)).row)
        // Only short names.
        model.keywordList.text = "Rome"
        await app.settle()
        let bar = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        #expect(try deep - bottom() == bar)
        #expect(try app.places("Italy").row.maxY == row.maxY)
    }
}
#endif
