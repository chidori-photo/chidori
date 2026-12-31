// Scenarios: features/labeling/keyword-list.feature
#if DEBUG
import AppKit
import Testing
@testable import ChidoriApp

extension WindowTests {
    /// AppKit slides the rows below when a keyword is opened or closed. A name that was placed meanwhile, by
    /// where its row was just then, stayed cut off above or below it, and the row looked empty.
    @Test func openingAKeywordLeavesNoRowEmpty() async throws {
        let (model, _) = try makeKeywordModel()
        let keywords = (0..<12).flatMap { top in (0..<4).map { "Place \(top) > Part \($0) > Corner \($0)" } }
        try model.createKeywords(keywords.joined(separator: ", "))
        model.expandsKeywordList = true
        model.showsRightPanel = true
        await model.readKeywordTree()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await app.openForClicks()
        let list = try app.panelList()
        // Opened below each other, closed again, and opened: the rows of one slide are used again in the next.
        for name in ["Place 1", "Place 3", "Place 0", "Place 1", "Place 0", "Place 3", "Place 1"] {
            let id = try model.keywordID(name)
            let row = try #require(model.keywordList.rows.firstIndex { $0.keywordID == id })
            let triangle = try #require(list.rowView(atRow: row, makeIfNecessary: false)?.subviews.first {
                $0.identifier == NSOutlineView.disclosureButtonIdentifier
            } as? NSButton)
            // As a click, with the slide. `expandItem` has none.
            triangle.sendAction(triangle.action, to: triangle.target)
            app.window.layoutIfNeeded()
            await waitUntil { !list.isSlidingRows }
            await app.settle()
            list.enumerateAvailableRowViews { rowView, row in
                guard let cell = rowView.view(atColumn: 0) as? NSView else { return }
                #expect(cell.frame.minY == 0 && cell.frame.height == rowView.bounds.height, "\(name), row \(row): \(cell.frame)")
            }
        }
    }
}

private extension NSOutlineView {
    /// Meanwhile, AppKit has the rows in a view of its own.
    var isSlidingRows: Bool {
        var isSliding = false
        enumerateAvailableRowViews { rowView, _ in
            if rowView.superview !== self { isSliding = true }
        }
        return isSliding
    }
}
#endif
