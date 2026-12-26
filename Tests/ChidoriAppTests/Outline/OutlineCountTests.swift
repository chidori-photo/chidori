// Scenarios: "The number is easy to read and moves nothing", "A narrow sidebar cuts off the
// name first" and "VoiceOver says what is counted" in features/browsing/photo-counts.feature.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
@testable import ChidoriApp

private typealias Node = OutlineNodeSnapshot<Int>

private func node(_ id: Int, _ title: String? = nil, mark: FolderMark = .indexed, children: [Node] = []) -> Node {
    Node(id: id, title: title ?? "Folder \(id)", mark: mark.outlineMark, detail: nil, children: children)
}

@MainActor
private func makeController(_ nodes: [Node], width: CGFloat = 260, height: CGFloat = 200) -> OutlineTreeController<Int> {
    let controller = OutlineTreeController<Int>()
    controller.spokenCount = LibrarySummaryText.mediaText
    controller.scrollView.frame = NSRect(x: 0, y: 0, width: width, height: height)
    controller.setNodes(nodes)
    controller.scrollView.layoutSubtreeIfNeeded()
    return controller
}

@MainActor
private extension OutlineTreeController<Int> {
    func cell(_ id: Int) throws -> OutlineRowCellView {
        let row = try #require(row(for: id))
        let cell = try #require(outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? OutlineRowCellView)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    var numbers: [String?] {
        (0..<outlineView.numberOfRows).map { row in
            (outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? OutlineRowCellView)?.countText
        }
    }
}

@MainActor
private func field(_ text: String, in cell: OutlineRowCellView) throws -> NSTextField {
    try #require(cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == text && !$0.isHidden })
}

extension WindowTests {
    @Test func theNumberIsBetweenTheNameAndTheMark() throws {
        let controller = makeController([
            node(1, "Travel", mark: .partlyIndexed, children: [node(2, "Rome"), node(3, "New", mark: .notIndexed)]),
        ])
        #expect(controller.numbers == [nil, nil, nil], "nothing is counted yet")
        #expect(try controller.cell(1).accessibilityLabel() == "Travel, Partly indexed")

        controller.setCounts([1: 348_141, 2: 0])
        #expect(controller.numbers == [348_141.formatted(), "0", nil])
        let cell = try controller.cell(1)
        #expect(cell.accessibilityLabel() == "Travel, \(348_141.formatted()) photos and videos, Partly indexed")
        #expect(cell.toolTip == "Travel\n\(348_141.formatted()) photos and videos\nPartly indexed")
        #expect(try controller.cell(2).accessibilityLabel() == "Rome, 0 photos and videos, Indexed")
        #expect(try controller.cell(3).accessibilityLabel() == "New, Not indexed")

        let name = try field("Travel", in: cell).frame
        let number = try field(348_141.formatted(), in: cell).frame
        let mark = try #require(cell.subviews.compactMap { $0 as? NSImageView }.first { $0.image != nil && $0.frame.minX > name.minX })
        #expect(name.maxX < number.minX)
        #expect(number.maxX < mark.frame.minX)
        #expect(mark.frame.maxX <= cell.bounds.maxX)
    }

