// Covers "What I see in another order" in features/browsing/sort-order.feature, "A photo I select
// elsewhere" in features/browsing/selection.feature, and "I keep my place" in
// features/thumbnails/grid-rows.feature.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// What the views do after a change that isn't a refresh. `PlaceAfterRefreshTests` has those,
/// and `PlaceAfterChangeTests` the rules without a view.
extension WindowTests {
    @Test(arguments: [false, true])
    func anotherOrderGoesToMyActivePhotoOrStaysAsFarDown(hasActivePhoto: Bool) async throws {
        let app = try await openScrolledApp()
        defer { app.close() }
        let model = app.model
        if hasActivePhoto {
            model.selectItem(10_021)
            await app.settle()
            try app.scrollGrid(to: 5_000)
            await app.settle()
        }
        let offset = try app.gridOffset()
        let contents = try #require(model.folderContents)
        var choice = model.orderChoice
        choice.sortOrder = choice.sortOrder == .filename ? .captureDate : .filename
        model.use(choice)
        model.showFolderContents(FolderContents(
            folder: try #require(contents.folder),
            snapshot: try MediaIDSnapshot(
                folderID: try #require(contents.folder).id, itemIDs: contents.snapshot.itemIDs.reversed()),
            items: []))
        await app.settle()
        if hasActivePhoto {
            #expect(try app.showsWholeCell(ofItem: 379))
        } else {
            #expect(try app.gridOffset() == offset)
        }
    }

    /// Also if it is in view already.
    @Test func aPhotoISelectElsewhereComesToTheMiddle() async throws {
        let app = try await openScrolledApp()
        defer { app.close() }
        let index = try app.photosInView().range.upperBound
        app.model.selectItem(Int64(10_001 + index))
        await app.settle()
        let area = try #require(try app.grid().enclosingScrollView)
        let cell = try #require(app.grid().layoutAttributesForItem(at: IndexPath(item: index, section: 0))).frame
        #expect(abs(cell.midY - ThumbnailGridView.Coordinator.uncoveredRect(of: area).midY) < 1)
    }

    /// The photo that was at the top when I last scrolled stays, not my active one.
    @Test func anotherSizeKeepsThePhotoAtTheTop() async throws {
        let app = try await openScrolledApp()
        defer { app.close() }
        app.model.selectItem(Int64(10_001 + (try app.photosInView().range.upperBound)))
        await app.settle()
        let photo = try #require(app.model.browserScrollAnchors[.grid])
        app.model.thumbnailSize = ThumbnailGridMetrics.minimumSide
        await app.waitForChosenSize()
        let index = Int(photo.itemID) - 10_001
        let distance = try app.uncoveredGridFrame().maxY - app.cellFrame(ofItem: index).maxY
        let half = try app.cellFrame(ofItem: index).height / 2
        #expect(abs(distance - max(photo.offsetY, -half)) < 1)
    }
}

@MainActor
private func openScrolledApp() async throws -> HostedApp {
    let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()))
    try await app.showNumberedPhotos(400)
    try app.scrollGrid(to: 5_000)
    await app.settle()
    return app
}

@MainActor
private extension HostedApp {
    func gridOffset() throws -> CGFloat {
        try #require(try grid().enclosingScrollView).contentView.bounds.origin.y
    }
}
#endif
