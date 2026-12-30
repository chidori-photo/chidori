import Foundation

/// Why the grid and the filmstrip get other photos, or the same ones in another order. If
/// several come at once, the last of these counts.
enum PhotosCause: Comparable, Sendable {
    /// A refresh, indexing or a check found new photos, or doesn't find some anymore.
    case refresh
    /// The user chose Update Photos: those that no longer fit go, and others come.
    case update
    /// The photos of subfolders come or go. The user has asked for that and waits for it.
    case subfolders
    /// The user chose another order.
    case order
    /// The view itself is new: a folder opened, or the grid or the filmstrip is shown again.
    case newView
}

/// Who made another photo the active one.
enum ActivePhotoCause: Sendable {
    case user
    /// The one before is gone, is hidden by the filter or stands for another photo now.
    case app
}

/// Why a view goes to a noted place instead of working it out from what was in view.
enum ReturnCause: CaseIterable, Sendable {
    /// chidori opened, and the view was there in the last session.
    case launch
    /// The view begins there: the filmstrip is shown again, or the user goes to the start of
    /// the grid.
    case newView
    /// The grid takes the place of Loupe view.
    case loupe
    /// The user chose another filter.
    case filter
    /// The user changed a label or keyword, and the filter hides the active photo now.
    case activePhotoHidden
    /// The same, but it hides only the photo that tells where a view is.
    case notedPhotoHidden
    /// The window is open again.
    case window

    /// Whether the view goes on to the active photo if that isn't in view there. It can be
    /// another one by now.
    var showsActivePhoto: Bool {
        switch self {
        case .launch, .loupe, .filter, .activePhotoHidden: true
        case .newView, .notedPhotoHidden, .window: false
        }
    }

    /// Whether an update keeps the active photo in place instead, if that was in view
    /// (`PlaceAfterChange.placeOfActivePhoto`).
    var givesWayToActivePhoto: Bool {
        switch self {
        case .activePhotoHidden, .notedPhotoHidden: true
        case .launch, .newView, .loupe, .filter, .window: false
        }
    }

    /// Whether the place counts from the bars that cover the grid now. Otherwise, it counts from
    /// those that did when the user scrolled there.
    var countsFromBarsOfNow: Bool { self == .launch || self == .newView }
}

/// What happened to a view since its last update. More than one thing can.
struct PlaceChange: Equatable {
    /// Nil if the photos and their order are the same.
    var photos: PhotosCause?
    /// The thumbnails have another size, or the rows of the grid another width.
    var isAnotherSize = false
    /// Nil if the same photo is active.
    var activePhoto: ActivePhotoCause?
}

/// Decides where the grid or the filmstrip is after a change: which photo stays where it was,
/// or which one comes into view. The view only measures before the change, and scrolls after it.
///
/// Only the user moves the photos: by opening a folder, choosing an order or a filter,
/// selecting a photo, or asking for those of subfolders at the start. Whatever else changes
/// leaves the ones in view where they are.
enum PlaceAfterChange {
    /// Where a view goes.
    enum Place: Equatable {
        /// It stays scrolled as far as it is. That is the start of a new view.
        case stay
        /// The photo with this index is as far from the start of the view as one was before.
        case keep(Int, distance: Double)
        /// The photo with this index is where the noted place of the view has it.
        case noted(Int)
        /// The photo with this index comes to the middle.
        case show(Int)
    }

    /// What a view shows before a change.
    struct Before {
        struct Photo: Equatable {
            let itemID: Int64
            let index: Int
            /// From the start of what is in view: of its upper edge in the grid, and of its
            /// middle in the filmstrip.
            let distance: Double
        }

        let layout: ThumbnailGridViewLayout
        /// All photos of the view in their order.
        var order: [Int64] = []
        var activeID: Int64?
        /// The photos in view, in any order.
        var photos: [Photo] = []
        /// The middle of the view, as a distance.
        var middle = 0.0
        /// Whether the user is at the very start.
        var isAtStart = false
        /// The index of the photo that was at the top when the user scrolled the grid last.
        var notedIndex: Int?

