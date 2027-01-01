// Covers "New photos don't move the ones I look at", "New photos don't move the ones at the start
// either", "Only I go to another photo" and "A refresh while I filter" in
// features/browsing/folder-refresh.feature, "I stay where I was" in
// features/browsing/filter-bar.feature, and "At the start of a folder, I see the photos that come
// first" in features/browsing/subfolders.feature.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Which photo is active.
enum ActivePhoto: CaseIterable {
    case none, inView, outOfView
}

@MainActor
private func openApp(
    photos: Int = 400, size: NSSize = HostedApp.smallest, scrollBars: NSScroller.Style? = nil
) async throws -> HostedApp {
    let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: size, scrollBars: scrollBars)
    try await app.showNumberedPhotos(photos)
    return app
}

@MainActor
private extension HostedApp {
    func strip() throws -> NSCollectionView { try #require(filmstrip as NSCollectionView?) }

    var itemIDs: [Int64] { model.openContents?.snapshot.itemIDs ?? [] }

    /// Shows the open folder with these photos, as a refresh does that finds them.
    func refresh(_ change: (inout [Int64]) -> Void) async throws {
        let folder = try #require(model.folderContents?.folder)
        var itemIDs = itemIDs
        change(&itemIDs)
        model.showFolderContents(FolderContents(
            folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: itemIDs), items: []))
        await settle()
    }

    /// The same after turning Show Photos in Subfolders on or off.
    func turnTheSwitch(_ change: (inout [Int64]) -> Void) async throws {
        var choice = model.orderChoice
        choice.showsSubfolders.toggle()
        model.use(choice)
        try await refreshWithFilter(change)
    }

    /// Hides every third photo, but none that a refresh adds.
    func hideEveryThird(besides hidden: Set<Int64> = []) async throws {
        let folder = try #require(model.folderContents)
        let first = try #require(folder.allItems.itemIDs.first)
        model.probeFilter { [model] _, _ in
            let all = await model.folderContents?.allItems.itemIDs ?? []
            return Set(all.filter { $0 >= 20_000 || ($0 - first) % 3 != 0 }).subtracting(hidden)
        }
        await model.filter(labels: [nil])
        await settle()
    }

