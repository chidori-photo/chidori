// Scenario: VoiceOver reads a folder in features/browsing/folder-tree.feature.
#if DEBUG
import AppKit
import Testing
@testable import ChidoriApp

extension WindowTests {
    @Test func voiceOverReadsNameStateAndLabelOfEachFolderAtOnce() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        // By role and not by text, because VoiceOver also reads an image without a name.
        let read = ExposedElement.rows(of: try app.folderTree()).map { row in
            row.all.filter { !["AXRow", "AXDisclosureTriangle"].contains($0.role) }
        }
        #expect(read.map { $0.map(\.text) } == [
            ["Library, Partly indexed"],
            ["Archive, Not indexed"],
            ["Old Trips, Missing, Green label"],
            ["Photos, Indexed, Red label"],
            ["Videos, Partly indexed, Purple label"],
        ])
    }

    @Test func voiceOverReadsNothingBesideTheRowWhileAFolderIsIndexed() throws {
        let controller = OutlineTreeController<Int>()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 260, height: 200)
        let mark = OutlineMark(shape: .progress, text: "Indexing")
        controller.setNodes([OutlineNodeSnapshot(id: 1, title: "Trips", mark: mark, detail: nil, children: [])])
        let cell = try #require(
            controller.outlineView.view(atColumn: 0, row: 0, makeIfNecessary: true) as? OutlineRowCellView)
        for isReduced in [false, true] {
            cell.configure(title: "Trips", mark: mark, detail: nil, isLoading: true, reducesMotion: isReduced)
            try #require(cell.showsProgress == !isReduced)
            let row = try #require(ExposedElement.rows(of: controller.outlineView).first)
            let read = row.all.filter { $0.role != "AXRow" }
            #expect(read.map(\.text) == ["Trips, Indexing, loading subfolders"])
        }
    }
}
#endif