        /// Beginning with the photo to keep in place: the active one, or else the topmost in
        /// the grid and the nearest to the middle in the filmstrip. The others stand in for
        /// it, because it can be gone.
        fileprivate var candidates: [Photo] {
            func rank(_ photo: Photo) -> Double {
                photo.itemID == activeID ? -1
                    : layout == .grid ? Double(photo.index) : abs(photo.distance - middle)
            }
            return photos.sorted { rank($0) < rank($1) }
        }
    }

    /// What it shows after that.
    struct Now {
        let order: [Int64]
        var activeID: Int64?
        /// Nil also if the active photo isn't among them.
        var activeIndex: Int?
        var isLoupeOpen = false
        /// Whether the view is about to return to a noted place (`place(returningTo:)`).
        var isReturning = false
    }

    /// How far from its former place a refresh looks for a photo that was in view. It comes
    /// several times per second while photos are being indexed, and mustn't look through
    /// millions of them on the main thread. More than this hardly ever come in between two.
    static let searchDistance = 100_000

    static func place(after change: PlaceChange, from before: Before, to now: Now) -> Place {
        if !now.isReturning, let place = placeOfActivePhoto(after: change, from: before, to: now) {
            return place
        }
        if goesToActivePhoto(after: change, in: before.layout, now), let index = now.activeIndex {
            return .show(index)
        }
        guard keepsPhotos(after: change, in: before.layout), !(now.isReturning && before.layout == .grid) else {
            return .stay
        }
        guard change.photos != nil else {
            // The same place as before the last change of the size, so that small steps
            // don't add up: hiding the sidebar and showing it again ends where it began.
            return before.layout == .grid
                ? before.notedIndex.map(Place.noted) ?? .stay
                : kept(before.candidates, in: now, searchingAll: false) ?? .stay
        }
        let isSwitch = change.photos == .subfolders
        // The user has asked for these photos, and sees those that come first. The filmstrip of
        // Loupe view still has the large one.
        if isSwitch, before.isAtStart, !now.isLoupeOpen {
            return .stay
        }
        let candidates = before.candidates
        return kept(candidates, in: now, searchingAll: isSwitch)
            ?? (isSwitch ? nearest(to: candidates, before, now) : nil)
            ?? .stay
    }

    /// After an update, the active photo stays where it was if it was in view. If it is gone, the
    /// one that is active now gets its place, and doesn't come to the middle.
    ///
    /// - Returns: Nil if that isn't what happened. Then the view goes on as after a refresh, or
    ///   returns to its noted place.
    static func placeOfActivePhoto(after change: PlaceChange, from before: Before, to now: Now) -> Place? {
        guard change.photos == .update, change.activePhoto != .user, let index = now.activeIndex,
              let photo = before.photos.first(where: { $0.itemID == before.activeID }) else {
            return nil
        }
        return .keep(index, distance: photo.distance)
    }

    /// Where a view goes that returns to a noted place.
    ///
    /// With `showsActivePhoto`, it goes on from `noted` to the active photo if that isn't in
    /// view. Only the view can tell, once it is there.
    static func place(returningTo itemID: Int64, because cause: ReturnCause, in now: Now) -> Place {
        if let index = now.order.firstIndex(of: itemID) {
            return .noted(index)
        }
        return cause.showsActivePhoto ? now.activeIndex.map(Place.show) ?? .stay : .stay
    }

    /// Whether `place` needs to know what was in view.
    static func keepsPhotos(after change: PlaceChange, in layout: ThumbnailGridViewLayout) -> Bool {
        switch change.photos {
        case .refresh, .update, .subfolders: true
        case nil: change.isAnotherSize
        // Another size moves the photos in the filmstrip, whatever else happens.
        case .order, .newView: change.isAnotherSize && layout == .filmstrip
        }
    }

    private static func goesToActivePhoto(
        after change: PlaceChange, in layout: ThumbnailGridViewLayout, _ now: Now
    ) -> Bool {
        guard !now.isReturning else {
            return false
        }
        if change.photos == .order || change.photos == .newView {
            return true
        }
        return switch change.activePhoto {
        case .user: true
        // Loupe view shows that photo now, so the filmstrip goes along.
        case .app: layout == .filmstrip && now.isLoupeOpen
        case nil: false
        }
    }

