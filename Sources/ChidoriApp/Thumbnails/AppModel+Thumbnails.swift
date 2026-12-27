import Foundation
import ChidoriDomain
import ChidoriServices

/// Thumbnail loading state for grid and filmstrip cells.
enum ThumbnailState: Equatable, Sendable {
    case loading
    /// Decoded, so a cell can show it in the same update.
    case loaded(DecodedThumbnail)
    case unavailable
}

/// On-demand thumbnail requests for visible cells and prefetched cells.
extension AppModel {
    private static let defaultThumbnailOwner = UUID()

    /// Requests a thumbnail for a media item unless one is already loaded or
    /// an owner at the same or higher priority already requested it.
    ///
    /// Multiple owners (for example the grid and the filmstrip) share one
    /// request; cancelling one owner keeps the request alive for the others.
    /// A visible request from any owner supersedes a queued prefetch waiter
    /// with a visible waiter that joins and promotes the same service job. Once
    /// that job is done, it only moves forward in the queue for decoding.
    /// A missing photo or video gets the thumbnail that the cache has of it, and otherwise
    /// none: nothing asks the NAS for it. Unsupported files never have one.
    func requestThumbnail(
        for item: MediaItem,
        priority: ThumbnailPriority = .visible,
        owner: UUID? = nil
    ) {
        guard let environment, !isWindowClosed else {
            return
        }
        let ownerID = owner ?? Self.defaultThumbnailOwner
        if item.kind == .unsupported {
            invalidateThumbnail(for: item.id)
            thumbnailStates[item.id] = .unavailable
            return
        }
        if let existingState = thumbnailStates[item.id] {
            switch existingState {
            case .loaded, .unavailable:
                return
            case .loading:
                break
            }
        }

        var owners = thumbnailOwners[item.id] ?? [:]
        let previousEffective = Self.effectivePriority(owners)
        owners[ownerID] = max(owners[ownerID] ?? priority, priority)
        thumbnailOwners[item.id] = owners
        let effective = Self.effectivePriority(owners)

        if let decodePriority = thumbnailDecodePriorities[item.id] {
            // A new request would load it again and decode it twice.
            decodePriority.value = effective
            return
        }
        if let existingTask = thumbnailTasks[item.id] {
            guard effective > previousEffective,
                  effective > (thumbnailPriorities[item.id] ?? priority) else {
                return
            }
            // Keep the old waiter alive until the new one joins the service
            // job, then retire it so cancellation/folder clearing reaches it.
            thumbnailRetiredTasks[item.id, default: []].append(existingTask)
        }

        nextThumbnailGeneration += 1
        let generation = nextThumbnailGeneration
        thumbnailGenerations[item.id] = generation
        thumbnailPriorities[item.id] = effective
        thumbnailStates[item.id] = .loading

        let builder = environment.thumbnailRequestBuilder
        let service = environment.thumbnailService
        let decoding = environment.thumbnailDecoding
        let itemID = item.id
        // Only a thumbnail that isn't in the cache, or is damaged there, needs one.
        let makeRequest: @Sendable () async throws -> ChidoriServices.ThumbnailRequest = {
            guard !item.isMissing else {
                throw LargePhotoError.missing
            }
            return try await builder.makeRequest(for: item)
        }
        let task = Task { @MainActor [weak self] in
            do {
                var result = try await service.cachedThumbnail(for: item)
                if result == nil {
                    // Only now, because this waits for the NAS to tell where it is mounted.
                    let request = try await makeRequest()
                    guard let self, self.thumbnailGenerations[itemID] == generation else {
                        return
                    }
                    self.thumbnailRequests[itemID] = request
                    let requestPriority = self.effectivePriorityForItem(itemID) ?? effective
                    result = try await service.requestThumbnail(
                        for: request,
                        priority: requestPriority
                    )
                }
                // Before decoding, so that a request that was replaced doesn't do it too.
                guard let self, let result, self.thumbnailGenerations[itemID] == generation else {
                    return
                }
                let decodePriority = CurrentThumbnailPriority(
                    self.effectivePriorityForItem(itemID) ?? effective)
                self.thumbnailDecodePriorities[itemID] = decodePriority
                let photo = try await decoding.photo(
                    of: result,
                    priority: decodePriority,
                    from: service,
                    makingAgainWith: makeRequest
                )
                guard self.thumbnailGenerations[itemID] == generation else {
                    return
                }
                guard let thumbnail = DecodedThumbnail(photo) else {
                    throw LargePhotoError.noMemory
                }
                self.storeLoadedThumbnail(thumbnail, for: itemID)
                self.finishThumbnailRequest(itemID: itemID)
            } catch is CancellationError {
                guard let self, self.thumbnailGenerations[itemID] == generation else {
                    return
                }
                self.finishThumbnailRequest(itemID: itemID)
                if self.thumbnailStates[itemID] == .loading {
                    self.thumbnailStates.removeValue(forKey: itemID)
                }
            } catch {
                guard let self, self.thumbnailGenerations[itemID] == generation else {
                    return
                }
                self.removeLoadedThumbnailAccounting(for: itemID)
                self.thumbnailFailures[itemID] = error
                self.thumbnailStates[itemID] = .unavailable
                self.finishThumbnailRequest(itemID: itemID)
                self.noteFailedThumbnail(itemID, error)
            }
        }
        thumbnailTasks[item.id] = task
    }

