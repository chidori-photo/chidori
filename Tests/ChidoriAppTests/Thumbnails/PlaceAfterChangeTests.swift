// Covers where the photos are after a change, without a view: the scenarios about it in
// features/browsing/folder-refresh.feature, sort-order.feature, subfolders.feature,
// filter-bar.feature, loupe-view.feature and features/thumbnails/filmstrip.feature.
import Testing
import ChidoriDomain
@testable import ChidoriApp

private typealias Place = PlaceAfterChange.Place

/// Works out where the photos are as a view would, with simple numbers: every cell is 100
/// points long, and the view 450. Photo 1 is the first one, with the index 0.
private struct PretendView {
    static let cell = 100.0
    static let length = 450.0

    let layout: ThumbnailGridViewLayout
    /// Photos beside each other in the grid.
    var columns = 1
    var order: [Int64]
    var activeID: Int64?
    /// How far the view is scrolled.
    var origin = 0.0
    var notedIndex: Int?
    var isLoupeOpen = false
    var isReturning = false

    /// From the start of the view, as `PlaceAfterChange.Before.Photo` has it.
    func distance(ofItem index: Int) -> Double {
        let start = Double(index / columns) * Self.cell - origin
        return layout == .grid ? start : start + Self.cell / 2
    }

    func distance(of itemID: Int64) -> Double? {
        order.firstIndex(of: itemID).map(distance)
    }

    var photosInView: [PlaceAfterChange.Before.Photo] {
        order.indices.compactMap { index in
            let distance = distance(ofItem: index)
            let middle = layout == .grid ? distance + Self.cell / 2 : distance
            return (0...Self.length).contains(middle)
                ? .init(itemID: order[index], index: index, distance: distance) : nil
        }
    }

    func place(
        after change: PlaceChange, order newOrder: [Int64]? = nil, activeID newActiveID: Int64?? = nil
    ) -> Place {
        let (now, active) = (newOrder ?? order, newActiveID ?? activeID)
        return PlaceAfterChange.place(
            after: change,
            from: PlaceAfterChange.Before(
                // A set has no order either.
                layout: layout, order: order, activeID: activeID, photos: photosInView.reversed(),
                middle: Self.length / 2, isAtStart: origin <= 0, notedIndex: notedIndex),
            to: PlaceAfterChange.Now(
                order: now, activeID: active, activeIndex: active.flatMap(now.firstIndex),
                isLoupeOpen: isLoupeOpen, isReturning: isReturning))
    }

    /// The view after a change of its photos, scrolled to where they are kept.
    func scrolled(to place: Place, order: [Int64]) -> PretendView {
        var view = self
        view.order = order
        if case let .keep(index, distance) = place {
            view.origin += view.distance(ofItem: index) - distance
        }
        return view
    }
}

private let hundred = Array(Int64(1)...100)
private let both: [ThumbnailGridViewLayout] = [.grid, .filmstrip]

/// Scrolled to photo 21. The grid shows 21 to 24, and to 25 half. The filmstrip has photo 23
/// in the middle.
private func scrolledView(_ layout: ThumbnailGridViewLayout, activeID: Int64? = nil) -> PretendView {
    PretendView(layout: layout, order: hundred, activeID: activeID, origin: 2_000)
}

// MARK: - A refresh, and photos of subfolders

private let refresh = PlaceChange(photos: .refresh)
private let subfolders = PlaceChange(photos: .subfolders)

@Test(arguments: both, [refresh, subfolders])
func theActivePhotoStaysIfItIsInView(layout: ThumbnailGridViewLayout, change: PlaceChange) {
    let view = scrolledView(layout, activeID: 24)
    let place = view.place(after: change, order: [200, 201] + hundred)
    #expect(place == .keep(25, distance: layout == .grid ? 300 : 350))
}

@Test(arguments: [nil, 80] as [Int64?])
func elseTheTopmostPhotoStaysOrTheOneInTheMiddle(activeID: Int64?) {
    let new = [200, 201] + hundred
    #expect(scrolledView(.grid, activeID: activeID).place(after: refresh, order: new) == .keep(22, distance: 0))
    #expect(scrolledView(.filmstrip, activeID: activeID).place(after: refresh, order: new)
        == .keep(24, distance: 250))
}

