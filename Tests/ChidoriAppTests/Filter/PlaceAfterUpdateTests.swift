// Covers "Updating" in features/browsing/filtered-photos-stay.feature: where the photos are after
// Update Photos. `PlaceAfterChangeTests` has the rules without a view, and
// `UpdateSmartCollectionTests` the same in a smart collection.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// 400 photos behind a filter that all of them fit so far.
@MainActor
private func openFilteredApp(isShuffled: Bool = false) async throws -> HostedApp {
    let app = await HostedApp(
        try makeLoupeModel(NumberedPhotoLoader()), size: NSSize(width: 1_200, height: 850))
    try await app.showNumberedPhotos(400)
    let model = app.model
    if isShuffled {
        var random = SplitMix64(seed: 1_215)
        let contents = try #require(model.folderContents)
        let folder = try #require(contents.folder)
        model.showFolderContents(FolderContents(
            folder: folder,
            snapshot: try MediaIDSnapshot(
                folderID: folder.id, itemIDs: contents.snapshot.itemIDs.shuffled(using: &random)),
            items: []))
    }
    app.fit(hiding: [])
    await model.filter(labels: [nil])
    await app.settle()
    return app
}

@MainActor
private extension HostedApp {
    var itemIDs: [Int64] { model.openContents?.snapshot.itemIDs ?? [] }

