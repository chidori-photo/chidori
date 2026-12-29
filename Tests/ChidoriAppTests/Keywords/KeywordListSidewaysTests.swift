// Scenarios: features/labeling/keyword-list.feature
// Where the names of the Keyword List are while it is scrolled sideways. KeywordNamesSidewaysTests has the
// same in the window.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let longName = "2024-08-17 Summer holidays with the whole family"

/// In place of the scroll view in SwiftUI's list. That one scrolls up and down step by step with the display,
/// and not at all while it is asleep.
private final class ListInside: NSScrollView {
    var events: [NSEvent] = []
    override func scrollWheel(with event: NSEvent) { events.append(event) }
}

/// One keyword on each level, open all the way down.
@MainActor
private struct Names {
    let list = KeywordListState()
    let view: KeywordListScrollView
    var sideways: KeywordListSideways { list.sideways }

    /// - Parameter name: Gets the level, from 0.
    init(levels: Int, count: Int? = nil, name: (Int) -> String = { _ in longName }) throws {
        view = KeywordListScrollView(list: NSView(), sideways: list.sideways)
        view.frame = NSRect(x: 0, y: 0, width: 240, height: 400)
        list.show(try KeywordTree((0..<levels).map { level in
            Keyword(id: Int64(level), parentID: level == 0 ? nil : Int64(level - 1), name: try KeywordName(name(level)))
        }))
        list.showRow(of: Int64(levels - 1))
        try #require(list.rows.count == levels)
        if let count { list.photoCounts = Dictionary(uniqueKeysWithValues: list.rows.map { ($0.keywordID, count) }) }
        layOut()
    }

    func layOut() {
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
    }

    func scroll(to x: CGFloat) {
        view.scrollSideways(to: x)
    }

    /// How much room a name has between its box and its number, with what is scrolled out of view.
    func room(ofDepth depth: Int, count: Int, rowWidth: CGFloat = 208) -> CGFloat {
        let place = sideways.place(ofDepth: depth)
        return rowWidth - (place.start + 14 + 2 + 20 + 2) - 6 - CountStyle.width(of: count) + place.covered
    }
}

extension WindowTests {
    /// Also with more levels than anybody has.
    @Test(arguments: [1, 5, 12, 40])
    func boxesStayInViewWhereverTheNamesAre(levels: Int) throws {
        let names = try Names(levels: levels, count: 1_234)
        for x in stride(from: 0.0, through: 1_000, by: 7) {
            names.scroll(to: x)
            for depth in 0..<levels {
                let place = names.sideways.place(ofDepth: depth)
                #expect(place.start + 16 >= 0, "depth \(depth) at \(x)")
                #expect(names.room(ofDepth: depth, count: 1_234) >= 40, "depth \(depth) at \(x)")
                #expect(place.covered == 0 || place.start == -16, "the box is at the edge before the name goes below it")
                // The highlight begins 6 points before the row.
                #expect(place.hidesTriangle || place.start + 7 >= -2)
                #expect(!place.hidesTriangle || place.start < 0)
            }
        }
    }

    @Test(arguments: [(0, 7), (4, 12_345), (11, 1_234_567), (30, 7)])
    func theLongestNameCanBeReadToItsEnd(depth: Int, count: Int) throws {
        let names = try Names(levels: depth + 1, count: count) { $0 == depth ? longName : "Rome" }
        let width = NameWidth.width(of: longName, font: .role(.text))
        #expect(names.room(ofDepth: depth, count: count) < width)
        names.scroll(to: 9_999)
        #expect(names.room(ofDepth: depth, count: count) >= width)
        #expect(names.room(ofDepth: depth, count: count) < width * 1.1 + 5, "and not much further")
    }

    @Test func shortNamesDoNotScroll() throws {
        let names = try Names(levels: 4, count: 1_234) { _ in "Rome" }
        names.scroll(to: 9_999)
        #expect(names.sideways.scrolled == 0)
        #expect(!names.view.hasHorizontalScroller)
        #expect((0..<4).map { names.sideways.place(ofDepth: $0).start } == [0, 12, 24, 36])
    }

    @Test func theEndOnlyMovesOnceKeywordsAreGone() throws {
        let names = try Names(levels: 9, count: 12_345)
        names.scroll(to: 9_999)
        let end = names.sideways.scrolled
        names.list.photoCounts = [:]
        names.layOut()
        #expect(names.sideways.scrolled == end, "nothing moves with the numbers")
        names.list.setOpen(false, 0)
        names.layOut()
        #expect(names.sideways.scrolled < end)
        #expect(names.sideways.scrolled > 0, "one long name is left")
        names.list.photoCounts = [0: 1_234_567]
        names.layOut()
        let before = names.sideways.scrolled
        names.scroll(to: 9_999)
        #expect(names.sideways.scrolled > before, "a longer number needs more room")
        names.list.show(try KeywordTree([Keyword(id: 1, parentID: nil, name: try KeywordName("Rome"))]))
        names.layOut()
        #expect(names.sideways.scrolled == 0, "the long name is gone")
    }

