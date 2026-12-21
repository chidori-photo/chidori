import Foundation
import ChidoriDomain
import ChidoriServices

/// Thumbnail loading state for grid and filmstrip cells.
enum ThumbnailState: Equatable, Sendable {
    case loading
    case loaded(Data)
    case unavailable
}

/// On-demand thumbnail requests for visible cells and prefetched cells.
extension AppModel {
    /// Requests a thumbnail for a media item unless one is already loaded or
    /// a request at the same or higher priority is in flight.
    ///
    /// A visible request upgrades an in-flight prefetch request by joining
    /// the same service job with visible priority, which promotes the queued
    /// job ahead of other prefetched jobs. Missing and unsupported items
    /// render a generic unavailable tile and never touch the generator or
    /// thumbnail cache.
    func requestThumbnail(
        for item: MediaItem,
        priority: ThumbnailPriority = .visible
    ) {
        guard let environment else {
            return
        }
        if item.isMissing || item.kind == .unsupported {
            supersedeThumbnailRequest(for: item.id)
            thumbnailPriorities.removeValue(forKey: item.id)
            thumbnailStates[item.id] = .unavailable
            return
        }
        if let existingPriority = thumbnailPriorities[item.id],
           thumbnailTasks[item.id] != nil {
            guard priority > existingPriority else {
                return
            }
            // Leave the prefetch waiter in place; the new visible request
            // joins the same service job and promotes it. Cancelling here
            // would cancel the shared job before the visible waiter joins.
        } else if let existingState = thumbnailStates[item.id] {
            switch existingState {
            case .loaded, .unavailable:
                return
            case .loading:
                break
            }
        }

        nextThumbnailGeneration += 1
        let generation = nextThumbnailGeneration
        thumbnailGenerations[item.id] = generation
        thumbnailPriorities[item.id] = priority
        thumbnailStates[item.id] = .loading

        let builder = environment.thumbnailRequestBuilder
        let service = environment.thumbnailService
        let itemID = item.id
        let task = Task { @MainActor [weak self] in
            do {
                let request = try await Task.detached(priority: .userInitiated) {
                    try builder.makeRequest(for: item)
                }.value
                let result = try await service.requestThumbnail(for: request, priority: priority)
                guard let self, self.thumbnailGenerations[itemID] == generation else {
                    return
                }
                self.storeLoadedThumbnail(result.data, for: itemID)
                self.thumbnailTasks.removeValue(forKey: itemID)
                self.thumbnailPriorities.removeValue(forKey: itemID)
            } catch is CancellationError {
                guard let self, self.thumbnailGenerations[itemID] == generation else {
                    return
                }
                self.thumbnailTasks.removeValue(forKey: itemID)
                self.thumbnailPriorities.removeValue(forKey: itemID)
                if self.thumbnailStates[itemID] == .loading {
                    self.thumbnailStates.removeValue(forKey: itemID)
                }
            } catch {
                guard let self, self.thumbnailGenerations[itemID] == generation else {
                    return
                }
                self.thumbnailStates[itemID] = .unavailable
                self.thumbnailTasks.removeValue(forKey: itemID)
                self.thumbnailPriorities.removeValue(forKey: itemID)
            }
        }
        thumbnailTasks[item.id] = task
    }

    /// Cancels a thumbnail request when its cell scrolls away or leaves the
    /// prefetch band. Visible ownership is never cancelled by a prefetch cancel.
    func cancelThumbnailRequest(
        for itemID: Int64,
        priority: ThumbnailPriority = .visible
    ) {
        guard let task = thumbnailTasks[itemID] else {
            return
        }
        if priority == .prefetch, thumbnailPriorities[itemID] == .visible {
            return
        }
        task.cancel()
        thumbnailTasks.removeValue(forKey: itemID)
        thumbnailPriorities.removeValue(forKey: itemID)
        nextThumbnailGeneration += 1
        thumbnailGenerations[itemID] = nextThumbnailGeneration
        if thumbnailStates[itemID] == .loading {
            thumbnailStates.removeValue(forKey: itemID)
        }
    }

    /// Drops all in-memory thumbnail state and cancels pending loads, for
    /// example when the selected folder changes.
    func clearThumbnailState() {
        for (itemID, task) in thumbnailTasks {
            task.cancel()
            nextThumbnailGeneration += 1
            thumbnailGenerations[itemID] = nextThumbnailGeneration
        }
        thumbnailTasks.removeAll()
        thumbnailPriorities.removeAll()
        thumbnailGenerations.removeAll()
        thumbnailLoadedOrder.removeAll()
        thumbnailLoadedBytes = 0
        thumbnailStates.removeAll()
        selectedItemID = nil
    }

    /// Mirrors grid and filmstrip selection.
    func selectItem(_ itemID: Int64?) {
        selectedItemID = itemID
    }

    /// Retains loaded thumbnail bytes in a bounded in-memory LRU window so
    /// scrolling a huge folder cannot grow memory without limit. Evicted
    /// states are re-requested from the disk cache when they become visible.
    private static let maxLoadedThumbnailBytes: Int64 = 64 * 1024 * 1024
    private static let maxLoadedThumbnailCount = 4096

    private func storeLoadedThumbnail(_ data: Data, for itemID: Int64) {
        if case .loaded(let previous)? = thumbnailStates[itemID] {
            thumbnailLoadedBytes = max(0, thumbnailLoadedBytes - Int64(previous.count))
            thumbnailLoadedOrder.removeAll { $0 == itemID }
        }
        thumbnailStates[itemID] = .loaded(data)
        thumbnailLoadedOrder.append(itemID)
        thumbnailLoadedBytes += Int64(data.count)
        trimLoadedThumbnails()
    }

    private func trimLoadedThumbnails() {
        while thumbnailLoadedBytes > Self.maxLoadedThumbnailBytes
            || thumbnailLoadedOrder.count > Self.maxLoadedThumbnailCount {
            guard !thumbnailLoadedOrder.isEmpty else {
                break
            }
            let oldest = thumbnailLoadedOrder.removeFirst()
            if case .loaded(let data)? = thumbnailStates[oldest] {
                thumbnailLoadedBytes = max(0, thumbnailLoadedBytes - Int64(data.count))
                thumbnailStates.removeValue(forKey: oldest)
            }
        }
    }

    private func supersedeThumbnailRequest(for itemID: Int64) {
        thumbnailTasks[itemID]?.cancel()
        thumbnailTasks.removeValue(forKey: itemID)
        nextThumbnailGeneration += 1
        thumbnailGenerations[itemID] = nextThumbnailGeneration
    }
}
