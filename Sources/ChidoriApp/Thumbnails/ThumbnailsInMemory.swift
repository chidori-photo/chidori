import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Thumbnail loading state for grid and filmstrip cells.
enum ThumbnailState: Equatable, Sendable {
    case loading
    /// Decoded, so a cell can show it in the same update.
    case loaded(DecodedThumbnail)
    case unavailable
}

/// The thumbnails in memory, for the grid, the filmstrip and Loupe view together.
///
/// It loads them when a view asks, and keeps them within a limit, so scrolling a huge folder
/// cannot grow memory without limit. Thumbnails that were let go come from the disk cache
/// again when they become visible.
///
/// It knows neither `AppModel` nor a view. What it needs comes in as functions, so it can be
/// tested without them (`AppModel.connectThumbnails`).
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
    /// Why thumbnails couldn't be loaded, for their cells. Has only those that are `.unavailable`.
    @ObservationIgnored private(set) var failures: [Int64: ThumbnailFailure] = [:]
    /// The items with a loaded thumbnail, by when it was last shown.
    @ObservationIgnored private var recency = RecencyList()
    /// What their decoded pictures take in memory.
    @ObservationIgnored private(set) var byteCount: Int64 = 0
    /// Those that are being loaded.
    @ObservationIgnored private(set) var requests = ThumbnailRequests()
    /// Works for as long as this holds it.
    @ObservationIgnored private var memoryObserver: (any Sendable)?
    /// The items that a view shows now. Their thumbnails are never let go, or their cells
    /// would request them again and push out each other without end.
    @ObservationIgnored var visibleItemIDs: () -> Set<Int64> = { [] }
    /// Nil until the catalog is open. Nothing is loaded before.
    @ObservationIgnored var source: ThumbnailSource?
    /// Runs right before one is shown, with the item that it was asked for.
    @ObservationIgnored var onPicture: (MediaItem, PictureSource) -> Void = { _, _ in }
    /// Runs whenever loading one ended, with the error if it failed. Not if it was canceled.
    @ObservationIgnored var onEnd: (_ itemID: Int64, _ error: (any Error)?) -> Void = { _, _ in }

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
    /// `failures` always fit the states. From outside, only tests and previews set one, and
    /// those stay without regard to the limit until the next one is loaded.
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
        failures[itemID] = ThumbnailFailure(error)
    }

    /// Lets a view ask for this thumbnail again if it failed, and forgets why it did.
    func forgetFailure(of itemID: Int64) {
        if states[itemID] == .unavailable {
            self[itemID] = nil
        }
    }

    /// Says about failed thumbnails that the NAS was away, whatever their requests got.
    func noteAway(_ itemIDs: [Int64]) {
        var changed = false
        for itemID in itemIDs {
            if let failure = failures[itemID], failure != .photo(.disconnected) {
                failures[itemID] = .photo(.disconnected)
                changed = true
            }
        }
        if changed {
            changeCount += 1
        }
    }

    /// Lets the views ask again for all thumbnails that failed.
    func forgetFailures() {
        for (itemID, state) in states where state == .unavailable {
            self[itemID] = nil
        }
    }

    /// Lets the views ask again for what they show, although nothing about it has changed.
    ///
    /// A request that was refused leaves no trace, so without this no view would repeat it.
    func letViewsAskAgain() {
        changeCount += 1
    }

    /// Lets go of all thumbnails and stops loading more.
    func removeAll() {
        requests.cancelAll()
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

/// Loading thumbnails for visible cells and prefetched cells.
extension ThumbnailsInMemory {
    private static let defaultOwner = UUID()
    /// Waits for those that the user tries again, so that no view ends that by scrolling away.
    private static let tryAgainOwner = UUID()

    /// Requests a thumbnail for a media item unless one is already loaded or
    /// an owner at the same or higher priority already requested it (`ThumbnailRequests`).
    ///
    /// A missing photo or video gets the thumbnail that the cache has of it, and otherwise
    /// none: nothing asks the NAS for it. Unsupported files never have one.
    func request(_ item: MediaItem, priority: ThumbnailPriority = .visible, owner: UUID? = nil) {
        guard let source else {
            return
        }
        if item.kind == .unsupported {
            remove(item.id)
            self[item.id] = .unavailable
            return
        }
        if let existingState = self[item.id] {
            switch existingState {
            case .loaded, .unavailable:
                return
            case .loading:
                break
            }
        }

        let ownerID = owner ?? Self.defaultOwner
        guard let generation = requests.ask(for: item.id, priority: priority, owner: ownerID) else {
            return
        }
        self[item.id] = .loading
        requests.setTask(load(item, generation: generation, from: source), for: item.id)
    }

    private func load(_ item: MediaItem, generation: Int, from source: ThumbnailSource) -> Task<Void, Never> {
        let itemID = item.id
        // Only a thumbnail that isn't in the cache, or is damaged there, needs one.
        let makeRequest: @Sendable () async throws -> ThumbnailRequest = {
            guard !item.isMissing else {
                throw LargePhotoError.missing
            }
            return try await source.makeRequest(item)
        }
        return Task { @MainActor [weak self] in
            do {
                var result = try await source.cached(item)
                if result == nil {
                    // Only now, because this waits for the NAS to tell where it is mounted.
                    let request = try await makeRequest()
                    guard let priority = self?.requests.send(request, for: itemID, generation: generation) else {
                        return
                    }
                    result = try await source.load(request, priority)
                }
                // Before decoding, so that a request that was replaced doesn't do it too.
                guard let self, let result,
                      let priority = self.requests.beginDecoding(itemID, generation: generation) else {
                    return
                }
                let photo = try await source.decode(result, priority, makeRequest)
                guard self.requests.isCurrent(generation, for: itemID) else {
                    return
                }
                guard let thumbnail = DecodedThumbnail(photo) else {
                    throw LargePhotoError.noMemory
                }
                self.onPicture(item, photo.source)
                self.store(thumbnail, for: itemID)
                self.requests.finish(itemID)
                self.onEnd(itemID, nil)
            } catch is CancellationError {
                guard let self, self.requests.isCurrent(generation, for: itemID) else {
                    return
                }
                self.requests.finish(itemID)
                self.forgetLoading(itemID)
            } catch {
                guard let self, self.requests.isCurrent(generation, for: itemID) else {
                    return
                }
                self.noteFailure(error, for: itemID)
                self.requests.finish(itemID)
                self.onEnd(itemID, error)
            }
        }
    }

    /// Loads a thumbnail once more that failed. Until that is done it counts as failed, for the same
    /// reason, so nothing flickers if it fails again.
    func tryAgain(_ item: MediaItem, priority: ThumbnailPriority) {
        guard let source, failures[item.id] != nil,
              let generation = requests.ask(for: item.id, priority: priority, owner: Self.tryAgainOwner) else {
            return
        }
        requests.setTask(load(item, generation: generation, from: source), for: item.id)
    }

    /// Cancels one owner's request (`ThumbnailRequests.cancel`).
    func cancelRequest(for itemID: Int64, priority: ThumbnailPriority = .visible, owner: UUID? = nil) {
        if requests.cancel(itemID, priority: priority, owner: owner ?? Self.defaultOwner) {
            forgetLoading(itemID)
        }
    }

    /// Cancels loading one item's thumbnail and lets go of it, for example because its file
    /// changed or its details are released.
    func remove(_ itemID: Int64) {
        requests.cancel(itemID)
        self[itemID] = nil
    }

    private func forgetLoading(_ itemID: Int64) {
        if self[itemID] == .loading {
            self[itemID] = nil
        }
    }
}