    /// The same as `refresh` while a filter hides photos.
    func refreshWithFilter(_ change: (inout [Int64]) -> Void) async throws {
        let contents = try #require(model.folderContents)
        var itemIDs = contents.allItems.itemIDs
        change(&itemIDs)
        model.showFolderContents(FolderContents(
            folder: try #require(contents.folder),
            snapshot: try MediaIDSnapshot(folderID: try #require(contents.folder).id, itemIDs: itemIDs), items: []))
        await model.waitForFilter()
        await settle()
    }

    func scrollStrip(to x: CGFloat) async throws {
        let area = try #require(try strip().enclosingScrollView)
        area.contentView.scroll(to: NSPoint(x: x, y: 0))
        area.reflectScrolledClipView(area.contentView)
        await settle()
    }

    func index(of itemID: Int64) throws -> Int {
        try #require(itemIDs.firstIndex(of: itemID))
    }

    /// How far below the upper edge of the grid's area a photo is.
    func height(of itemID: Int64) throws -> CGFloat {
        try gridFrame().maxY - cellFrame(ofItem: index(of: itemID)).maxY
    }

    /// How far to the right a photo in the filmstrip is.
    func stripPlace(of itemID: Int64) throws -> CGFloat {
        try cellFrame(ofItem: index(of: itemID), in: strip()).minX
    }

    /// The photo nearest to the middle of the filmstrip.
    func photoInTheMiddleOfTheStrip() throws -> Int64 {
        let strip = try strip()
        let middle = NSPoint(x: strip.visibleRect.midX, y: strip.visibleRect.midY)
        let cells = strip.collectionViewLayout?.layoutAttributesForElements(in: strip.visibleRect) ?? []
        let nearest = cells.min { abs($0.frame.midX - middle.x) < abs($1.frame.midX - middle.x) }
        return itemIDs[try #require(nearest?.indexPath).item]
    }

    func offsets() throws -> [CGPoint] {
        try [grid(), strip()].map { try #require($0.enclosingScrollView).contentView.bounds.origin }
    }
}

/// The smallest window, but as high as the filmstrip needs with a permanent scroll bar. The
/// filter row would otherwise leave no room for it there.
@MainActor
private func sizeWithFilmstrip(_ scrollBars: NSScroller.Style) -> NSSize {
    NSSize(
        width: HostedApp.smallest.width,
        height: HostedApp.smallest.height + HostedApp.spaceForScrollBar(scrollBars))
}

extension WindowTests {
    @Test(arguments: ActivePhoto.allCases, [-20, 0, 1, 3, 150])
    func aRefreshKeepsThePhotosInViewWhereTheyAre(active: ActivePhoto, added: Int) async throws {
        let app = try await openApp()
        defer { app.close() }
        if active != .none {
            app.model.selectItem(app.itemIDs[active == .inView ? 201 : 390])
            await app.settle()
        }
        // Rows and photos are cut off at the edges.
        let row = try #require(app.grid().layoutAttributesForItem(at: IndexPath(item: 201, section: 0))).frame
        try app.scrollGrid(to: row.minY - 70)
        let cell = try #require(app.strip().layoutAttributesForItem(at: IndexPath(item: 200, section: 0))).frame
        try await app.scrollStrip(to: cell.minX - 333)
        let inView = try app.photosInView().range
        let photo = app.itemIDs[active == .inView ? 201 : inView.lowerBound]
        try #require(inView.contains(try app.index(of: photo)))
        let stripPhoto = active == .inView ? photo : try app.photoInTheMiddleOfTheStrip()
        let (height, stripPlace) = (try app.height(of: photo), try app.stripPlace(of: stripPhoto))

        // Several in a row, as while the folder is being indexed.
        for round in 1...2 {
            try await app.refresh { itemIDs in
                if added < 0 {
                    itemIDs.removeFirst(-added)
                } else {
                    itemIDs.insert(contentsOf: (0..<added).map { Int64(round * 20_000 + $0) }, at: 5)
                }
            }
            #expect(abs(try app.height(of: photo) - height) < 1, "round \(round)")
            #expect(abs(try app.stripPlace(of: stripPhoto) - stripPlace) < 1, "round \(round)")
        }
    }

    /// New photos between the topmost one and mine can't leave both in place.
    @Test func myActivePhotoKeepsItsPlaceBeforeOthers() async throws {
        let app = try await openApp()
        defer { app.close() }
        await app.resize(to: NSSize(width: 960, height: 900))
        try app.scrollGrid(to: 5_000)
        await app.settle()
        let inView = try app.photosInView().range
        let photo = app.itemIDs[inView.upperBound]
        app.model.selectItem(photo)
        await app.settle()
        try app.scrollGrid(to: 5_000)
        await app.settle()
        let height = try app.height(of: photo)
        try await app.refresh { $0.insert(contentsOf: 20_000..<20_020, at: inView.lowerBound + 1) }
        #expect(abs(try app.height(of: photo) - height) < 1)
    }

    /// Another size of the filmstrip would show all of it.
    @Test func aPhotoThatIsCutOffStaysSo() async throws {
        let app = try await openApp()
        defer { app.close() }
        let photo = app.itemIDs[200]
        app.model.selectItem(photo)
        await app.settle()
        let cell = try #require(app.strip().layoutAttributesForItem(at: IndexPath(item: 200, section: 0))).frame
        try await app.scrollStrip(to: cell.minX + 30)
        let place = try app.stripPlace(of: photo)
        try await app.refresh { $0.insert(contentsOf: 20_000..<20_005, at: 0) }
        #expect(abs(try app.stripPlace(of: photo) - place) < 1)
    }

    /// The first photo in view is gone, so the next one that is left keeps its height.
    @Test func thePhotosThatAreLeftKeepTheirPlace() async throws {
        let app = try await openApp()
        defer { app.close() }
        try app.scrollGrid(to: 5_000)
        try await app.scrollStrip(to: 9_000)
        let first = try app.photosInView().range.lowerBound
        let (gone, left) = (app.itemIDs[first], app.itemIDs[first + 1])
        let middle = try app.photoInTheMiddleOfTheStrip()
        let beside = app.itemIDs[try app.index(of: middle) + 1]
        let (height, place) = (try app.height(of: left), try app.stripPlace(of: beside))
        let pitch = try app.stripPlace(of: beside) - app.stripPlace(of: middle)
        try await app.refresh { itemIDs in
            itemIDs.removeAll { $0 == gone || $0 == middle }
            itemIDs.insert(contentsOf: 20_000..<20_100, at: 0)
        }
        #expect(abs(try app.height(of: left) - height) < 1)
        // One of the two beside the one that is gone keeps its place.
        #expect(abs(try app.stripPlace(of: beside) - place) <= pitch + 1)
    }

    /// New photos between those that are left can't leave all of them in place.
    @Test func theFirstPhotoThatIsLeftKeepsItsPlaceBeforeOthers() async throws {
        let app = try await openApp()
        defer { app.close() }
        try app.scrollGrid(to: 5_000)
        await app.settle()
        let first = try app.photosInView().range.lowerBound
        let (gone, left) = (app.itemIDs[first...first + 1], app.itemIDs[first + 2])
        let height = try app.height(of: left)
        try await app.refresh { itemIDs in
            itemIDs.insert(contentsOf: 20_000..<20_020, at: first + 3)
            itemIDs.removeAll(where: gone.contains)
        }
        #expect(abs(try app.height(of: left) - height) < 1)
    }

    /// The user has asked for the photos of subfolders and waits for them.
    @Test func veryManyPhotosOfSubfoldersDoNotMoveMine() async throws {
        let app = try await openApp()
        defer { app.close() }
        try app.scrollGrid(to: 5_000)
        await app.settle()
        let photo = app.itemIDs[try app.photosInView().range.lowerBound]
        let height = try app.height(of: photo)
        app.model.sortRevision += 1
        try await app.refresh { $0.insert(contentsOf: 20_000..<120_401, at: 0) }
        #expect(abs(try app.height(of: photo) - height) < 1)
    }

    /// Looking for a photo any farther would keep the main thread busy.
    @Test(arguments: ActivePhoto.allCases)
    func veryManyNewPhotosAtOnceCanMoveMine(active: ActivePhoto) async throws {
        let app = try await openApp()
        defer { app.close() }
        if active != .none {
            app.model.selectItem(app.itemIDs[active == .inView ? 201 : 390])
            await app.settle()
        }
        let row = try #require(app.grid().layoutAttributesForItem(at: IndexPath(item: 201, section: 0))).frame
        try app.scrollGrid(to: row.minY - 70)
        try await app.scrollStrip(to: 200 * 92 - 333)
        let (height, offsets) = (try app.height(of: app.itemIDs[201]), try app.offsets())
        let photo = app.itemIDs[201]
        try await app.refresh { $0.insert(contentsOf: 20_000..<120_401, at: 0) }
        if active == .inView {
            #expect(abs(try app.height(of: photo) - height) < 1)
        } else {
            #expect(try app.offsets() == offsets)
        }
    }

    /// - Parameter isGone: Otherwise the item stands for another photo now.
    @Test(arguments: [true, false], [false, true])
    func anotherActivePhotoAfterARefreshDoesNotScroll(isGone: Bool, isLoupe: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        let (active, other) = (app.itemIDs[200], app.itemIDs[20])
        app.model.selection = MediaSelection([active, other], activeID: active)
        await app.settle()
        if isLoupe {
            app.model.openLoupe()
            await app.settle()
        }
        // In the same row, before the photo that is gone.
        let left = app.itemIDs[199]
        let height = isLoupe ? 0 : try app.height(of: left)
        let place = try app.stripPlace(of: left)
        if isGone {
            try await app.refresh { $0.removeAll { $0 == active } }
        } else {
            app.model.deselectItems([active])
            await app.settle()
        }
        try #require(app.model.selectedItemID == other)
        let strip = try app.strip()
        let frame = try app.cellFrame(ofItem: app.index(of: other), in: strip)
        #expect(strip.convert(strip.visibleRect, to: nil).contains(frame) == isLoupe)
        if !isLoupe {
            #expect(abs(try app.height(of: left) - height) < 1)
            #expect(abs(try app.stripPlace(of: left) - place) <= 93)
        }

        // What the user selects is shown as always, also if it is the same photo.
        if !isLoupe {
            try #require(try !app.showsWholeCell(ofItem: 20))
            app.model.selectItem(app.itemIDs[300])
            await app.settle()
            app.model.selectItem(other)
            await app.settle()
            #expect(try app.showsWholeCell(ofItem: 20))
        }
    }

    // MARK: - With a filter

    /// - Parameter isGone: Whether the first photo in view isn't found anymore.
    @Test(arguments: ActivePhoto.allCases, [false, true].flatMap { [($0, NSScroller.Style.overlay), ($0, .legacy)] })
    func aRefreshKeepsThePhotosInPlaceWhileAFilterHidesOthers(
        active: ActivePhoto, step: (isGone: Bool, scrollBars: NSScroller.Style)
    ) async throws {
        let (isGone, scrollBars) = step
        let app = try await openApp(size: sizeWithFilmstrip(scrollBars), scrollBars: scrollBars)
        defer { app.close() }
        try await app.hideEveryThird()
        if active != .none {
            app.model.selectItem(app.itemIDs[active == .inView ? 151 : 250])
            await app.settle()
        }
        let row = try #require(app.grid().layoutAttributesForItem(at: IndexPath(item: 151, section: 0))).frame
        try app.scrollGrid(to: row.minY - 70)
        try await app.scrollStrip(to: 149 * 92 - 333)
        let inView = try app.photosInView().range
        let first = app.itemIDs[inView.lowerBound]
        let photo = active == .inView ? app.itemIDs[151] : app.itemIDs[inView.lowerBound + (isGone ? 1 : 0)]
        try #require(photo != first || !isGone)
        let stripPhoto = active == .inView ? photo : try app.photoInTheMiddleOfTheStrip()
        let (height, stripPlace) = (try app.height(of: photo), try app.stripPlace(of: stripPhoto))
        try await app.refreshWithFilter { itemIDs in
            itemIDs.removeAll { isGone && $0 == first }
            itemIDs.insert(contentsOf: 20_000..<20_104, at: 0)
        }
        try #require(app.itemIDs.contains(20_000) && app.itemIDs.contains(first) != isGone)
        #expect(abs(try app.height(of: photo) - height) < 1)
        #expect(abs(try app.stripPlace(of: stripPhoto) - stripPlace) < 1)
    }

    @Test(arguments: PreferredScrollBars.all)
    func anotherActivePhotoAfterARefreshDoesNotScrollWhileAFilterHidesOthers(scrollBars: NSScroller.Style) async throws {
        let app = try await openApp(size: sizeWithFilmstrip(scrollBars), scrollBars: scrollBars)
        defer { app.close() }
        try await app.hideEveryThird()
        let (active, other, left) = (app.itemIDs[200], app.itemIDs[20], app.itemIDs[199])
        app.model.selection = MediaSelection([active, other], activeID: active)
        await app.settle()
        let (height, place) = (try app.height(of: left), try app.stripPlace(of: left))
        try await app.refreshWithFilter { $0.removeAll { $0 == active } }
        try #require(app.model.selectedItemID == other)
        #expect(abs(try app.height(of: left) - height) < 1)
        #expect(abs(try app.stripPlace(of: left) - place) <= 93)
    }

    /// Update after undoing a label: all photos in view disappear, and others before them.
    @Test func theNextPhotosTakeThePlaceOfThoseThatDisappear() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.window.openFarAway()
        try await app.hideEveryThird()
        try app.scrollGrid(to: 5_000)
        await app.settle()
        let inView = try app.photosInView().range
        let height = try app.height(of: app.itemIDs[inView.lowerBound])
        let next = app.itemIDs[inView.upperBound + 10]
        try await app.hideEveryThird(besides: Set(app.itemIDs[20..<inView.upperBound + 10]))
        await app.model.updateFilteredPhotos()
        await app.settle()
        try #require(app.itemIDs[20] == next)
        #expect(abs(try app.height(of: next) - height) < 1)
        try app.expectCellsInView()
    }

    /// The user gave the active photo a label, but has scrolled away from it and chooses Update.
    @Test func thePhotoAfterOneThatDisappearsComesIntoView() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.hideEveryThird()
        let (photo, next) = (app.itemIDs[20], app.itemIDs[21])
        app.model.selectItem(photo)
        await app.settle()
        try app.scrollGrid(to: 5_000)
        await app.settle()
        try #require(try !app.showsWholeCell(ofItem: 20))
        try await app.hideEveryThird(besides: [photo])
        await app.model.updateFilteredPhotos()
        await app.settle()
        try #require(app.itemIDs[20] == next && app.model.selectedItemID == next)
        #expect(try app.showsWholeCell(ofItem: 20))
    }

    /// The active photo disappears, and the next one becomes active. The user is elsewhere.
    @Test func whereIScrollWhileThePhotosAreFoundStays() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.hideEveryThird()
        try app.scrollGrid(to: 5_000)
        await app.settle()
        let seen = app.itemIDs[try app.photosInView().range.lowerBound]
        let height = try app.height(of: seen)
        let photo = app.itemIDs[20]
        app.model.selectItem(photo)
        await app.settle()
        app.model.filtering.whilePlacing = { [model = app.model] in
            model.filtering.whilePlacing = nil
            try? app.scrollGrid(to: 5_000)
        }
        try await app.hideEveryThird(besides: [photo])
        // As after a label, which changes what the same filter finds.
        await app.model.updateFilteredPhotos()
        await app.settle()
        try #require(!app.itemIDs.contains(photo) && app.model.selectedItemID == app.itemIDs[20])
        #expect(abs(try app.height(of: seen) - height) < 1)
    }

    // MARK: - At the start

    /// - Parameter added: How many photos come first now, or how many of the first ones go.
    @Test(arguments: ActivePhoto.allCases, [-3, 3, 150])
    func atTheStartThePhotosStayToo(active: ActivePhoto, added: Int) async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.goToStart(active: active, outOfView: 390)
        try await app.expectSamePlace(active: active, added: added) {
            try await app.refresh { $0.change(first: added) }
        }
    }

    @Test(arguments: ActivePhoto.allCases, [-3, 3, 150])
    func atTheStartThePhotosStayTooWhileAFilterHidesOthers(active: ActivePhoto, added: Int) async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.hideEveryThird()
        try await app.goToStart(active: active, outOfView: 250)
        try await app.expectSamePlace(active: active, added: added) {
            try await app.refreshWithFilter { $0.change(first: added) }
        }
    }