@Test func theNextPhotoStandsInForOneThatIsGone() {
    #expect(scrolledView(.grid, activeID: 23).place(after: refresh, order: hundred.filter { $0 != 23 })
        == .keep(20, distance: 0), "the topmost")
    #expect(scrolledView(.grid).place(after: refresh, order: hundred.filter { $0 != 21 && $0 != 22 })
        == .keep(20, distance: 200), "the topmost that is left")
    #expect(scrolledView(.filmstrip).place(after: refresh, order: hundred.filter { $0 != 23 && $0 != 22 })
        == .keep(21, distance: 350), "the nearest to the middle that is left")
}

/// Another photo can be active after it, because the one before is gone.
@Test(arguments: both)
func aRefreshDoesNotGoToAPhotoThatIDidNotChoose(layout: ThumbnailGridViewLayout) {
    var view = scrolledView(layout, activeID: 23)
    let change = PlaceChange(photos: .refresh, activePhoto: .app)
    let new = hundred.filter { $0 != 23 }
    #expect(view.place(after: change, order: new, activeID: 90)
        == (layout == .grid ? .keep(20, distance: 0) : .keep(21, distance: 150)))
    // Loupe view shows it then.
    view.isLoupeOpen = true
    #expect((view.place(after: change, order: new, activeID: 90) == .show(88)) == (layout == .filmstrip))
}

@Test(arguments: both)
func aRefreshLooksOnlyNearby(layout: ThumbnailGridViewLayout) {
    let near = (0..<Int64(PlaceAfterChange.searchDistance)).map { 1_000 + $0 }
    let far = near + [500]
    let view = scrolledView(layout)
    let kept = layout == .grid ? 20 : 22
    let distance = layout == .grid ? 0.0 : 250
    #expect(view.place(after: refresh, order: near + hundred) == .keep(near.count + kept, distance: distance))
    #expect(view.place(after: refresh, order: far + hundred) != .keep(far.count + kept, distance: distance))
    // The others in view have the same limit.
    let gone = Set([Int64(21), 23])
    #expect(view.place(after: refresh, order: far + [501, 502, 503, 504, 505] + hundred.filter { !gone.contains($0) })
        == .stay)
    // The user waits for the photos of subfolders.
    #expect(view.place(after: subfolders, order: far + hundred) == .keep(far.count + kept, distance: distance))
    // The view knows where the active photo is anyway.
    let active = scrolledView(layout, activeID: 21)
    #expect(active.place(after: refresh, order: far + hundred)
        == .keep(far.count + 20, distance: layout == .grid ? 0 : 50))
}

@Test func withoutSubfoldersTheNearestPhotoTakesThePlace() {
    let after = hundred.filter { $0 <= 10 || $0 > 40 }
    // In the grid it is the topmost one's place, also if another photo was active.
    #expect(scrolledView(.grid, activeID: 23).place(after: subfolders, order: after, activeID: .some(nil))
        == .keep(10, distance: 0))
    #expect(scrolledView(.filmstrip).place(after: subfolders, order: after) == .keep(10, distance: 250))
    let before = hundred.filter { $0 <= 10 }
    #expect(scrolledView(.grid).place(after: subfolders, order: before) == .keep(9, distance: 0))
    #expect(scrolledView(.filmstrip, activeID: 24).place(after: subfolders, order: before, activeID: .some(nil))
        == .keep(9, distance: 350))
    #expect(scrolledView(.grid).place(after: subfolders, order: []) == .stay)
    #expect(scrolledView(.grid).place(after: refresh, order: after) == .stay, "a refresh looks for none")
}

@Test(arguments: both)
func atTheStartARefreshKeepsThePhotosToo(layout: ThumbnailGridViewLayout) {
    let new = [200, 201] + hundred
    func place(activeID: Int64?, now: Int64?) -> Place {
        PretendView(layout: layout, order: hundred, activeID: activeID)
            .place(after: refresh, order: new, activeID: now)
    }
    let kept = layout == .grid ? Place.keep(2, distance: 0) : .keep(4, distance: 250)
    #expect(place(activeID: nil, now: nil) == kept)
    #expect(place(activeID: 80, now: 80) == kept)
    #expect(place(activeID: 2, now: 2) == .keep(3, distance: layout == .grid ? 100 : 150))
}