    // MARK: - Finding what was in view

    /// The first of these photos that is still there, where it was.
    ///
    /// - Parameter searchingAll: Otherwise, one that is farther than `searchDistance` from
    ///   its former place isn't found.
    private static func kept(_ photos: [Before.Photo], in now: Now, searchingAll: Bool) -> Place? {
        guard let first = photos.first else {
            return nil
        }
        let order = now.order
        if first.index < order.count, order[first.index] == first.itemID {
            return .keep(first.index, distance: first.distance)
        }
        if first.itemID == now.activeID, let index = now.activeIndex {
            return .keep(index, distance: first.distance)
        }
        func near(_ lowest: Int, _ highest: Int) -> Range<Int> {
            searchingAll ? order.indices
                : (lowest - searchDistance ..< highest + searchDistance + 1).clamped(to: order.indices)
        }
        // Nearly always it is there, and comparing numbers takes far less time than
        // looking each one up. The others share one pass, since there can be hundreds.
        if let index = order[near(first.index, first.index)].firstIndex(of: first.itemID) {
            return .keep(index, distance: first.distance)
        }
        let others = photos.dropFirst()
        guard let lowest = others.map(\.index).min(), let highest = others.map(\.index).max() else {
            return nil
        }
        let positions = Dictionary(
            zip(others.map(\.itemID), others.indices), uniquingKeysWith: { first, _ in first })
        var found: (position: Int, index: Int)?
        for index in near(lowest, highest) {
            if let position = positions[order[index]], position < found?.position ?? .max {
                found = (position, index)
                if position == others.startIndex {
                    break
                }
            }
        }
        return found.map { .keep($0.index, distance: photos[$0.position].distance) }
    }

    /// If all photos in view are gone, the one that followed them, or else the last one
    /// before them. In the grid it gets the place of the topmost, and in the filmstrip that
    /// of the first candidate.
    private static func nearest(to candidates: [Before.Photo], _ before: Before, _ now: Now) -> Place? {
        guard let topmost = candidates.min(by: { $0.index < $1.index }), let first = candidates.first else {
            return nil
        }
        // Photos only go when those of subfolders do. Then these are of one folder.
        let new = Set(now.order)
        let old = before.order
        guard let itemID = old[topmost.index...].first(where: new.contains)
                ?? old[..<topmost.index].last(where: new.contains),
              let index = now.order.firstIndex(of: itemID) else {
            return nil
        }
        return .keep(index, distance: before.layout == .grid ? topmost.distance : first.distance)
    }
}

/// Which changes there were and why, so that each view can ask about those since its last
/// update. The grid and the filmstrip update at different times, and several changes can
/// come before one does.
struct PlaceChanges {
    /// How many there were.
    private(set) var count = 0
    /// Why the photos will be others the next time. A new order can wait for the filter to
    /// find its photos, and refreshes that come meanwhile don't change the reason.
    private(set) var nextCause = PhotosCause.refresh
    // The numbers of the last changes.
    private var order = 0
    private var update = 0
    private var subfolders = 0
    private var activeByUser = 0
    private var activeByApp = 0

    /// Says why the photos will be others. A stronger reason stays.
    mutating func expectPhotos(because cause: PhotosCause) {
        nextCause = max(nextCause, cause)
    }

    /// The views show other photos now.
    mutating func notePhotos() {
        count += 1
        switch nextCause {
        case .order: order = count
        case .subfolders: subfolders = count
        case .update: update = count
        case .refresh, .newView: break
        }
        nextCause = .refresh
    }

    mutating func noteActivePhoto(by cause: ActivePhotoCause) {
        count += 1
        switch cause {
        case .user: activeByUser = count
        case .app: activeByApp = count
        }
    }

    /// Why the photos are others than after the first `seen` changes.
    func photosCause(since seen: Int) -> PhotosCause {
        order > seen ? .order : subfolders > seen ? .subfolders : update > seen ? .update : .refresh
    }

    /// Who chose the active photo, if it is another one than after the first `seen` changes.
    func activePhotoCause(since seen: Int) -> ActivePhotoCause {
        activeByApp > max(seen, activeByUser) ? .app : .user
    }
}
