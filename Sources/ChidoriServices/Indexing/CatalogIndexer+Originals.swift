import ChidoriDomain

/// Whether a missing photo is back in its place, right before a new file is taken for it
/// (decision 0017, section 4; issue #1024).
extension CatalogIndexer {
    /// New and missing items with the same fingerprint.
    struct PossibleMatch {
        let new: [MediaItem]
        let missing: [MediaItem]

        /// The two items if there is exactly one of each, and what the missing one becomes. Nil if
        /// this is no move.
        ///
        /// The labels read before may have changed since, so the missing item's is left out
        /// here: that way they never prevent a match that the catalog would allow.
        var move: (missing: MediaItem, new: MediaItem, adopted: MediaItem)? {
            guard new.count == 1, missing.count == 1, let new = new.first, let missing = missing.first,
                  let adopted = missing.withAnnotations(of: nil).takingOver(new) else {
                return nil
            }
            return (missing, new, adopted)
        }

        /// Whether a label, rating or keyword would move. Without one, nothing can end on the wrong photo.
        var isForLabel: Bool {
            missing.count == 1 && (missing + new).contains(where: \.isAnnotated)
        }
    }

    /// What the NAS says about the old place of a missing item.
    enum Original {
        /// Its photo isn't there, so a new file can be the moved photo.
        case gone
        /// The same photo is there, so a new file is only a copy.
        case inPlace
        /// Nobody can tell.
        case unknown
    }