/// The user has asked for them, and sees those that come first.
@Test(arguments: both, [nil, 2] as [Int64?])
func atTheStartTheSwitchForSubfoldersStaysThere(layout: ThumbnailGridViewLayout, activeID: Int64?) {
    var view = PretendView(layout: layout, order: hundred, activeID: activeID)
    let new = [200, 201] + hundred
    #expect(view.place(after: subfolders, order: new) == .stay)
    // Loupe view still shows the large photo, and the filmstrip is about that one.
    view.isLoupeOpen = true
    #expect(view.place(after: subfolders, order: new) != .stay)
    view.isLoupeOpen = false
    view.origin = 1
    #expect(view.place(after: subfolders, order: new) != .stay)
}

// MARK: - Update Photos

private let update = PlaceChange(photos: .update)

@Test(arguments: both, [false, true])
func anUpdateKeepsTheActivePhotoOrGivesItsPlaceToTheNextOne(layout: ThumbnailGridViewLayout, isLoupeOpen: Bool) {
    var view = scrolledView(layout, activeID: 24)
    view.isLoupeOpen = isLoupeOpen
    let distance = layout == .grid ? 300.0 : 350
    // 21 is the first one in view.
    #expect(view.place(after: update, order: hundred.filter { !(10...23).contains($0) })
        == .keep(9, distance: distance))
    #expect(view.place(
        after: PlaceChange(photos: .update, activePhoto: .app),
        order: hundred.filter { !(10...24).contains($0) }, activeID: 25) == .keep(9, distance: distance))
}

@Test(arguments: both)
func anUpdateIsLikeARefreshIfTheActivePhotoIsNotInView(layout: ThumbnailGridViewLayout) {
    let new = hundred.filter { !(10...21).contains($0) }
    for activeID in [nil, 80] as [Int64?] {
        let view = scrolledView(layout, activeID: activeID)
        #expect(view.place(after: update, order: new) == view.place(after: refresh, order: new))
        #expect(view.place(after: update, order: new) != .stay)
    }
}

/// The user chose it while the update was on its way.
@Test(arguments: both)
func afterAnUpdateAPhotoThatIChoseComesIntoView(layout: ThumbnailGridViewLayout) {
    let change = PlaceChange(photos: .update, activePhoto: .user)
    #expect(scrolledView(layout, activeID: 24).place(after: change, activeID: 90) == .show(89))
}

@Test func onlyWhatAnUpdateNotedGivesWayToTheActivePhoto() {
    #expect(ReturnCause.allCases.filter(\.givesWayToActivePhoto) == [.activePhotoHidden, .notedPhotoHidden])
}

// MARK: - What the user does

@Test(arguments: both, [0, 2_000.0])
func anotherOrderGoesToTheActivePhotoOrStaysAsFarDown(layout: ThumbnailGridViewLayout, origin: Double) {
    var view = scrolledView(layout)
    view.origin = origin
    let order = PlaceChange(photos: .order)
    #expect(view.place(after: order, order: hundred.reversed()) == .stay)
    view.activeID = 21
    #expect(view.place(after: order, order: hundred.reversed()) == .show(79))
}

@Test(arguments: both)
func aNewViewGoesToTheActivePhotoOrStartsAtTheStart(layout: ThumbnailGridViewLayout) {
    var view = PretendView(layout: layout, order: [])
    // Also if the user didn't choose that photo.
    let opened = PlaceChange(photos: .newView, isAnotherSize: true, activePhoto: .app)
    #expect(view.place(after: opened, order: hundred) == .stay)
    #expect(view.place(after: opened, order: hundred, activeID: 60) == .show(59))
    view.isReturning = true
    #expect(view.place(after: opened, order: hundred, activeID: 60) == .stay, "its noted place comes")
}

@Test(arguments: both, [nil, .refresh, .subfolders] as [PhotosCause?])
func aPhotoTheUserChoosesComesIntoView(layout: ThumbnailGridViewLayout, photos: PhotosCause?) {
    let change = PlaceChange(photos: photos, activePhoto: .user)
    let view = scrolledView(layout, activeID: 23)
    #expect(view.place(after: change, activeID: 90) == .show(89))
    #expect(view.place(after: change, activeID: 24) == .show(23), "also if it is in view")
    let unselected = view.place(after: change, activeID: .some(nil))
    #expect(unselected == (photos == nil ? .stay : .keep(22, distance: layout == .grid ? 200 : 250)))
}

