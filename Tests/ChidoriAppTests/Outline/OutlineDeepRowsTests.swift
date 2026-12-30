#if DEBUG
import AppKit
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// 200 points for the indentation, the name and what stands at the end.
@Test(arguments: [
    (0, 0, 12), (10, 0, 12), (11, 0, 10), (12, 0, 10), (13, 0, 8), (15, 0, 8), (16, 0, 6), (20, 0, 6), (21, 0, 5), (99, 0, 5),
    // With a number at the end.
    (6, 40, 12), (7, 40, 10), (8, 40, 10), (9, 40, 8), (10, 40, 8), (13, 40, 6), (14, 40, 5),
    // Without enough room, but with few levels.
    (3, 110, 12), (4, 110, 5),
] as [(Int, CGFloat, CGFloat)])
func deepRowsAreIndentedLess(depth: Int, roomAtEnd: CGFloat, step: CGFloat) {
    #expect(OutlineIndentation.step(width: 200, depth: depth, roomAtEnd: roomAtEnd) == step)
}

@Test func theIndentationNeverGrowsWithTheDepthOrShrinksWithTheWidth() {
    for width in stride(from: 0.0, through: 400, by: 7) {
        let steps = (0...40).map { OutlineIndentation.step(width: width, depth: $0, roomAtEnd: 30) }
        #expect(steps == steps.sorted(by: >), "\(width)")
        let wider = (0...40).map { OutlineIndentation.step(width: width + 7, depth: $0, roomAtEnd: 30) }
        #expect(zip(steps, wider).allSatisfy { $0 <= $1 }, "\(width)")
    }
}

/// A name that needs more than was added up couldn't be read to its end.
@MainActor
@Test(arguments: [
    "2024-08-17 Summer holidays with the whole family", "AVATAR To Vy WAVE", "illicit fjords", "京都の秋の旅行",
    // As a Mac writes it: the dots are characters of their own.
    "がぎぐげご パーティー".decomposedStringWithCanonicalMapping, "北京 上海 2019", "Café Ünal", "🏔 Hiking",
])
func widthsOfNamesAreAddedUp(name: String) {
    let exact = NameWidth.width(of: name, font: .role(.text))
    #expect(NameWidth.of(name) >= exact - 1)
    #expect(NameWidth.of(name) <= exact * 1.1 + 2)
}

private let longName = "2024-08-17 京都の秋の旅行 with the whole family"

/// A folder in a folder, down to this level, each with some without others in it. All have the same name.
@MainActor
private func openList(levels: Int = 12, width: CGFloat = 260) -> (OutlineTreeController<Int>, PretendWindow) {
    typealias Node = OutlineNodeSnapshot<Int>
    var nodes: [Node] = []
    for level in (0...levels).reversed() {
        nodes = (0..<5).map { number in
            Node(id: level * 10 + number, title: longName, mark: FolderMark.partlyIndexed.outlineMark, detail: nil,
                 children: number == 0 ? nodes : [])
        }
    }
    let controller = OutlineTreeController<Int>()
    let window = PretendWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = controller.scrollView
    controller.scrollView.scrollerStyle = .overlay
    controller.setNodes(nodes)
    for level in 0..<levels { controller.setExpanded(true, for: level * 10) }
    controller.setCounts(Dictionary(uniqueKeysWithValues: (0...levels).flatMap { level in
        (0..<5).map { (level * 10 + $0, 1_234) }
    }))
    window.layoutIfNeeded()
    return (controller, window)
}

