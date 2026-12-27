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
    /// an owner at the same or higher priority already requested it (`ThumbnailRequests`).
    ///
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

        guard let generation = thumbnailRequests.ask(for: item.id, priority: priority, owner: ownerID) else {
            return
        }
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
                    guard let requestPriority = self?.thumbnailRequests.send(
                        request, for: itemID, generation: generation) else {
                        return
                    }
                    result = try await service.requestThumbnail(for: request, priority: requestPriority)
                }
                // Before decoding, so that a request that was replaced doesn't do it too.
                guard let self, let result,
                      let decodePriority = self.thumbnailRequests.beginDecoding(itemID, generation: generation) else {
                    return
                }
                let photo = try await decoding.photo(
                    of: result,
                    priority: decodePriority,
                    from: service,
                    makingAgainWith: makeRequest
                )
                guard self.thumbnailRequests.isCurrent(generation, for: itemID) else {
                    return
                }
                guard let thumbnail = DecodedThumbnail(photo) else {
                    throw LargePhotoError.noMemory
                }
                self.outage.triedAgain.remove(itemID)
                self.thumbnails.store(thumbnail, for: itemID)
                self.thumbnailRequests.finish(itemID)
            } catch is CancellationError {
                guard let self, self.thumbnailRequests.isCurrent(generation, for: itemID) else {
                    return
                }
                self.thumbnailRequests.finish(itemID)
                self.forgetLoadingThumbnail(itemID)
            } catch {
                guard let self, self.thumbnailRequests.isCurrent(generation, for: itemID) else {
                    return
                }
                self.thumbnails.noteFailure(error, for: itemID)
                self.thumbnailRequests.finish(itemID)
                self.noteFailedThumbnail(itemID, error)
            }
        }
        thumbnailRequests.setTask(task, for: itemID)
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

    /// Cancels one owner's thumbnail request (`ThumbnailRequests.cancel`).
    func cancelThumbnailRequest(
        for itemID: Int64,
        priority: ThumbnailPriority = .visible,
        owner: UUID? = nil
    ) {
        if thumbnailRequests.cancel(itemID, priority: priority, owner: owner ?? Self.defaultThumbnailOwner) {
            forgetLoadingThumbnail(itemID)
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
        thumbnailRequests.cancelAll()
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
        thumbnailRequests.cancel(itemID)
        thumbnails[itemID] = nil
    }

    private func forgetLoadingThumbnail(_ itemID: Int64) {
        if thumbnails[itemID] == .loading {
            thumbnails[itemID] = nil
        }
    }
}