@Test(arguments: both, [false, true])
func onlyTheFilmstripOfLoupeViewGoesToAPhotoTheAppChose(layout: ThumbnailGridViewLayout, isLoupeOpen: Bool) {
    var view = scrolledView(layout, activeID: 23)
    view.isLoupeOpen = isLoupeOpen
    #expect(view.place(after: PlaceChange(activePhoto: .app), activeID: 90)
        == (layout == .filmstrip && isLoupeOpen ? .show(89) : .stay))
}

@Test func withoutAChangeNothingMoves() {
    for layout in both {
        #expect(scrolledView(layout, activeID: 90).place(after: PlaceChange()) == .stay)
    }
}

// MARK: - Another size

@Test func inAnotherSizeTheGridGoesByItsNoteAndTheFilmstripByWhatIsInView() {
    let resized = PlaceChange(isAnotherSize: true)
    var grid = scrolledView(.grid, activeID: 23)
    #expect(grid.place(after: resized) == .stay, "nothing is noted")
    grid.notedIndex = 17
    #expect(grid.place(after: resized) == .noted(17))
    grid.isReturning = true
    #expect(grid.place(after: resized) == .stay)
    #expect(scrolledView(.filmstrip, activeID: 24).place(after: resized) == .keep(23, distance: 350))
    #expect(scrolledView(.filmstrip, activeID: 90).place(after: resized) == .keep(22, distance: 250))
    #expect(PretendView(layout: .filmstrip, order: hundred).place(after: resized) == .keep(2, distance: 250))
}

@Test func inAnotherSizeAndOrderOnlyTheFilmstripKeepsAPhoto() {
    let change = PlaceChange(photos: .order, isAnotherSize: true)
    #expect(scrolledView(.filmstrip).place(after: change, order: hundred.reversed()) == .keep(77, distance: 250))
    #expect(scrolledView(.grid).place(after: change, order: hundred.reversed()) == .stay)
}

// MARK: - Returning to a noted place

@Test(arguments: ReturnCause.allCases, [nil, 4] as [Int?])
func aViewReturnsToItsNotedPhoto(cause: ReturnCause, activeIndex: Int?) {
    let now = PlaceAfterChange.Now(
        order: hundred, activeID: activeIndex.map { Int64($0) + 1 }, activeIndex: activeIndex, isReturning: true)
    #expect(PlaceAfterChange.place(returningTo: 30, because: cause, in: now) == .noted(29))
    let goesOn = [.launch, .loupe, .filter, .activePhotoHidden].contains(cause)
    #expect(cause.showsActivePhoto == goesOn)
    #expect(PlaceAfterChange.place(returningTo: 500, because: cause, in: now)
        == (goesOn ? activeIndex.map(Place.show) ?? .stay : .stay), "the noted photo is gone")
}

/// The place that a filter found comes right after this. If its photo is gone by then, the
/// filmstrip has at least kept what was in view.
@Test func beforeItReturnsOnlyTheFilmstripKeepsAPhoto() {
    for (layout, place) in [(ThumbnailGridViewLayout.grid, Place.stay), (.filmstrip, .keep(24, distance: 250))] {
        var view = scrolledView(layout, activeID: 90)
        view.isReturning = true
        #expect(view.place(after: PlaceChange(photos: .refresh, activePhoto: .user), order: [200, 201] + hundred)
            == place)
    }
}

// MARK: - Random changes