    enum Change: CaseIterable { case open, add, rename }

    /// The numbers have got shorter before, so that the list is wider than it needs to be.
    @Test(arguments: Change.allCases)
    func theEndStaysWhenNoKeywordIsGone(change: Change) throws {
        let names = try Names(levels: 9)
        var keywords = try #require(names.list.tree).keywords
        keywords.append(Keyword(id: 100, parentID: nil, name: try KeywordName("Rome")))
        keywords.append(Keyword(id: 101, parentID: 100, name: try KeywordName("Trastevere")))
        names.list.show(try KeywordTree(keywords))
        let ids = keywords.map(\.id)
        names.list.photoCounts = Dictionary(uniqueKeysWithValues: ids.map { ($0, 1_234_567) })
        names.layOut()
        names.scroll(to: 9_999)
        let end = names.sideways.scrolled
        names.list.photoCounts = Dictionary(uniqueKeysWithValues: ids.map { ($0, 7) })
        names.layOut()
        let rows = names.list.rows
        switch change {
        case .open: names.list.setOpen(true, 100)
        case .add:
            keywords.append(Keyword(id: 102, parentID: nil, name: try KeywordName("Oslo")))
            names.list.show(try KeywordTree(keywords))
        case .rename:
            // The deepest one, which needs the most room.
            keywords[8] = Keyword(id: 8, parentID: 7, name: try KeywordName("Harbor"))
            names.list.show(try KeywordTree(keywords))
        }
        names.layOut()
        #expect(names.list.rows != rows)
        #expect(end > 0 && names.sideways.scrolled == end)
    }

    /// Such as beside a permanent scroll bar.
    @Test func aNarrowerListIndentsLess() throws {
        let names = try Names(levels: 7, count: 7)
        let (step, room) = (names.sideways.step, names.sideways.room)
        names.sideways.setRowWidth(190)
        #expect(names.sideways.step < step)
        #expect(names.sideways.room > room - 18)
        names.layOut()
        names.scroll(to: 9_999)
        #expect(names.room(ofDepth: 6, count: 7, rowWidth: 190) >= NameWidth.width(of: longName, font: .role(.text)))
    }

    @Test func theNameOfARowIsShownFromItsStart() throws {
        let names = try Names(levels: 9)
        names.scroll(to: 9_999)
        names.sideways.showName(ofDepth: 5)
        #expect(names.sideways.place(ofDepth: 5).covered == 0)
        #expect(names.sideways.place(ofDepth: 4).covered > 0, "no further than needed")
        names.scroll(to: 3)
        names.sideways.showName(ofDepth: 5)
        #expect(names.sideways.scrolled == 3, "it can be seen already")
    }

    /// Only its heading is there then.
    @Test func aClosedListDoesNotScroll() throws {
        let names = try Names(levels: 9)
        names.scroll(to: 50)
        names.view.isOpen = false
        names.view.layoutSubtreeIfNeeded()
        #expect(names.sideways.scrolled == 0)
        #expect(!names.view.hasHorizontalScroller)
    }

    /// It belongs to the view around the list, which can't scroll up and down.
    @Test(arguments: [NSScroller.Style.overlay, .legacy])
    func whatIsScrolledOverTheScrollBarIsForTheList(scrollBars: NSScroller.Style) throws {
        let names = try Names(levels: 9)
        let list = ListInside()
        // SwiftUI has it inside other views.
        let around = NSView()
        around.addSubview(list)
        try #require(names.view.documentView).addSubview(around)
        names.view.scrollerStyle = scrollBars
        // Without anything to scroll, the bar goes away for a while.
        for isOpen in [false, true] {
            names.view.isOpen = isOpen
            names.layOut()
        }
        #expect(names.view.scrollerStyle == scrollBars)
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -40, wheel2: -3, wheel3: 0))
        event.flags = []
        let bar = try #require(names.view.horizontalScroller)
        // At the lower edge. One that isn't permanent gets the pointer only while macOS shows it.
        #expect(scrollBars == .overlay || names.view.hitTest(NSPoint(x: 120, y: 5)) === bar)
        bar.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        #expect(list.events.map(\.scrollingDeltaY) == [-40])
        #expect(names.sideways.scrolled == 0, "the list hands on what is meant for sideways")
    }

    /// The panel makes a new list when it is shown again.
    @Test func aNewListBeginsAtTheStart() throws {
        let names = try Names(levels: 9)
        names.scroll(to: 50)
        let next = KeywordListScrollView(list: NSView(), sideways: names.sideways)
        #expect(names.sideways.scrolled == 0)
        names.scroll(to: 60)
        #expect(names.sideways.scrolled == 0, "the old one is about to go")
        next.frame = names.view.frame
        next.layoutSubtreeIfNeeded()
        next.scrollSideways(to: 20)
        #expect(names.sideways.scrolled == 20)
    }
}
#endif
