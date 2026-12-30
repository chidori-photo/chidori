// Scenarios: features/labeling/keyword-list.feature
// Where the names of the Keyword List are while it is scrolled sideways, in a tree with checkboxes.
// KeywordNamesSidewaysTests has the same in the window.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let longName = "2024-08-17 Summer holidays with the whole family"

/// One keyword on each level, open all the way down, in the tree that shows them. All rows are in view.
@MainActor
private final class Names {
    /// Where the parts of a row are in the view.
    struct Place {
        let box: NSRect
        let number: NSRect
        /// How much of the name is scrolled out of view, below the box.
        let covered: CGFloat
        /// Where the triangle of the row is, or nil if nothing is inside the keyword.
        let triangle: NSRect?
        let hidesTriangle: Bool
        /// How much room the name has, with what is out of view.
        let room: CGFloat
        /// What is left of that in view.
        var roomInView: CGFloat { room - covered }
    }

    let list = KeywordListState(defaults: nil)
    let tree: OutlineTreeController<Int64>
    private let window: PretendWindow

    /// - Parameter name: Gets the level, from 0.
    init(levels: Int, count: Int? = nil, name: (Int) -> String = { _ in longName }) throws {
        tree = OutlineTreeController(memory: list.memory)
        tree.checkboxes = OutlineCheckboxes(
            checkbox: { OutlineCheckbox(
                mark: .off, isEnabled: true, label: "\($0)", unknownMark: "", spokenNames: [], help: "") },
            startPress: { _ in {} })
        window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: RightPanel.width, height: 1_200), styleMask: .titled, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = tree.scrollView
        tree.scrollView.scrollerStyle = .overlay
        list.show(try KeywordTree((0..<levels).map { level in
            Keyword(id: Int64(level), parentID: level == 0 ? nil : Int64(level - 1), name: try KeywordName(name(level)))
        }))
        list.showRow(of: Int64(levels - 1))
        try #require(list.rows.count == levels)
        if let count { list.photoCounts = Dictionary(uniqueKeysWithValues: list.rows.map { ($0.keywordID, count) }) }
        layOut()
    }

    func close() { window.close() }

    func layOut() {
        tree.setNodes(list.nodes)
        tree.setCounts(list.photoCounts)
        tree.scrollView.needsLayout = true
        window.layoutIfNeeded()
    }

    func setWidth(_ width: CGFloat) {
        window.setContentSize(NSSize(width: width, height: 1_200))
        window.layoutIfNeeded()
    }

    var scrolled: CGFloat { tree.scrollView.sideways }

    func scroll(to x: CGFloat) {
        tree.scrollView.scrollSideways(to: x)
        window.layoutIfNeeded()
    }

    func place(ofDepth depth: Int) throws -> Place {
        let row = try #require(tree.row(for: Int64(depth)))
        let view = try #require(tree.outlineView.rowView(atRow: row, makeIfNecessary: false))
        let cell = try #require(view.view(atColumn: 0) as? OutlineRowCellView)
        cell.layoutSubtreeIfNeeded()
        func frame(_ part: NSView) -> NSRect { part.convert(part.bounds, to: tree.scrollView) }
        func fields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields(in: $0) }
        }
        let name = try #require(fields(in: cell).first { $0.stringValue == cell.titleText && !$0.stringValue.isEmpty })
        let triangle = view.subviews.first { $0.identifier == NSOutlineView.disclosureButtonIdentifier }
        let area = try #require(name.superview)
        // AppKit has two points more on each side of a text.
        let text = name.alignmentRect(forFrame: name.frame)
        return Place(
            box: frame(try #require(cell.checkbox)), number: frame(try #require(fields(in: cell).last)),
            covered: -text.minX,
            triangle: triangle.map(frame), hidesTriangle: triangle?.isHidden == true, room: text.width)
    }
}

/// The highlight begins here, and the box can't be nearer to it than this.
private let (highlightStart, boxAtEdge) = (CGFloat(10), CGFloat(16))

extension WindowTests {
    /// Also with more levels than anybody has.
    @Test(arguments: [1, 5, 12, 40])
    func boxesStayInViewWhereverTheNamesAre(levels: Int) throws {
        let names = try Names(levels: levels, count: 1_234)
        defer { names.close() }
        let number = try names.place(ofDepth: 0).number
        for x in stride(from: 0.0, through: 1_000, by: 7) {
            names.scroll(to: x)
            for depth in 0..<levels {
                let place = try names.place(ofDepth: depth)
                #expect(place.box.minX >= boxAtEdge, "depth \(depth) at \(x)")
                #expect(place.roomInView >= 40, "depth \(depth) at \(x)")
                #expect(place.number.maxX == number.maxX, "depth \(depth) at \(x)")
                #expect(place.covered == 0 || place.box.minX == boxAtEdge, "the box is at the edge before the name goes below it")
                guard depth < levels - 1 else {
                    #expect(place.triangle == nil, "nothing is inside the last one")
                    continue
                }
                let triangle = try #require(place.triangle, "depth \(depth) at \(x)")
                #expect(place.hidesTriangle || triangle.midX >= highlightStart, "depth \(depth) at \(x)")
                #expect(!place.hidesTriangle || triangle.minX < highlightStart, "depth \(depth) at \(x)")
            }
        }
    }