    /// I asked for them, so I see those that come first.
    ///
    /// - Parameter added: How many photos of subfolders come first now, or go.
    @Test(arguments: ActivePhoto.allCases, [-3, 3, 150])
    func atTheStartTheSwitchForSubfoldersStaysThere(active: ActivePhoto, added: Int) async throws {
        for hasFilter in [false, true] {
            let app = try await openApp()
            defer { app.close() }
            if hasFilter { try await app.hideEveryThird() }
            try await app.goToStart(active: active, outOfView: 250)
            let offsets = try app.offsets()
            try await app.turnTheSwitch { $0.change(first: added) }
            #expect(try app.offsets() == offsets, "with a filter: \(hasFilter)")
            #expect(try app.showsWholeCell(ofItem: 0))
            #expect(app.model.newPhotosAbove == 0)
        }
    }

    /// The same if a message or the filter row has come since and covers a part of the first row.
    @Test func atTheStartTheSwitchForSubfoldersStaysThereBelowTheFilterRow() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.goToStart(active: .none, outOfView: 390)
        app.model.filtering.showsBar = true
        await app.settle()
        let offsets = try app.offsets()
        try await app.turnTheSwitch { $0.change(first: 50) }
        #expect(try app.offsets() == offsets)
    }

    /// Everywhere else the photo keeps its place, also shortly after the start, and in Loupe view
    /// the filmstrip still shows my photo.
    @Test func besideTheStartTheSwitchForSubfoldersMovesNoPhoto() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.goToStart(active: .inView, outOfView: 390)
        try await app.scrollGrid(by: 4)
        try await app.scrollStrip(to: 4)
        let photo = app.itemIDs[3]
        let (height, place) = (try app.height(of: photo), try app.stripPlace(of: photo))
        try await app.turnTheSwitch { $0.change(first: 50) }
        #expect(abs(try app.height(of: photo) - height) < 1)
        #expect(abs(try app.stripPlace(of: photo) - place) < 1)

        let first = app.itemIDs[0]
        app.model.selectItem(first)
        try await app.scrollStrip(to: 0)
        app.model.openLoupe()
        await app.settle()
        let placeInLoupe = try app.stripPlace(of: first)
        try await app.turnTheSwitch { $0.insert(contentsOf: 30_000..<30_050, at: 0) }
        #expect(abs(try app.stripPlace(of: first) - placeInLoupe) < 1)
    }

    /// Whether another selected photo becomes the active one or none does.
    @Test(arguments: [false, true])
    func atTheStartTheOthersStayWhenMyActiveOneIsGone(isAnotherSelected: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        let (active, first) = (app.itemIDs[3], app.itemIDs[0])
        try await app.goToStart(active: .inView, outOfView: 390)
        if isAnotherSelected {
            app.model.selection = MediaSelection([active, app.itemIDs[390]], activeID: active)
            await app.settle()
        }
        let height = try app.height(of: first)
        try await app.refresh { itemIDs in
            itemIDs.removeAll { $0 == active }
            itemIDs.change(first: 50)
        }
        try #require(app.model.selectedItemID != active)
        #expect(abs(try app.height(of: first) - height) < 1)
    }
}

