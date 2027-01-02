// Scenarios: "The rows stay on the screen" in features/browsing/shared-sidebar.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// What a list shows, measured on the screen. All numbers are in points from the window's lower edge.
private struct ShownList: Equatable {
    struct Row: Equatable {
        let name: String
        /// From the start of the list, which is the folders' heading or the first collection.
        let place: CGFloat
        let isSelected: Bool
        let isOpen: Bool
    }

    var rows: [Row]
    /// How far it is scrolled down.
    var scrolled: CGFloat
    /// The upper edge of what is in view, below the toolbar or the collections' heading.
    let top: CGFloat
    let height: CGFloat
    static let rowHeight: CGFloat = 24

    /// All rows, with the space below the last one.
    var length: CGFloat { (rows.last?.place ?? 0) + Self.rowHeight + 10 }

    func place(_ name: String) -> CGFloat? { rows.first { $0.name == name }?.place }

    func isWhole(_ row: Row) -> Bool { row.place >= scrolled && row.place + Self.rowHeight <= scrolled + height }

    /// Where it should be scrolled to after a change, found by trying all places from the best one on.
    ///
    /// - Parameters:
    ///   - after: The rows by then, and the new height.
    ///   - fixed: The row that stays where it is on the screen, or nil if none has a new place in the list.
    ///   - movesAsAWhole: Whether the window has another height.
    func expected(_ after: ShownList, fixed: String?, movesAsAWhole: Bool) -> CGFloat {
        var best = scrolled
        if let fixed, let old = place(fixed), let new = after.place(fixed) { best += new - old }
        // What was in view of the rows that matter, once the others made room for new ones.
        let window = best...best + height
        let parts: [ClosedRange<CGFloat>] = (after.rows.filter(\.isSelected) + after.rows.filter(\.isOpen)).compactMap {
            let row = $0.place...$0.place + Self.rowHeight
            let part = row.clamped(to: window)
            return part.lowerBound < part.upperBound ? part : nil
        }
        if !movesAsAWhole { best += top - after.top }
        let end = max(0, after.length - after.height)
        var places = stride(from: 0, through: end, by: 0.5).map { $0 }
        for part in parts {
            // As many as there is room for, the selected ones first.
            let fitting = places.filter { $0 <= part.lowerBound && $0 + after.height >= part.upperBound }
            if !fitting.isEmpty { places = fitting }
        }
        return places.min { abs($0 - best) < abs($1 - best) } ?? 0
    }
}

@MainActor
private extension HostedApp {
    func outline(_ name: String) throws -> NSOutlineView {
        try #require(views(NSOutlineView.self).first { $0.accessibilityLabel() == name })
    }

    func shown(_ name: String) throws -> ShownList {
        let list = try outline(name)
        let area = try #require(list.enclosingScrollView)
        let frame = area.convert(area.bounds, to: nil)
        let heading: CGFloat = name == "Folders" ? 26 : 0
        let top = min(frame.maxY, window.contentLayoutRect.height)
        let first = list.convert(list.rect(ofRow: 0), to: nil).maxY
        let rows = try (0..<list.numberOfRows).map { row in
            let cell = try #require(list.view(atColumn: 0, row: row, makeIfNecessary: true) as? OutlineRowCellView)
            return ShownList.Row(
                name: cell.titleText, place: first - list.convert(list.rect(ofRow: row), to: nil).maxY + heading,
                isSelected: list.selectedRowIndexes.contains(row),
                isOpen: name == "Collections" && model.collections.nodes.flatMap { [$0] + $0.children }.contains {
                    $0.title == cell.titleText && $0.symbolName == "gearshape.fill"
                })
        }
        return ShownList(rows: rows, scrolled: first + heading - top, top: top, height: top - frame.minY)
    }
}