@MainActor
private extension OutlineTreeController<Int> {
    /// Where the name and the number of a row are in the view. Both can be out of it.
    func places(row: Int) throws -> (name: NSRect, number: NSRect, whole: Bool) {
        let cell = try #require(outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? OutlineRowCellView)
        cell.layoutSubtreeIfNeeded()
        let fields = cell.subviews.compactMap { $0 as? NSTextField }
        let (name, number) = (try #require(fields.first), try #require(fields.last))
        return (name.convert(name.bounds, to: scrollView), number.convert(number.bounds, to: scrollView),
                name.frame.width >= name.intrinsicContentSize.width)
    }

    func scroll(to x: CGFloat, _ y: CGFloat? = nil) {
        let clip = scrollView.contentView
        let place = NSRect(origin: NSPoint(x: x, y: y ?? clip.bounds.minY), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(place).origin)
        scrollView.reflectScrolledClipView(clip)
        scrollView.window?.layoutIfNeeded()
    }

    var rowsInView: [Int] { Array(Range(outlineView.rows(in: outlineView.visibleRect)) ?? 0..<0) }
}

extension WindowTests {
    @Test(arguments: [230.0, 260, 300])
    func onlyNamesScrollSideways(width: Double) throws {
        let (controller, window) = openList(width: width)
        defer { window.close() }
        #expect(controller.outlineView.indentationPerLevel == (width == 300 ? 8 : 5))
        #expect(controller.scrollView.hasHorizontalScroller)
        let end = try controller.places(row: 0).number.maxX
        var starts: [CGFloat] = []
        // Down first, so that rows come into view while the list is scrolled sideways.
        for (x, y) in [(0.0, 0.0), (70, 0), (70, 9_999), (9_999, 9_999), (9_999, 500), (0, 500)] {
            controller.scroll(to: x, y)
            for row in controller.rowsInView {
                let (name, number, whole) = try controller.places(row: row)
                #expect(number.maxX == end, "row \(row) at \(x)")
                #expect(name.maxX < number.minX, "row \(row) at \(x)")
                if x == 9_999 { #expect(whole, "row \(row) can be read to its end") }
            }
            #expect(controller.outlineView.convert(controller.outlineView.bounds, to: controller.scrollView).minX == 0)
            starts.append(controller.scrollView.contentView.bounds.minX)
        }
        #expect(starts[1] == 70 && starts[2] == 70, "scrolling down doesn't scroll sideways")
        #expect(starts[3] == starts[4] && starts[3] > 70)
    }

    @Test(.enabled(if: PretendWindow.wheelScrolls, "The display is asleep")) func aWheelScrollsTheNamesSideways() async throws {
        let (controller, window) = openList()
        defer { window.close() }
        let before = try controller.places(row: 0)
        try await turnWheel(down: 0, right: 5, over: controller.scrollView) { controller.scrollView.contentView.bounds.minX }
        window.layoutIfNeeded()
        #expect(try controller.places(row: 0).number == before.number)
        #expect(try controller.places(row: 0).name.minX < before.name.minX)
    }

    /// The bar gets the wheel then, and only scrolls sideways itself.
    @Test(.enabled(if: PretendWindow.wheelScrolls, "The display is asleep"), arguments: [NSScroller.Style.overlay, .legacy])
    func aWheelOverTheSidewaysScrollBarScrollsUpAndDown(scrollBars: NSScroller.Style) async throws {
        let (controller, window) = openList()
        defer { window.close() }
        let scrollView = controller.scrollView
        scrollView.scrollerStyle = scrollBars
        window.layoutIfNeeded()
        let bar = try #require(scrollView.horizontalScroller)
        // One that isn't permanent gets the pointer only while macOS shows it.
        #expect(scrollBars == .overlay || scrollView.hitTest(NSPoint(x: 120, y: 5)) === bar)
        let clip = scrollView.contentView
        let start = clip.bounds.minY
        try await turnWheel(down: 5, right: 0, over: bar) { clip.bounds.minY - start }
        #expect(clip.bounds.minX == 0)
    }

    /// Turns a mouse wheel over a view until something has scrolled.
    ///
    /// On a very busy Mac, macOS drops about every fourth turn of a wheel, which it scrolls smoothly, and
    /// the next turn works again. So this turns it again after a while, as anyone would.
    private func turnWheel(down: Int32, right: Int32, over view: NSView, scrolled: @escaping () -> CGFloat) async throws {
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: -down, wheel2: -right, wheel3: 0))
        event.flags = []
        let turn = try #require(NSEvent(cgEvent: event))
        var asked = 0
        await waitUntil {
            let distance = scrolled()
            if distance == 0, asked.isMultiple(of: 400) { view.scrollWheel(with: turn) }
            asked += 1
            return distance > 10
        }
    }

    @Test func theArrowKeysShowTheStartOfTheName() throws {
        let (controller, window) = openList()
        defer { window.close() }
        controller.setSelection([1])
        controller.scroll(to: 9_999)
        let scrolled = controller.scrollView.contentView.bounds.minX
        let row = try #require(controller.row(for: 1))
        #expect(try controller.places(row: row).name.minX < 0)
        let down = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{F701}",
            charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))
        controller.outlineView.keyDown(with: down)
        window.layoutIfNeeded()
        #expect(controller.selectedIDs == [2])
        #expect(try controller.places(row: row + 1).name.minX > 0)
        #expect(controller.scrollView.contentView.bounds.minX < scrolled)

        // So does a row that something else than a click selects.
        controller.scroll(to: 9_999)
        controller.setSelection([4])
        window.layoutIfNeeded()
        #expect(try controller.places(row: #require(controller.row(for: 4))).name.minX > 0)
    }

    @Test func closingTheDeepFoldersGivesTheUsualIndentationBack() throws {
        let (controller, window) = openList()
        defer { window.close() }
        controller.scroll(to: 9_999)
        let scrolled = controller.scrollView.contentView.bounds.minX
        controller.setExpanded(false, for: 0)
        window.layoutIfNeeded()
        #expect(controller.outlineView.indentationPerLevel == OutlinePresentationMetrics.indentationPerLevel)
        #expect(controller.scrollView.contentView.bounds.minX < scrolled)
        #expect(try controller.places(row: 0).whole, "still at the end, which is nearer now")
    }

    /// Where it is drawn is where a click finds it.
    @Test func aTriangleScrollsWithItsName() throws {
        let (controller, window) = openList()
        defer { window.close() }
        func triangle(_ row: Int) throws -> NSView {
            let view = try #require(controller.outlineView.rowView(atRow: row, makeIfNecessary: false))
            return try #require(view.subviews.first { $0.identifier == NSOutlineView.disclosureButtonIdentifier })
        }
        let before = try triangle(5).frame
        controller.scroll(to: 25)
        #expect(try triangle(5).frame.minX == before.minX - 25)
        #expect(try triangle(0).isHidden, "it would lie beside the highlight")
        controller.scroll(to: 0)
        #expect(try triangle(5).frame == before)
        #expect(try !triangle(0).isHidden)
    }
}
#endif