private extension [Int64] {
    /// Puts so many new photos before the others, or removes so many of the first ones.
    mutating func change(first count: Int) {
        if count < 0 {
            removeFirst(-count)
        } else {
            insert(contentsOf: (0..<count).map { 20_000 + Int64($0) }, at: 0)
        }
    }
}

@MainActor
private extension HostedApp {
    /// Scrolls both views to their start. The active photo in view is the fourth, which none
    /// of the changes removes.
    func goToStart(active: ActivePhoto, outOfView: Int) async throws {
        // With room for more than one row.
        await resize(to: NSSize(width: 960, height: 900))
        if active != .none {
            model.selectItem(itemIDs[active == .inView ? 3 : outOfView])
            await settle()
        }
        try await scrollGrid(toEnd: false)
        try await scrollStrip(to: 0)
        try #require(try showsWholeCell(ofItem: 0) && photosInView().range.contains(3))
    }

    /// Expects the active photo to stay where it is, or else the topmost one that is left in the
    /// grid and the one in the middle of the filmstrip.
    func expectSamePlace(active: ActivePhoto, added: Int, after refresh: () async throws -> Void) async throws {
        let photo = itemIDs[active == .inView ? 3 : 0]
        let stripPhoto = active == .inView ? photo : try photoInTheMiddleOfTheStrip()
        let (height, place, offsets) = (try height(of: photo), try stripPlace(of: stripPhoto), try offsets())
        let first = itemIDs[0]
        try await refresh()
        try #require(itemIDs[0] != first)
        if added > 0 {
            #expect(abs(try self.height(of: photo) - height) < 1)
            #expect(abs(try stripPlace(of: stripPhoto) - place) < 1)
        } else {
            // Nothing is left before them that could fill the space.
            #expect(try self.offsets() == offsets)
        }
        // Each view has noted the photo that is there now, and another width returns to it.
        let strip = try strip()
        let inStrip = strip.collectionViewLayout?.layoutAttributesForElements(in: strip.visibleRect) ?? []
        let halfInStrip = inStrip.filter { $0.frame.midX > strip.visibleRect.minX }.compactMap { $0.indexPath?.item }
        let firstInStrip = try #require(halfInStrip.min())
        let topmost = itemIDs[try photosInView().range.lowerBound]
        #expect(model.browserScrollAnchors[.grid]?.itemID == topmost)
        #expect(model.browserScrollAnchors[.filmstrip]?.itemID == itemIDs[firstInStrip])
        let topmostHeight = try self.height(of: topmost)
        for width in [1_200, 960] as [CGFloat] {
            await resize(to: NSSize(width: width, height: 900))
            #expect(try showsWholeCell(ofItem: index(of: topmost)), "width \(width)")
        }
        #expect(abs(try self.height(of: topmost) - topmostHeight) < 1)
    }
}
#endif