    /// Rows are reused, so a number must not stay when another folder has none.
    @Test func aRowWithoutANumberHasTheWholeRoomForItsName() throws {
        let long = String(repeating: "long name ", count: 10)
        let cell = OutlineRowCellView(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        func nameWidth(_ count: OutlineCount?) throws -> CGFloat {
            cell.configure(title: long, count: count, mark: FolderMark.indexed.outlineMark, detail: nil)
            cell.layoutSubtreeIfNeeded()
            return try field(long, in: cell).frame.width
        }
        let whole = try nameWidth(nil)
        #expect(try nameWidth(OutlineCount(number: 12_345, spokenText: "")) < whole - 20)
        #expect(try nameWidth(nil) == whole)
        #expect(cell.countText == nil)
        #expect(cell.toolTip == "\(long)\nIndexed")
    }

    @Test func aNarrowSidebarCutsOffTheNameAndNotTheNumber() throws {
        let long = "2024-08-17 Summer holidays with the whole family"
        for width in [200.0, 260, 300] {
            let controller = makeController(
                [node(1, long, mark: .partlyIndexed, children: [node(2, long, mark: .partlyIndexed)])], width: width)
            controller.setCounts([1: 1_234_567, 2: 1_234_567])
            #expect(controller.outlineView.frame.width == controller.scrollView.contentSize.width, "no sideways scrolling")
            for id in [1, 2] {
                let cell = try controller.cell(id)
                let number = try field(1_234_567.formatted(), in: cell)
                #expect(number.frame.width >= number.intrinsicContentSize.width, "\(width)")
                let name = try field(long, in: cell)
                #expect(name.frame.width < name.intrinsicContentSize.width, "\(width)")
                #expect(name.frame.width > 40, "\(width)")
                #expect(name.frame.maxX < number.frame.minX, "\(width)")
                #expect(cell.convert(cell.bounds, to: controller.scrollView).maxX <= width)
            }
        }
    }

    /// The sidebar as wide as when chidori opens, and a folder six levels below the root folder
    /// with everything that a row can have.
    @Test func aDeepRowStillHasAPartOfItsName() throws {
        let long = "2024-08-17 Summer holidays with the whole family"
        var nodes: [Node] = []
        for depth in (0...6).reversed() {
            nodes = [Node(
                id: depth, title: long, mark: FolderMark.partlyIndexed.outlineMark,
                detail: ColorLabelText.outlineDetail(for: .purple), children: nodes)]
        }
        let controller = makeController(nodes, height: 400)
        for depth in 0...6 { controller.setExpanded(true, for: depth) }
        controller.scrollView.layoutSubtreeIfNeeded()
        controller.setCounts(Dictionary(uniqueKeysWithValues: (0...6).map { ($0, 1_234) }))
        #expect(controller.outlineView.frame.width == controller.scrollView.contentSize.width, "no sideways scrolling")
        let cell = try controller.cell(6)
        for text in [1_234.formatted(), "Purple"] {
            let field = try field(text, in: cell)
            #expect(field.frame.width >= field.intrinsicContentSize.width, "\(text)")
        }
        let name = try field(long, in: cell).frame
        #expect(name.width >= 24, "\(name.width) points")
    }

    @Test func aNewNumberMovesNothing() throws {
        let nodes = [node(0, "Library", children: (1...3_000).map { id in
            node(id, children: id == 1_000 ? [node(10_000)] : [])
        })]
        let controller = makeController(nodes)
        var counts = Dictionary(uniqueKeysWithValues: (0...3_000).map { ($0, $0) })
        controller.setCounts(counts)
        controller.setExpanded(true, for: 1_000)
        controller.syncSelectionFromBinding([1_002])
        controller.scrollView.layoutSubtreeIfNeeded()
        var selections = 0
        controller.onSelectionChange = { _ in selections += 1 }
        let place = controller.scrollView.contentView.bounds.origin
        #expect(place.y > 0)
        let cell = try controller.cell(1_002)
        let name = try field("Folder 1002", in: cell)
        let start = name.frame.minX
        func rowsInView() -> Int {
            var rows = 0
            controller.outlineView.enumerateAvailableRowViews { _, _ in rows += 1 }
            return rows
        }
        let rows = rowsInView()
        #expect(rows < 100)

        counts[1_002] = 9_999
        counts[2_500] = 8_888
        controller.setCounts(counts)
        controller.scrollView.layoutSubtreeIfNeeded()

        #expect(try controller.cell(1_002) === cell)
        #expect(cell.countText == 9_999.formatted())
        #expect(name.frame.minX == start)
        #expect(controller.selectedIDs == [1_002])
        #expect(selections == 0)
        #expect(controller.isExpanded(1_000))
        #expect(controller.scrollView.contentView.bounds.origin == place)
        #expect(rowsInView() == rows, "no row was made for a number out of view")
        // One that comes into view later has its newest number.
        #expect(try controller.cell(2_500).countText == 8_888.formatted())
    }

    /// The sidebar is glass, so what lies behind a row isn't always the same gray.
    @Test func theNumberIsGrayButReadable() throws {
        let cell = OutlineRowCellView(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        cell.configure(title: "Travel", count: OutlineCount(number: 5, spokenText: "5"), detail: nil)
        let number = try field("5", in: cell)
        func color() throws -> NSColor { try #require(number.textColor) }
        for (appearance, grays) in [(NSAppearance.Name.aqua, [0.84, 0.93, 1]), (.darkAqua, [0.1, 0.18, 0.3])] {
            for gray in grays {
                let contrast = try contrast(of: color(), onWhite: gray, in: appearance)
                #expect(contrast >= 4.5, "\(contrast) on \(gray), \(appearance.rawValue)")
                let name = try ChidoriAppTests.contrast(of: .labelColor, onWhite: gray, in: appearance)
                #expect(contrast < name, "it stands back behind the name")
            }
        }
        // A selected row with the keyboard has a strong color behind it.
        cell.backgroundStyle = .emphasized
        #expect(try color() == .alternateSelectedControlTextColor)
        cell.backgroundStyle = .normal
        #expect(try color() != .alternateSelectedControlTextColor)
    }

    /// The appearances of macOS for this can't be made while the setting is off, so only the
    /// setting is pretended.
    @Test func withIncreaseContrastTheNumberIsAsStrongAsTheName() throws {
        let before = OutlineRowCellView.increasesContrast
        defer { OutlineRowCellView.increasesContrast = before }
        OutlineRowCellView.increasesContrast = { false }
        let cell = OutlineRowCellView(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        cell.appearance = NSAppearance(named: .aqua)
        cell.configure(title: "Travel", count: OutlineCount(number: 5, spokenText: "5"), detail: nil)
        let (name, number) = (try field("Travel", in: cell), try field("5", in: cell))
        #expect(number.textColor != name.textColor)

        // Turning the setting on changes the appearance of all views.
        OutlineRowCellView.increasesContrast = { true }
        cell.appearance = NSAppearance(named: .darkAqua)
        #expect(number.textColor == name.textColor)
        cell.backgroundStyle = .emphasized
        #expect(number.textColor == .alternateSelectedControlTextColor)
        cell.backgroundStyle = .normal
        #expect(number.textColor == name.textColor)

        OutlineRowCellView.increasesContrast = { false }
        cell.appearance = NSAppearance(named: .aqua)
        #expect(number.textColor != name.textColor)
    }

    @Test func voiceOverReadsTheNumberInTheFolderTree() async throws {
        let model = PreviewFixtures.makeModel()
        let app = await HostedApp(model)
        defer { app.close() }
        let photos = try #require(model.folderNodes.first?.children.first { $0.title == "Photos" }).id
        model.photoCounts = [photos: 1]
        await app.settle()
        // By role and not by text, because VoiceOver also reads an image without a name.
        let read = ExposedElement.rows(of: try app.folderTree()).map { row in
            row.all.filter { !["AXRow", "AXDisclosureTriangle"].contains($0.role) }
        }
        #expect(read.map { $0.map(\.text) } == [
            ["Library, Partly indexed"],
            ["Archive, Not indexed"],
            ["Old Trips, Missing, Green label"],
            ["Photos, 1 photo or video, Indexed, Red label"],
            ["Videos, Partly indexed, Purple label"],
        ])
    }
}
#endif