    func strip() throws -> NSCollectionView { try #require(filmstrip as NSCollectionView?) }

    /// The filter finds all photos but these from now on.
    func fit(hiding hidden: Set<Int64>) {
        model.probeFilter { [model] _, _ in
            Set(await model.folderContents?.allItems.itemIDs ?? []).subtracting(hidden)
        }
    }

    /// As if the user had rejected these photos, and then chose Update Photos.
    func update(hiding hidden: Set<Int64>) async throws {
        fit(hiding: hidden)
        await model.updateFilteredPhotos()
        await settle()
        try #require(hidden.isDisjoint(with: itemIDs))
    }

    /// The left edge of a photo in the filmstrip.
    func stripPlace(of itemID: Int64) throws -> CGFloat {
        try cellFrame(ofItem: #require(itemIDs.firstIndex(of: itemID)), in: strip()).minX
    }

    /// The upper edge of a photo in the grid.
    func height(of itemID: Int64) throws -> CGFloat {
        try cellFrame(ofItem: #require(itemIDs.firstIndex(of: itemID))).maxY
    }

    /// Scrolls so that this photo begins so far from the left and the upper edge.
    func scroll(to index: Int, left: CGFloat, top: CGFloat) async throws {
        let path = IndexPath(item: index, section: 0)
        try await scrollStrip(to: #require(try strip().layoutAttributesForItem(at: path)).frame.minX - left)
        if model.loupe == nil {
            try scrollGrid(to: #require(try grid().layoutAttributesForItem(at: path)).frame.minY - top)
            await settle()
        }
    }

    func scrollStrip(to x: CGFloat) async throws {
        let area = try #require(try strip().enclosingScrollView)
        area.contentView.scroll(to: NSPoint(x: x, y: 0))
        area.reflectScrolledClipView(area.contentView)
        await settle()
    }

    /// Whether a view is scrolled as far as it can be in either direction.
    func isAtAnEnd(_ view: NSCollectionView) throws -> Bool {
        let area = try #require(view.enclosingScrollView)
        let (bounds, content) = (area.contentView.bounds, view.frame)
        return bounds.minX <= 0.5 && bounds.minY <= 0.5 - area.contentInsets.top
            || view === filmstrip && bounds.maxX >= content.maxX - 0.5
            || view !== filmstrip && bounds.maxY >= content.maxY + area.contentInsets.bottom - 0.5
    }
}

extension WindowTests {
    /// The maintainer's steps in #1215.
    ///
    /// - Parameter gone: How many photos before the active one go. With 15, the one at the left edge
    ///   of the strip is among them.
    @Test(arguments: [3, 15], [(false, false), (true, false), (false, true)])
    func anUpdateLeavesTheActivePhotoWhereItIsInTheFilmstrip(
        gone: Int, view: (isShuffled: Bool, isLoupe: Bool)
    ) async throws {
        let app = try await openFilteredApp(isShuffled: view.isShuffled)
        defer { app.close() }
        let photo = app.itemIDs[200]
        app.model.selectItem(photo)
        if view.isLoupe { app.model.openLoupe() }
        await app.settle()
        let place = try app.stripPlace(of: photo)
        try await app.update(hiding: Set(app.itemIDs[(200 - gone)..<200]))
        #expect(abs(try app.stripPlace(of: photo) - place) < 1)
        #expect(app.model.selectedItemID == photo)
    }

    @Test(arguments: [false, true])
    func anUpdateLeavesTheActivePhotoWhereItIsInTheGrid(isShuffled: Bool) async throws {
        let app = try await openFilteredApp(isShuffled: isShuffled)
        defer { app.close() }
        let photo = app.itemIDs[200]
        app.model.selectItem(photo)
        await app.settle()
        let height = try app.height(of: photo)
        try await app.update(hiding: Set(app.itemIDs[170..<200]))
        #expect(abs(try app.height(of: photo) - height) < 1)
    }

    /// Not in the middle, where a photo comes that I go to.
    @Test(arguments: [false, true], [false, true])
    func theNextPhotoTakesThePlaceOfTheActiveOne(isShuffled: Bool, isLoupe: Bool) async throws {
        let app = try await openFilteredApp(isShuffled: isShuffled)
        defer { app.close() }
        let (photo, next) = (app.itemIDs[200], app.itemIDs[203])
        app.model.selectItem(photo)
        if isLoupe { app.model.openLoupe() }
        await app.settle()
        try await app.scroll(to: 200, left: 230, top: 210)
        let place = try app.stripPlace(of: photo)
        let height = isLoupe ? nil : try app.height(of: photo)
        try await app.update(hiding: Set(app.itemIDs[185..<203]))
        #expect(app.model.selectedItemID == next)
        #expect(abs(try app.stripPlace(of: next) - place) < 1)
        if let height {
            #expect(abs(try app.height(of: next) - height) < 1)
        }
    }

    /// Then the next photo that is left takes the place of the one at the edge.
    @Test(arguments: [false, true])
    func anUpdateDoesNotGoToAnActivePhotoOutOfView(isShuffled: Bool) async throws {
        let app = try await openFilteredApp(isShuffled: isShuffled)
        defer { app.close() }
        let photo = app.itemIDs[20]
        app.model.selectItem(photo)
        await app.settle()
        try await app.scroll(to: 200, left: 0, top: 0)
        let first = app.itemIDs[try app.photosInView().range.lowerBound]
        let index = try #require(app.itemIDs.firstIndex(of: first))
        let (next, nextInStrip) = (app.itemIDs[index + 5], app.itemIDs[205])
        let (height, place) = (try app.height(of: first), try app.stripPlace(of: app.itemIDs[200]))
        let hidden = Set(app.itemIDs[index..<index + 5]).union(app.itemIDs[200..<205])
        try #require(!hidden.contains(next) && !hidden.contains(nextInStrip))
        try await app.update(hiding: hidden)
        #expect(app.model.selectedItemID == photo)
        #expect(abs(try app.height(of: next) - height) < 1)
        #expect(abs(try app.stripPlace(of: nextInStrip) - place) < 1)
    }

    /// Any photos go, wherever I am.
    @Test func afterRandomUpdatesTheActivePhotoIsWhereItWas() async throws {
        var random = SplitMix64(seed: 1_215)
        let app = try await openFilteredApp()
        defer { app.close() }
        var kept = 0
        var hidden: Set<Int64> = []
        for round in 0..<25 {
            // All are back every few rounds.
            if round.isMultiple(of: 5) { hidden = [] }
            try await app.update(hiding: hidden)
            let index = Int.random(in: 0..<app.itemIDs.count, using: &random)
            let photo = app.itemIDs[index]
            app.model.selectItem(photo)
            await app.settle()
            try await app.scroll(
                to: index, left: .random(in: 0...800, using: &random), top: .random(in: 0...300, using: &random))
            let isInGrid = try app.photosInView().range.contains(index)
            let (height, place) = (try app.height(of: photo), try app.stripPlace(of: photo))
            let share = Double.random(in: 0...0.5, using: &random)
            hidden.formUnion(app.itemIDs.filter { _ in Double.random(in: 0...1, using: &random) < share })
            let left = app.itemIDs[index...].first { !hidden.contains($0) }
                ?? app.itemIDs[..<index].last { !hidden.contains($0) }
            try await app.update(hiding: hidden)
            let active = try #require(left)
            #expect(app.model.selectedItemID == active, "round \(round)")
            if try !app.isAtAnEnd(app.strip()) {
                kept += 1
                #expect(abs(try app.stripPlace(of: active) - place) < 1, "round \(round)")
            }
            if isInGrid, try !app.isAtAnEnd(app.grid()) {
                kept += 1
                #expect(abs(try app.height(of: active) - height) < 1, "round \(round)")
            }
        }
        #expect(kept > 25)
    }
}
#endif
