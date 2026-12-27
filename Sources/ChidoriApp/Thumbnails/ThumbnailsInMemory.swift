import Foundation
import Observation

/// Thumbnail loading state for grid and filmstrip cells.
enum ThumbnailState: Equatable, Sendable {
    case loading
    /// Decoded, so a cell can show it in the same update.
    case loaded(DecodedThumbnail)
    case unavailable
}

/// The thumbnails in memory, for the grid, the filmstrip and Loupe view together.
///
/// It keeps them within a limit, so scrolling a huge folder cannot grow memory without
/// limit. Thumbnails that were let go come from the disk cache again when they become
/// visible.
///
/// It knows neither `AppModel` nor a view. What it needs from them comes in as functions.
@MainActor
@Observable
final class ThumbnailsInMemory {
    /// Thumbnails that are loaded, loading or unavailable. Only items whose
    /// details are loaded have one.
    private(set) var states: [Int64: ThumbnailState] = [:] {
        didSet {
            changeCount += 1
        }
    }
    /// Goes up with every change to `states`. SwiftUI compares this
    /// number instead of all thumbnails to see whether the grid needs an update.
    private(set) var changeCount = 0
    /// Why thumbnails couldn't be loaded, for their tooltips. Has only those that are `.unavailable`.
    @ObservationIgnored private(set) var failures: [Int64: any Error] = [:]
    /// The items with a loaded thumbnail, by when it was last shown.
    @ObservationIgnored private var recency = RecencyList()
    /// What their decoded pictures take in memory.
    @ObservationIgnored private(set) var byteCount: Int64 = 0
    /// Works for as long as this holds it.
    @ObservationIgnored private var memoryObserver: (any Sendable)?
    /// The items that a view shows now. Their thumbnails are never let go, or their cells
    /// would request them again and push out each other without end.
    @ObservationIgnored var visibleItemIDs: () -> Set<Int64> = { [] }

    /// How many bytes of decoded thumbnails to keep.
    ///
    /// A 6K display shows about 330 of the smallest ones in a full-screen window. With
    /// 512 by 384 pixels of 4 bytes each, that is 260 MB. `AppModel` sets twice that, so one
    /// can scroll a whole screen away and back without loading any again.
    let byteLimit: Int64
    let countLimit: Int

    init(byteLimit: Int64, countLimit: Int) {
        self.byteLimit = byteLimit
        self.countLimit = countLimit
    }

    var loadedCount: Int { recency.count }

    /// The state of one thumbnail, or nil if nobody asked for it.
    ///
    /// Every change of a single one goes through here, so `byteCount`, `recency` and
    /// `failures` always fit the states. Setting a loaded one doesn't apply the limit, which
    /// `store` does.
    subscript(itemID: Int64) -> ThumbnailState? {
        get { states[itemID] }
        set {
            let old = states[itemID]
            // Even removing nothing would count as a change and update the views.
            guard old != nil || newValue != nil else {
                return
            }
            states[itemID] = newValue
            if case .loaded(let thumbnail)? = old {
                byteCount -= thumbnail.byteCount
                recency.remove(itemID)
            }
            if case .loaded(let thumbnail)? = newValue {
                byteCount += thumbnail.byteCount
                recency.use(itemID)
            }
            if !failures.isEmpty {
                failures.removeValue(forKey: itemID)
            }
        }
    }

    /// Keeps a thumbnail that was just loaded, and lets go of others if they are too many.
    func store(_ thumbnail: DecodedThumbnail, for itemID: Int64) {
        self[itemID] = .loaded(thumbnail)
        releaseHidden { byteCount > byteLimit || recency.count > countLimit }
    }

    /// Notes that a view shows this item, so its thumbnail is let go later than others.
    func noteShown(_ itemID: Int64) {
        if case .loaded = states[itemID] {
            recency.use(itemID)
        }
    }

    func noteFailure(_ error: any Error, for itemID: Int64) {
        self[itemID] = .unavailable
        failures[itemID] = error
    }

    /// Lets a view ask for this thumbnail again if it failed, and forgets why it did.
    func forgetFailure(of itemID: Int64) {
        if states[itemID] == .unavailable {
            self[itemID] = nil
        }
    }

    /// Lets the views ask again for all thumbnails that failed.
    func forgetFailures() {
        for (itemID, state) in states where state == .unavailable {
            self[itemID] = nil
        }
    }

    func removeAll() {
        states.removeAll()
        failures.removeAll()
        recency.removeAll()
        byteCount = 0
    }

    /// Lets go of all thumbnails out of view whenever macOS runs short of memory. The views
    /// hold the pictures they show anyway, so releasing those would free nothing.
    ///
    /// - Parameter observe: `AppEnvironment.observeMemoryPressure`.
    func releaseHiddenWhenMemoryIsShort(
        _ observe: (@Sendable (@escaping @Sendable () -> Void) -> any Sendable)?
    ) {
        memoryObserver = observe?({ [weak self] in
            Task { @MainActor in self?.releaseHidden { true } }
        })
    }

    /// Releases thumbnails that no view shows, those not shown for longest first, for as
    /// long as `isNeeded` says so.
    private func releaseHidden(while isNeeded: () -> Bool) {
        guard isNeeded() else {
            return
        }
        let visible = visibleItemIDs()
        while isNeeded(), let oldest = recency.removeOldest(keeping: visible) {
            self[oldest] = nil
        }
    }
}