    @Test(arguments: [(0, 7), (4, 12_345), (11, 1_234_567), (30, 7)])
    func theLongestNameCanBeReadToItsEnd(depth: Int, count: Int) throws {
        let names = try Names(levels: depth + 1, count: count) { $0 == depth ? longName : "Rome" }
        defer { names.close() }
        let width = NameWidth.width(of: longName, font: .role(.text))
        #expect(try names.place(ofDepth: depth).room < width)
        names.scroll(to: 9_999)
        #expect(try names.place(ofDepth: depth).room >= width)
        #expect(try names.place(ofDepth: depth).room < width * 1.1 + 5, "and not much further")
    }

    @Test func shortNamesDoNotScroll() throws {
        let names = try Names(levels: 4, count: 1_234) { _ in "Rome" }
        names.scroll(to: 9_999)
        defer { names.close() }
        #expect(names.scrolled == 0)
        #expect(!names.tree.scrollView.hasHorizontalScroller)
        let first = try names.place(ofDepth: 0).box.minX
        #expect(try (0..<4).map { try names.place(ofDepth: $0).box.minX - first } == [0, 12, 24, 36])
    }

    @Test func theEndOnlyMovesOnceKeywordsAreGone() throws {
        let names = try Names(levels: 9, count: 12_345)
        defer { names.close() }
        names.scroll(to: 9_999)
        let end = names.scrolled
        names.list.photoCounts = [:]
        names.layOut()
        #expect(names.scrolled == end, "nothing moves with the numbers")
        names.list.setOpen(false, 0)
        names.layOut()
        #expect(names.scrolled < end)
        #expect(names.scrolled > 0, "one long name is left")
        names.list.photoCounts = [0: 1_234_567]
        names.layOut()
        let before = names.scrolled
        names.scroll(to: 9_999)
        #expect(names.scrolled > before, "a longer number needs more room")
        names.list.show(try KeywordTree([Keyword(id: 1, parentID: nil, name: try KeywordName("Rome"))]))
        names.layOut()
        #expect(names.scrolled == 0, "the long name is gone")
    }

    enum Change: CaseIterable { case open, add, rename }

    /// The numbers have got shorter before, so that the list is wider than it needs to be.
    @Test(arguments: Change.allCases)
    func theEndStaysWhenNoKeywordIsGone(change: Change) throws {
        let names = try Names(levels: 9)
        defer { names.close() }
        var keywords = try #require(names.list.tree).keywords
        keywords.append(Keyword(id: 100, parentID: nil, name: try KeywordName("Rome")))
        keywords.append(Keyword(id: 101, parentID: 100, name: try KeywordName("Trastevere")))
        names.list.show(try KeywordTree(keywords))
        let ids = keywords.map(\.id)
        names.list.photoCounts = Dictionary(uniqueKeysWithValues: ids.map { ($0, 1_234_567) })
        names.layOut()
        names.scroll(to: 9_999)
        let end = names.scrolled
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
        #expect(end > 0 && names.scrolled == end)
    }

    /// Such as beside a permanent scroll bar.
    @Test func aNarrowerListIndentsLess() throws {
        let names = try Names(levels: 7, count: 7)
        defer { names.close() }
        let step = names.tree.outlineView.indentationPerLevel
        names.setWidth(RightPanel.width - 18)
        #expect(names.tree.outlineView.indentationPerLevel < step)
        names.scroll(to: 9_999)
        #expect(try names.place(ofDepth: 6).room >= NameWidth.width(of: longName, font: .role(.text)))
    }

    @Test func theNameOfARowIsShownFromItsStart() throws {
        let names = try Names(levels: 9)
        defer { names.close() }
        names.scroll(to: 9_999)
        names.tree.setSelection([5])
        #expect(try names.place(ofDepth: 5).covered == 0)
        #expect(try names.place(ofDepth: 4).covered > 0, "no further than needed")
        names.scroll(to: 3)
        names.tree.setSelection([4])
        #expect(names.scrolled == 3, "it can be seen already")
    }

    /// Only its heading is there then.
    @Test func aClosedListDoesNotScroll() throws {
        let names = try Names(levels: 9)
        defer { names.close() }
        names.scroll(to: 50)
        // What the section gives the tree then.
        names.tree.setNodes([])
        names.tree.scrollView.layoutSubtreeIfNeeded()
        #expect(names.scrolled == 0)
        #expect(!names.tree.scrollView.hasHorizontalScroller)
    }
}
#endif