    /// Requests a thumbnail for a loaded item, using its newest details. A cell
    /// asks a moment before this runs, and in between the file may have turned
    /// out to be a different one. Details that were released since then belong to
    /// an item that is no longer shown.
    func requestThumbnail(forItemID itemID: Int64, priority: ThumbnailPriority, owner: UUID) {
        guard let item = folderContents?.loadedItems[itemID] else {
            return
        }
        requestThumbnail(for: item, priority: priority, owner: owner)
    }

    /// The photos whose thumbnails this owner waits for, and how urgently. Those that are
    /// done aren't among them, so there are never more than fit into a view and beside it.
    func thumbnailRequests(of owner: UUID) -> [Int64: ThumbnailPriority] {
        thumbnailOwners.compactMapValues { $0[owner] }
    }

    /// Cancels one owner's thumbnail request. Prefetch cancellation never
    /// removes a visible owner; the active job is cancelled only when the
    /// last owner leaves. Any retired prefetch waiter is cancelled once a
    /// newer waiter owns the request.
    func cancelThumbnailRequest(
        for itemID: Int64,
        priority: ThumbnailPriority = .visible,
        owner: UUID? = nil
    ) {
        let ownerID = owner ?? Self.defaultThumbnailOwner
        guard var owners = thumbnailOwners[itemID],
              let ownedPriority = owners[ownerID] else {
            return
        }
        if priority == .prefetch, ownedPriority == .visible {
            return
        }
        owners.removeValue(forKey: ownerID)
        if owners.isEmpty {
            thumbnailOwners.removeValue(forKey: itemID)
            cancelThumbnailTask(itemID: itemID)
        } else {
            thumbnailOwners[itemID] = owners
            // The others may only load it ahead.
            thumbnailDecodePriorities[itemID]?.value = Self.effectivePriority(owners)
            // The active waiter still serves the remaining owners; the
            // superseded prefetch waiters are no longer needed.
            let retired = thumbnailRetiredTasks.removeValue(forKey: itemID) ?? []
            for task in retired {
                task.cancel()
            }
        }
    }

    /// Drops all in-memory thumbnail state and cancels pending loads, for
    /// example when the selected folder changes.
    func clearThumbnailState() {
        releaseThumbnails()
        selection = MediaSelection()
        selectionReplacements.removeAll()
        mediaActionRevision += 1
        mediaActionError = nil
        itemLoadFlushTask?.cancel()
        itemLoadFlushTask = nil
        queuedItemLoadIDs.removeAll()
        pendingItemLoads.removeAll()
        unavailableItemIDs.removeAll()
        itemLoadGeneration += 1
        loupe = nil
        gridScrollRestore = nil
        filmstripScrollRestore = nil
        browserScrollAnchors.removeAll()
    }

    /// Releases the decoded thumbnails and stops loading more.
    func releaseThumbnails() {
        for task in thumbnailTasks.values {
            task.cancel()
        }
        for tasks in thumbnailRetiredTasks.values {
            for task in tasks {
                task.cancel()
            }
        }
        thumbnailTasks.removeAll()
        thumbnailRetiredTasks.removeAll()
        thumbnailRequests.removeAll()
        thumbnailOwners.removeAll()
        thumbnailPriorities.removeAll()
        thumbnailDecodePriorities.removeAll()
        thumbnailGenerations.removeAll()
        thumbnailRecency.removeAll()
        thumbnailLoadedBytes = 0
        thumbnailStates.removeAll()
        thumbnailFailures.removeAll()
        outage.forgetThumbnails()
    }

    /// Makes failed thumbnails retryable after an explicit refresh or remount
    /// while leaving already loaded thumbnails and selection intact.
    ///
    /// The check of a folder after an outage leaves them alone: those that failed because of
    /// the outage can load again by then, and the others failed because of their photo.
    func clearUnavailableThumbnailStates() {
        guard !outage.isCheckingFolder else {
            return
        }
        for (itemID, state) in thumbnailStates where state == .unavailable {
            forgetThumbnailState(of: itemID)
        }
    }