    /// Looks up the old places of the photos that `matches` would move, and brings back what is
    /// there again. Returns the answers by missing item, or nil if a folder is back. Then everything has
    /// to be compared anew.
    ///
    /// Nothing may have looked at a place since its photo went missing. Without this, a copy in
    /// another folder would get the label of a photo that is back.
    ///
    /// If its folder is missing too, the outermost missing one above it is looked up instead, once
    /// for all photos in it. If that is back, it is checked like any folder that comes back.
    /// Gone photos and folders are confirmed as before they are marked missing (`confirm`), because
    /// during an outage macOS can also say that a file isn't there.
    func lookUpOriginals(
        of matches: [PossibleMatch],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> [Int64: Original]? {
        var originals: [Int64: Original] = [:]
        var itemsByFolder: [Int64: [MediaItem]] = [:]
        for case let (missing, new, _)? in matches.map(\.move) {
            if missing.path.canonicalKey == new.path.canonicalKey {
                // The new file is what is in the old place, for example with another time.
                originals[missing.id] = .gone
            } else {
                itemsByFolder[missing.folderID, default: []].append(missing)
            }
        }
        /// The outermost missing folders that are gone, or that nobody can tell about.
        var states: [Int64: Original] = [:]
        for (folderID, items) in itemsByFolder.sorted(by: { $0.key < $1.key }) {
            guard let folder = try store.folder(id: folderID) else {
                continue
            }
            if folder.isMissing {
                let outermost = try outermostMissingFolder(of: folder)
                if states[outermost.id] == nil {
                    states[outermost.id] = try await lookUpMissing(
                        outermost, connection: connection, run: run, rescan: &rescan
                    )
                }
                guard let state = states[outermost.id], state != .inPlace else {
                    return nil
                }
                for item in items { originals[item.id] = state }
                continue
            }
            let gone = Set(try await confirm(
                Absence(items: items), in: folder, connection: connection, run: run, opensPhotos: true
            ).items.map(\.id))
            for item in items {
                originals[item.id] = gone.contains(item.id) ? .gone : try await lookAtFile(
                    inPlaceOf: item, in: folder, connection: connection, run: run, rescan: &rescan
                )
            }
        }
        return originals
    }

    /// The folder itself, or the highest one above it that is missing too.
    private func outermostMissingFolder(of folder: Folder) throws -> Folder {
        var outermost = folder
        while let parentID = outermost.parentID, let parent = try store.folder(id: parentID), parent.isMissing {
            outermost = parent
        }
        return outermost
    }

    /// Looks for a missing folder. If it is there again, it is brought up to date with everything in it.
    private func lookUpMissing(
        _ folder: Folder,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> Original {
        let absence = try await confirm(Absence(folders: [folder]), in: folder, connection: connection, run: run)
        guard absence.folders.isEmpty else {
            return .gone
        }
        guard !absence.isUndecided else {
            return .unknown
        }
        let found = try await findAgain([folder], connection: connection, run: run, rescan: &rescan)
        guard !found.isEmpty else {
            return .unknown
        }
        try await bringUpToDate(found, connection: connection, policy: .scheduled, run: run, rescan: &rescan)
        return .inPlace
    }

    /// Finds out whether the file in the place of a missing item is its photo. The item comes back
    /// for it by the usual rules. It can't if the file has another time, for example.
    ///
    /// It opens the file, because the Mac can go on saying the size of one that was there before. A file of
    /// another size can't be the photo, so with that answer the label would move although its photo is back.
    /// What can't be opened is looked up all the same (`isSurelyAnother`).
    private func lookAtFile(
        inPlaceOf item: MediaItem,
        in folder: Folder,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> Original {
        let fileSystem = self.fileSystem
        let mountPath = connection.mount.path
        let absolutePath = Self.absolutePath(mountPath: mountPath, relative: item.path)
        let askedAt = clock.awakeTime()
        let found: (entry: FileEntry?, isOpened: Bool)
        do {
            found = try await reader.read {
                do {
                    return (try fileSystem.openedEntry(atPath: absolutePath, onVolumeAt: mountPath), true)
                } catch let error as FileSystemError where error != .unavailable {
                    return (try fileSystem.entry(atPath: absolutePath), false)
                }
            }
        } catch FileSystemError.unavailable {
            throw IndexingError.volumeDisconnected(folderID: folder.id)
        } catch where error is FileSystemError || error is NASReadError {
            found = (nil, false)
        }
        guard found.isOpened else {
            try await requireConnection(connection, after: folder, absence: Absence(items: [item]))
            return try isSurelyAnother(found.entry, inPlaceOf: item, askedAt: askedAt) ? .gone : .unknown
        }
        guard let entry = found.entry, entry.kind == .regularFile,
              let file = ListedFile(entry, path: item.path, otherName: item.otherName) else {
            return .unknown
        }
        guard file.fileSize == item.fileSize else {
            return .gone
        }
        // Another time doesn't mean another photo.
        rescan.countRead()
        let reading = try await read(
            file, in: folder, connection: connection, readsMedia: false, readsFingerprint: true, rescan: &rescan
        )
        guard let fingerprint = reading.fingerprint else {
            return .unknown
        }
        guard fingerprint == item.contentFingerprint else {
            return .gone
        }
        let comparison = try compare([entry], with: folder)
        guard let listed = comparison.listedFiles.first,
              let owner = comparison.decision(about: listed).outcome(of: reading)?.owner, owner.id == item.id else {
            return .inPlace
        }
        try save([
            MediaItemDraft(listed, as: reading, owner: owner, in: folder, dateAdded: clock.nowMilliseconds())
        ], using: currentWriter(for: run))
        rescan.changes.itemFolderIDs.insert(folder.id)
        rescan.record(.returned(itemID: item.id), in: folder.id)
        return .inPlace
    }

    /// Whether what was only looked up in the old place of a missing item is something else than its photo, such as
    /// a file without permission or one that another program on this Mac has locked.
    ///
    /// That can be an answer from before the photo was back, and what can't be opened can be the photo. So the
    /// first one only makes the label wait, and one counts that was asked for after the Mac has forgotten whatever
    /// it knew then. Without that, the label would wait for as long as this file is there.
    ///
    /// - Parameter askedAt: The time before looking it up, which can take long.
    private func isSurelyAnother(
        _ found: FileEntry?, inPlaceOf item: MediaItem, askedAt: Duration
    ) throws -> Bool {
        guard let found, found.kind != .regularFile || (found.fileSize ?? item.fileSize) != item.fileSize,
              // Nil if it was found since it was read.
              let missingSince = try store.missingSince(itemID: item.id) else {
            return false
        }
        guard let first = firstLooksWithoutOpening[item.id], first.missingSince == missingSince,
              // Otherwise that one says nothing about this file, whose answer can still be an old one.
              first.entry == found else {
            firstLooksWithoutOpening[item.id] = (missingSince, clock.awakeTime(), found)
            return false
        }
        return first.time + FolderLook.longestCachedTime <= askedAt
    }
}