/// The folders by their numbers, each with this many others in it. Their names have the same order.
private func folderList(_ folders: [Int: Int], previous: FolderList?) throws -> FolderList {
    func row(_ id: Int, _ parent: Int?, _ path: String, depth: Int) throws -> LibraryFolderRow {
        // Indexed, so that expanding one asks nobody: the catalog has other folders with these numbers,
        // and the tree would be read from there again.
        LibraryFolderRow(folder: try Folder(
            id: Int64(id), volumeID: 1, parentID: parent.map(Int64.init), path: RelativePath(path),
            indexState: .indexed, lastCheckedAt: 0, subfoldersKnown: true), depth: depth)
    }
    var rows = [try row(1, nil, "Library", depth: 0)]
    for (number, count) in folders.sorted(by: { $0.key < $1.key }) {
        let name = "Library/Folder \(1_000 + number)"
        rows.append(try row(1_000 + number, 1, name, depth: 1))
        for child in 0..<count {
            rows.append(try row(
                100_000 + 100 * number + child, 1_000 + number, "\(name)/\(1_000 + number) \(child)", depth: 2))
        }
    }
    return FolderList(rows: rows, previous: previous)
}

extension WindowTests {
    /// Whatever happens in whatever order, no row that is in view moves unless there is no other way.
    /// `ShownList.expected` says which way that is.
    @Test(.likeOnTheMaintainersMac, arguments: layoutSeeds(1...24, inMerge: 6))
    func noRowMovesByItself(seed: UInt64) async throws {
        var random = SplitMix64(seed: seed)
        let model = PreviewFixtures.makeModel()
        for folder in 1...3 {
            let id = try model.addCollectionFolder("Trips \(folder)")
            for number in 1...folder + 1 { try model.addCollection("Trip \(folder) \(number)", in: id) }
        }
        for number in 0..<[0, 4, 60][Int(seed) % 3] { try model.addCollection("Year \(1_900 + number)") }
        var folders = Dictionary(uniqueKeysWithValues: (0..<[3, 12, 40][Int(seed) / 3 % 3]).map { ($0 * 20, $0 % 4) })
        model.folderList = try folderList(folders, previous: nil)
        let app = await HostedApp(model, size: NSSize(width: 960, height: 650))
        defer { app.close() }
        app.window.pointer = NSPoint(x: 500, y: 300)
        await waitUntil { model.collections.isShown }
        await app.settle()

        let edge = try #require(app.views(PaneEdgeView.self).first { $0.accessibilityLabel() == "Collections size" })
        func mouse(_ type: NSEvent.EventType, _ y: CGFloat, clicks: Int = 1) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 100, y: y), modifierFlags: [], timestamp: 0,
                windowNumber: app.window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }
        var held: CGFloat?
        /// The line stays from when the pointer comes to the collections until it leaves the sidebar.
        func movePointer(to point: NSPoint, line: CGFloat) throws {
            try app.window.movePointer(to: point, over: app.views(PointerAreaView.self))
            if point.x > 250 {
                held = nil
            } else if point.y < line + 3 {
                held = held ?? line
            }
        }

        var chosen: CGFloat?
        var steps: [String] = []
        for _ in 1...60 {
            let before = [try app.shown("Folders"), try app.shown("Collections")]
            let line = before[1].top + 27
            // The row that keeps its place in each list, and whether the user scrolled that one.
            var fixed = [String?](repeating: nil, count: 2)
            var isUsers = [false, false]
            var movesAsAWhole = false
            switch Int.random(in: 0..<11, using: &random) {
            case 0, 1, 2:
                let index = Int.random(in: 0...1, using: &random)
                let list = try app.outline(["Folders", "Collections"][index])
                let rows = before[index].rows.indices.filter {
                    before[index].isWhole(before[index].rows[$0]) && list.isExpandable(list.item(atRow: $0))
                }
                guard let row = rows.randomElement(using: &random) else { continue }
                let item = list.item(atRow: row)
                steps.append("open or close \(before[index].rows[row].name)")
                fixed[index] = before[index].rows[row].name
                list.isItemExpanded(item) ? list.collapseItem(item) : list.expandItem(item)
            case 3, 4:
                let number = Int.random(in: 0..<800, using: &random)
                let count = Int.random(in: 1...3, using: &random)
                steps.append("indexing finds \(count) at \(number)")
                for new in number..<number + count where folders[new] == nil { folders[new] = new % 3 }
                // The row under the pointer, or else the first one in view, also if the toolbar cuts it off.
                let pointer = try #require(app.window.pointer)
                let y = pointer.x < 250 && pointer.y > line ? before[0].top - pointer.y + before[0].scrolled : -1
                fixed[0] = (before[0].rows.first { $0.place <= y && y < $0.place + ShownList.rowHeight }
                    ?? before[0].rows.first { $0.place + ShownList.rowHeight > before[0].scrolled })?.name
                model.folderList = try folderList(folders, previous: model.folderList)
            case 5:
                let height = [500.0, 650, 800, 1_000].randomElement(using: &random)!
                steps.append("window \(height)")
                movesAsAWhole = true
                await app.resize(to: NSSize(width: 960, height: height))
            case 6, 7:
                let index = Int.random(in: 0...1, using: &random)
                let distance = [-400.0, -30, 11, 300].randomElement(using: &random)!
                steps.append("scroll \(index) by \(distance)")
                isUsers[index] = true
                let area = try #require(try app.outline(["Folders", "Collections"][index]).enclosingScrollView)
                area.contentView.scroll(to: area.contentView.constrainBoundsRect(
                    area.contentView.bounds.offsetBy(dx: 0, dy: distance)).origin)
                area.reflectScrolledClipView(area.contentView)
            case 8:
                let index = Int.random(in: 0...1, using: &random)
                isUsers = [true, true]
                let ids = model.collections.nodes.flatMap { [$0.id] + $0.children.map(\.id) }
                if index == 0 {
                    let some = (0..<Int.random(in: 1...2, using: &random)).compactMap { _ in
                        model.folderList.rows.randomElement(using: &random)?.folder.id
                    }
                    steps.append("select folders \(some)")
                    model.selectedFolderIDs = some
                } else {
                    steps.append("highlight and open collections")
                    model.collections.highlighted = ids.randomElement(using: &random)
                    if case .collection(let id) = ids.randomElement(using: &random) { model.collections.requested = id }
                }
            case 9:
                let point = [
                    NSPoint(x: 100, y: line + 2), NSPoint(x: 100, y: line - 5), NSPoint(x: 100, y: 30),
                    NSPoint(x: 100, y: line + 60), NSPoint(x: 500, y: 300),
                ].randomElement(using: &random)!
                steps.append("pointer to \(point)")
                try movePointer(to: point, line: line)
            default:
                if Bool.random(using: &random) {
                    steps.append("double-click on the line")
                    edge.mouseDown(with: try mouse(.leftMouseDown, line, clicks: 2))
                    if chosen != nil { (chosen, held) = (nil, nil) }
                } else {
                    let distance = CGFloat([-200, -31, 24, 150].randomElement(using: &random)!)
                    steps.append("drag the line by \(distance)")
                    edge.mouseDown(with: try mouse(.leftMouseDown, line))
                    edge.mouseDragged(with: try mouse(.leftMouseDragged, line + distance))
                    let sidebar = app.window.contentLayoutRect.height
                    let place = min(max(line + distance, 109), sidebar - 109)
                    if place != line { chosen = place }
                }
                edge.mouseUp(with: try mouse(.leftMouseUp, line))
                // The pointer may be somewhere else by now, which macOS reports.
                await app.settle()
                let now = try app.shown("Collections").top + 27
                try movePointer(to: try #require(app.window.pointer), line: now)
            }
            await app.settle()

            let after = [try app.shown("Folders"), try app.shown("Collections")]
            let sidebar = app.window.contentLayoutRect.height
            // The line above the collections' heading belongs to them.
            let shared = min(27 + after[1].length, max(sidebar * 0.4, sidebar - after[0].length))
            let expectedLine = min(max(chosen ?? held ?? shared, 109), sidebar - 109)
            let story = "seed \(seed): \(steps.suffix(12).joined(separator: ", "))"
            try #require(after[1].top + 27 == expectedLine, "\(story)")
            for index in 0...1 where !isUsers[index] {
                let expected = before[index].expected(after[index], fixed: fixed[index], movesAsAWhole: movesAsAWhole)
                try #require(
                    after[index].scrolled == expected,
                    "\(after[index].scrolled) for \(expected): list \(index), \(before[index].rows.count) to \(after[index].rows.count) rows, height \(before[index].height) to \(after[index].height), before \(before[index].scrolled), top \(before[index].top) to \(after[index].top): \(story)")
            }
        }
    }
}
#endif
