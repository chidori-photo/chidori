import Foundation
import ChidoriDomain
import ChidoriServices

/// What connects `ThumbnailsInMemory` with the open folder and the views.
extension AppModel {
    /// Gives the thumbnails in memory what they need from the rest of the model. `weak`,
    /// because the model holds them.
    func connectThumbnails() {
        thumbnails.visibleItemIDs = { [weak self] in self?.visibleItemIDs ?? [] }
    }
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
            thumbnails[item.id] = .unavailable
            return
        }
        if let existingState = thumbnails[item.id] {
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
        thumbnails[item.id] = .loading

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
                self.outage.triedAgain.remove(itemID)
                self.thumbnails.store(thumbnail, for: itemID)
                self.finishThumbnailRequest(itemID: itemID)
            } catch is CancellationError {
                guard let self, self.thumbnailGenerations[itemID] == generation else {
                    return
                }
                self.finishThumbnailRequest(itemID: itemID)
                if self.thumbnails[itemID] == .loading {
                    self.thumbnails[itemID] = nil
                }
            } catch {
                guard let self, self.thumbnailGenerations[itemID] == generation else {
                    return
                }
                self.thumbnails.noteFailure(error, for: itemID)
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
        thumbnails.removeAll()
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
        thumbnails.forgetFailures()
    }

    /// Cancels and removes one item's thumbnail state and accounting. The item
    /// stays selected: a new thumbnail doesn't change what the user chose.
    func invalidateThumbnail(for itemID: Int64) {
        cancelThumbnailTask(itemID: itemID)
        thumbnails[itemID] = nil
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
        if thumbnails[itemID] == .loading {
            thumbnails[itemID] = nil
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
}