/// Whatever the changes are, a photo that was in view and is still there doesn't move, and
/// that is the active one if it can be.
@Test func afterRandomChangesAPhotoInViewIsWhereItWas() throws {
    var random = SplitMix64(seed: 534)
    var kept = 0
    for step in 0..<3_000 {
        let layout = both.randomElement(using: &random) ?? .grid
        var view = PretendView(
            layout: layout, columns: layout == .grid ? .random(in: 1...6, using: &random) : 1,
            order: hundred.shuffled(using: &random))
        // Whole numbers, so that nothing is rounded. Every fifth view is at its start.
        view.origin = step.isMultiple(of: 5) ? 0 : Double(Int.random(in: 1...1_500, using: &random))
        view.activeID = Bool.random(using: &random) ? hundred.randomElement(using: &random) : nil
        let share = Double.random(in: 0...1, using: &random)
        var order = view.order.filter { _ in Double.random(in: 0...1, using: &random) < share }
        for photo in 0..<Int64.random(in: 0...60, using: &random) {
            order.insert(1_000 + photo, at: .random(in: 0...order.count, using: &random))
        }
        let left = view.photosInView.filter { order.contains($0.itemID) }
        let active = view.activeID.flatMap { order.contains($0) ? $0 : nil }
        let change = PlaceChange(
            photos: Bool.random(using: &random) ? .refresh : .subfolders,
            activePhoto: active == view.activeID ? nil : .app)
        let place = view.place(after: change, order: order, activeID: .some(active))
        if change.photos == .subfolders, view.origin == 0 {
            #expect(place == .stay, "step \(step)")
            continue
        }
        guard !left.isEmpty else {
            #expect(place == .stay || change.photos == .subfolders, "step \(step)")
            continue
        }
        kept += 1
        let after = view.scrolled(to: place, order: order)
        let still = left.filter { after.distance(of: $0.itemID) == $0.distance }
        #expect(!still.isEmpty, "step \(step)")
        if let active, left.contains(where: { $0.itemID == active }) {
            #expect(still.contains { $0.itemID == active }, "step \(step)")
        }
    }
    try #require(kept > 1_000)
}

/// If only photos before and after the view come and go, everything in view stays.
@Test func afterRandomChangesOutOfViewNothingInViewMoves() throws {
    var random = SplitMix64(seed: 138)
    for step in 0..<2_000 {
        let layout = both.randomElement(using: &random) ?? .grid
        var view = PretendView(layout: layout, order: hundred)
        view.origin = Double(Int.random(in: 100...9_000, using: &random))
        view.activeID = Bool.random(using: &random) ? hundred.randomElement(using: &random) : nil
        let inView = view.photosInView
        let (first, last) = (try #require(inView.first).index, try #require(inView.last).index)
        func changed(_ photos: ArraySlice<Int64>, from new: Int64) -> [Int64] {
            var photos = photos.filter { _ in Bool.random(using: &random) }
            for photo in 0..<Int64.random(in: 0...60, using: &random) {
                photos.insert(new + photo, at: .random(in: 0...photos.count, using: &random))
            }
            return photos
        }
        let order = changed(hundred[..<first], from: 1_000) + hundred[first...last]
            + changed(hundred[(last + 1)...], from: 2_000)
        let active = view.activeID.flatMap { order.contains($0) ? $0 : nil }
        let change = PlaceChange(photos: .refresh, activePhoto: active == view.activeID ? nil : .app)
        let after = view.scrolled(
            to: view.place(after: change, order: order, activeID: .some(active)), order: order)
        for photo in inView {
            #expect(after.distance(of: photo.itemID) == photo.distance, "step \(step)")
        }
    }
}

// MARK: - The causes

@Test func aViewLearnsTheStrongestCauseSinceItsLastUpdate() {
    var changes = PlaceChanges()
    #expect(changes.photosCause(since: 0) == .refresh)
    changes.expectPhotos(because: .order)
    changes.expectPhotos(because: .subfolders)
    #expect(changes.nextCause == .order)
    #expect(changes.photosCause(since: 0) == .refresh, "the photos aren't there yet")
    changes.notePhotos()
    let seen = changes.count
    changes.notePhotos()
    #expect(changes.photosCause(since: 0) == .order, "a refresh came after it")
    #expect(changes.photosCause(since: seen) == .refresh, "the other view has shown the order")
    changes.expectPhotos(because: .update)
    changes.notePhotos()
    changes.notePhotos()
    #expect(changes.photosCause(since: seen) == .update)
    changes.expectPhotos(because: .subfolders)
    changes.notePhotos()
    #expect(changes.photosCause(since: seen) == .subfolders)
    #expect(changes.photosCause(since: 0) == .order)
}

@Test func whoeverChoseTheActivePhotoLastCounts() {
    var changes = PlaceChanges()
    #expect(changes.activePhotoCause(since: 0) == .user)
    changes.noteActivePhoto(by: .app)
    #expect(changes.activePhotoCause(since: 0) == .app)
    #expect(changes.activePhotoCause(since: changes.count) == .user, "it was shown already")
    changes.notePhotos()
    #expect(changes.activePhotoCause(since: 0) == .app)
    changes.noteActivePhoto(by: .user)
    #expect(changes.activePhotoCause(since: 0) == .user)
    changes.noteActivePhoto(by: .app)
    #expect(changes.activePhotoCause(since: 0) == .app)
}