    /// Lets a view ask for this thumbnail again, and forgets why it failed. A thumbnail that failed
    /// can only load after this, so no reason stays with one that is shown.
    func forgetThumbnailState(of itemID: Int64) {
        thumbnailStates.removeValue(forKey: itemID)
        thumbnailFailures.removeValue(forKey: itemID)
    }

    /// Cancels and removes one item's thumbnail state and accounting. The item
    /// stays selected: a new thumbnail doesn't change what the user chose.
    func invalidateThumbnail(for itemID: Int64) {
        cancelThumbnailTask(itemID: itemID)
        removeLoadedThumbnailAccounting(for: itemID)
        // Even removing nothing would count as a change and update the views.
        if thumbnailStates[itemID] != nil {
            forgetThumbnailState(of: itemID)
        }
    }

    private static func effectivePriority(_ owners: [UUID: ThumbnailPriority]) -> ThumbnailPriority {
        owners.values.max() ?? .prefetch
    }

    private func effectivePriorityForItem(_ itemID: Int64) -> ThumbnailPriority? {
        guard let owners = thumbnailOwners[itemID], !owners.isEmpty else {
            return nil
        }
        return Self.effectivePriority(owners)
    }

    private func cancelThumbnailTask(itemID: Int64) {
        thumbnailTasks.removeValue(forKey: itemID)?.cancel()
        for task in thumbnailRetiredTasks.removeValue(forKey: itemID) ?? [] {
            task.cancel()
        }
        thumbnailRequests.removeValue(forKey: itemID)
        thumbnailOwners.removeValue(forKey: itemID)
        thumbnailPriorities.removeValue(forKey: itemID)
        thumbnailDecodePriorities.removeValue(forKey: itemID)
        // Without a generation, the canceled task's result is ignored. Numbers
        // are never used twice, so it can't match a later request either.
        thumbnailGenerations.removeValue(forKey: itemID)
        if thumbnailStates[itemID] == .loading {
            thumbnailStates.removeValue(forKey: itemID)
        }
    }

    private func finishThumbnailRequest(itemID: Int64) {
        for task in thumbnailRetiredTasks.removeValue(forKey: itemID) ?? [] {
            task.cancel()
        }
        thumbnailTasks.removeValue(forKey: itemID)
        thumbnailRequests.removeValue(forKey: itemID)
        thumbnailOwners.removeValue(forKey: itemID)
        thumbnailPriorities.removeValue(forKey: itemID)
        thumbnailDecodePriorities.removeValue(forKey: itemID)
        thumbnailGenerations.removeValue(forKey: itemID)
    }

    /// Keeps the decoded thumbnails within `thumbnailMemoryByteLimit`, so
    /// scrolling a huge folder cannot grow memory without limit. Evicted
    /// states are re-requested from the disk cache when they become visible.
    /// Thumbnails that are visible now are never evicted, or their cells would
    /// request them again and evict each other without end.
    private func storeLoadedThumbnail(_ thumbnail: DecodedThumbnail, for itemID: Int64) {
        removeLoadedThumbnailAccounting(for: itemID)
        thumbnailStates[itemID] = .loaded(thumbnail)
        outage.triedAgain.remove(itemID)
        thumbnailRecency.use(itemID)
        thumbnailLoadedBytes += thumbnail.byteCount
        releaseHiddenThumbnails {
            thumbnailLoadedBytes > thumbnailMemoryByteLimit
                || thumbnailRecency.count > thumbnailMemoryCountLimit
        }
    }

    /// Releases thumbnails that no view shows, those not shown for longest first, for as
    /// long as `isNeeded` says so.
    private func releaseHiddenThumbnails(while isNeeded: () -> Bool) {
        guard isNeeded() else {
            return
        }
        let visible = visibleItemIDs
        while isNeeded(), let oldest = thumbnailRecency.removeOldest(keeping: visible) {
            if case .loaded(let thumbnail)? = thumbnailStates[oldest] {
                thumbnailLoadedBytes = max(0, thumbnailLoadedBytes - thumbnail.byteCount)
                thumbnailStates.removeValue(forKey: oldest)
            }
        }
    }

    /// Releases all thumbnails out of view whenever macOS runs short of memory. The views
    /// hold the pictures they show anyway, so releasing those would free nothing.
    func freeThumbnailsWhenMemoryIsShort() {
        thumbnailMemoryObserver = environment?.observeMemoryPressure?({ [weak self] in
            Task { @MainActor in self?.releaseHiddenThumbnails { true } }
        })
    }

    private func removeLoadedThumbnailAccounting(for itemID: Int64) {
        if case .loaded(let previous)? = thumbnailStates[itemID] {
            thumbnailLoadedBytes = max(0, thumbnailLoadedBytes - previous.byteCount)
        }
        thumbnailRecency.remove(itemID)
    }
}
