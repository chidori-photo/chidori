import ChidoriDomain

/// Fingerprints for photos that hold something the user added (decision 0017,
/// section 8). Only with a fingerprint can that follow the photo when it moves.
extension CatalogIndexer {
    // MARK: - Right after the user added something

    /// Reads the fingerprints of those items that have none yet, in the background.
    /// Returns before anything is read.
    ///
    /// Those that had no label or keyword before and have a twin are read once more, also if they
    /// have a fingerprint. The user means the file that they saw, and it can be another photo than
    /// the catalog knows there (`takePhoto`). Copies count as twins, because one of the two can
    /// have left its place since they were compared.
    ///
    /// `UndoableChanges` has it called after the user gave photos something, such as a color
    /// label or a keyword. It ignores all other items that are missing or have a fingerprint. An item
    /// that already waits isn't read twice.
    ///
    /// It goes on beside index jobs and rescans and needs no `RunToken`, because the
    /// catalog compares the item in the transaction that saves the fingerprint. It
    /// reads one file at a time, so it takes at most one of the turns of `reader`.
    ///
    /// Nobody is told if this fails. Only a photo that the catalog refused to save is tried again, and
    /// only once: the next scheduled rescan finds what has no fingerprint, also after quitting. A photo
    /// that couldn't be read once more, or saved, is an ordinary one then: what it got belongs to the
    /// photo the catalog knows.
    public func readFingerprints(ofItems itemIDs: [Int64]) {
        itemsToFingerprint.formUnion(itemIDs)
        guard fingerprintTask == nil, !itemsToFingerprint.isEmpty else {
            return
        }
        // The task belongs to this actor too, so it can't end before it is stored.
        fingerprintTask = Task(priority: .utility) {
            try? await noticingLostVolume { try await readWaitingFingerprints() }
            writerWithoutRun.endDueReads(of: itemsToFingerprint)
            itemsToFingerprint = []
            fingerprintTask = nil
        }
    }

    /// Returns once nothing waits to be read anymore. For tests.
    func waitForFingerprints() async {
        await fingerprintTask?.value
    }

    /// Ends early if the volume is gone. A file that can't be read is skipped. One that can't be saved
    /// waits once more, and is skipped if that fails too.
    private func readWaitingFingerprints() async throws {
        // Only looked up if there is something to read.
        var connection: RunConnection?
        // What one step of the search found, the next one last. They keep waiting until their turn.
        var idsToRead: [Int64] = []
        // Those that the catalog refused to save once.
        var refusedIDs: Set<Int64> = []
        while true {
            // Others that wait for this actor get their turn, such as opening a folder. They and
            // the user can change everything, so nothing read from the catalog before this counts.
            await Task.yield()
            guard let id = idsToRead.popLast() else {
                guard !itemsToFingerprint.isEmpty else { return }
                idsToRead = try findItemsToRead().reversed()
                continue
            }
            guard let item = try itemToRead(id) else {
                stopWaiting(for: [id])
                continue
            }
            // Before it is read, so that nothing the user does from now on is lost.
            itemsToFingerprint.remove(id)
            var waitsAgain = false
            defer { if !waitsAgain { writerWithoutRun.endDueReads(of: [id]) } }
            let current: RunConnection
            if let connection {
                current = connection
            } else {
                current = try await connectToRoot()
                connection = current
            }
            do {
                // One that can't be read says nothing about the others, because the
                // NAS has just answered.
                guard let fingerprint = try await readFingerprint(of: item, connection: current) else {
                    continue
                }
                if KnownFile(item).isOtherPhoto(than: fingerprint) {
                    try await takePhoto(inPlaceOf: item, connection: current)
                } else {
                    _ = try writerWithoutRun.saveFingerprint(fingerprint, of: item)
                }
            } catch is CatalogError {
                // Its file is read again too, because it can be another one by then. A catalog that goes on
                // refusing it must not have it read forever, so the second time it is left to the next check.
                waitsAgain = refusedIDs.insert(id).inserted
                if waitsAgain { itemsToFingerprint.insert(id) }
            }
        }
    }

    /// Reads an item's file, if it is still the one the catalog knows. Returns nil if
    /// it isn't or can't be read, and throws if the volume is gone.
    private func readFingerprint(
        of item: MediaItem,
        connection: RunConnection
    ) async throws -> ContentFingerprint? {
        guard let folder = try store.folder(id: item.folderID) else {
            return nil
        }
        let reading = try await read(
            ListedFile(of: item), in: folder, connection: connection, readsMedia: false, readsFingerprint: true
        )
        readFailures.note(reading, of: item.id)
        if reading.showsOtherFile { try listAgain(folder.id, using: writerWithoutRun) }
        return reading.fingerprint
    }

    /// How many waiting items to look through at once. `findTwins` takes twice as many, but it doesn't
    /// read their details, too. With 2,000, a step took 0.18 s in a debug build, and 0.3 s on a
    /// busy Mac. Nobody should wait for longer than 0.2 s.
    private static let waitingSearchSize = 1_000

    /// Looks through some of the waiting items, and leaves only those waiting that have to be read.
    private func findItemsToRead() throws -> [Int64] {
        let ids = Array(itemsToFingerprint.prefix(Self.waitingSearchSize))
        let dueIDs = try store.itemIDsWithDueRead(among: ids)
        let twinIDs = dueIDs.isEmpty
            ? [] : try store.itemIDsWithTwins(among: dueIDs.sorted(), includingCopies: true)
        let toRead = try store.mediaItems(ids: ids)
            .filter { !$0.isMissing && ($0.contentFingerprint == nil || twinIDs.contains($0.id)) }
            .map(\.id)
        stopWaiting(for: Set(ids).subtracting(toRead))
        return toRead
    }

    /// Returns an item as it is now that its turn has come, or nil if there is nothing to read
    /// anymore, for example because a check has read it meanwhile.
    private func itemToRead(_ id: Int64) throws -> MediaItem? {
        guard let item = try store.mediaItems(ids: [id]).first, !item.isMissing else { return nil }
        let isNeeded = try item.contentFingerprint == nil || store.itemIDsWithDueRead(among: [id]).contains(id)
        return isNeeded ? item : nil
    }

    private func stopWaiting(for ids: Set<Int64>) {
        itemsToFingerprint.subtract(ids)
        writerWithoutRun.endDueReads(of: ids)
    }

    /// Another photo is in the place of an item that has just got its first label or keyword. The
    /// user saw that one, so the item stands for it from now on, and its pictures are made anew.
    /// The catalog leaves the item as it is if it has got back something older meanwhile.
    private func takePhoto(inPlaceOf item: MediaItem, connection: RunConnection) async throws {
        guard let folder = try store.folder(id: item.folderID) else {
            return
        }
        let listed = ListedFile(of: item)
        // Its details have to be of the same file, so the fingerprint is read once more after them.
        let reading = try await read(
            listed, in: folder, connection: connection, readsMedia: true, readsFingerprint: true
        )
        guard let fingerprint = reading.fingerprint, KnownFile(item).isOtherPhoto(than: fingerprint) else {
            return
        }
        var changes = FoundChanges()
        await forgetPictures(of: item, in: &changes)
        // Where the catalog had this photo until now, another one is as well.
        for other in try store.presentItems(
            fileSize: item.fileSize, fingerprints: [fingerprint], afterID: 0, limit: batchSize
        ) where KnownFile(other).isSameFile(size: item.fileSize, modifiedAt: item.modifiedAt) {
            await forgetPictures(of: other, in: &changes)
        }
        // Nothing can change between this and the write, because there is no `await`.
        guard try store.itemIDsWithDueRead(among: [item.id]).contains(item.id) else {
            return
        }
        try save([
            MediaItemDraft(listed, as: reading, owner: nil, in: folder, dateAdded: clock.nowMilliseconds())
        ], using: writerWithoutRun)
        rememberedLookups.notePhotoLeft()
        changes.itemFolderIDs = [folder.id]
        sendFoundPhotos.yield(changes)
    }

    // MARK: - In a scheduled rescan

    /// How many folders to look through at once, so that a call that waits for this actor gets
    /// its turn soon. More don't make it faster (docs/benchmarks/keywords.md).
    static let folderSearchSize = 50

    /// Reads the fingerprints of items with a label or keywords before the rescan
    /// uses up its hashing limit for others. After giving way, it goes on with those
    /// that still have none and weren't tried yet. Returns false once the limit is used up.
    ///
    /// It doesn't look for changes. If another file is there by now, the item gets no
    /// fingerprint, and the check of its folder finds that out.
    func fingerprintAnnotatedItems(
        in folders: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        for batch in batches(of: folders.map(\.id), size: Self.folderSearchSize) {
            try await giveWay(run)
            guard try await fingerprint(
                store.annotatedItemIDsWithoutFingerprint(inFolders: batch),
                in: Set(batch), areLabeled: true, connection: connection, run: run, rescan: &rescan
            ) else { return false }
        }
        return true
    }

    /// The folders whose photos may be read for a fingerprint without looking at the folder.
    ///
    /// Also those that were never completely indexed, because the user abandoned that. No check
    /// lists them, but the photos they got hold up others of the same size until they are read
    /// (`waitsForFingerprint`). Those that wait for an index job are left to it.
    ///
    /// Folders with a recorded failure are left out. With `includingFailed`, those among them that
    /// were completely indexed before aren't: a check of all folders tries them again.
    func foldersToRead(among folders: [Folder], includingFailed: Bool = false) throws -> [Folder] {
        let waiting = try store.foldersWaitingForActiveJob()
        return folders.filter { folder in
            !folder.isMissing && !waiting.contains(folder.id)
                && (folder.failure == nil || includingFailed && folder.canBeRescanned)
        }
    }

    /// Reads the photos that still have no fingerprint, up to the hashing limit or until the daily
    /// check is due.
    /// Like `fingerprintAnnotatedItems`, it looks for no changes and lists nothing.
    ///
    /// First come those that hold up a label, then those with the size of a missing photo that
    /// one of them may be, or of a new one that waits to be compared with them. No label waits
    /// for the others. Those that can be copies are read before the rest, which follows in the
    /// order of the folders.
    ///
    /// - Parameter all: All folders, because a missing photo can be in any.
    func fingerprintWhatIsLeft(
        of all: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        let folders = try foldersToRead(among: all)
        guard try await readLeftOutTwins(connection: connection, run: run, rescan: &rescan),
              try await fingerprintAnnotatedItems(in: folders, connection: connection, run: run, rescan: &rescan)
        else { return }
        var sizes = try await missingSizes(in: all, run: run)
        var last: Int64 = 0
        while let size = try store.nextFileSizeToMatch(after: last) {
            try await giveWay(run)
            sizes.insert(size)
            last = size
        }
        guard try await fingerprintItems(
            ofSizes: sizes, in: folders, connection: connection, run: run, rescan: &rescan
        ) else { return }
        let folderIDs = Set(folders.map(\.id))
        guard try await fingerprintPossibleCopies(
            in: folderIDs, connection: connection, run: run, rescan: &rescan
        ) else { return }
        for batch in batches(of: folders.map(\.id), size: Self.folderSearchSize) {
            try await giveWay(run)
            guard try await fingerprint(
                store.itemIDsWithoutFingerprint(inFolders: batch),
                in: folderIDs, connection: connection, run: run, rescan: &rescan
            ) else { return }
        }
    }

    /// Reads the photos without a fingerprint that may be one of the missing ones. A check of all
    /// folders does this once it knows which are missing, so that it also recognizes those that
    /// the user has seen in their new folder before. The hashing limit is the same.
    func fingerprintPossibleMoves(
        of all: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        _ = try await fingerprintItems(
            ofSizes: missingSizes(in: all, run: run), in: foldersToRead(among: all, includingFailed: true),
            connection: connection, run: run, rescan: &rescan
        )
    }

    /// Reads the photos in `folders` that have one of these sizes and no fingerprint. Returns false
    /// once the limit is used up.
    func fingerprintItems(
        ofSizes sizes: Set<Int64>,
        in folders: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        let folderIDs = Set(folders.map(\.id))
        // 200 at once, because hundreds of thousands of photos can have the same size.
        for batch in batches(of: sizes.sorted(), size: 200) {
            try await giveWay(run)
            guard try await fingerprint(
                store.itemIDsWithoutFingerprint(fileSizes: batch),
                in: folderIDs, connection: connection, run: run, rescan: &rescan
            ) else { return false }
        }
        return true
    }

    /// The file sizes of the missing photos that a new one may be.
    func missingSizes(in folders: [Folder], run: RunToken) async throws -> Set<Int64> {
        var sizes: Set<Int64> = []
        // Missing folders too, because their photos may have moved.
        for batch in batches(of: folders.map(\.id), size: Self.folderSearchSize) {
            try await giveWay(run)
            sizes.formUnion(try store.missingFileSizesToMatch(inFolders: batch))
        }
        return sizes
    }

    /// Whether reading what is left would find something to do after `previous`: folders that may have got another
    /// name, which it looks at first (`compareRenamedFolders`), new photos of an opened folder, which may have a
    /// fingerprint already, or others without one. Reads
    /// only the catalog, and stops at the first photo. If there is none, that takes about a second
    /// with 3,500,000 photos, in short steps (docs/benchmarks/move-matching.md).
    func hasLeftToFingerprint(after previous: ScheduledRescan?) async throws -> Bool {
        if !foldersToCompare.isEmpty || !openedFileSizes.isEmpty || previous?.twins?.toRead.isEmpty == false {
            return true
        }
        let folderIDs = try foldersToRead(among: store.folders()).map(\.id)
        for batch in batches(of: folderIDs, size: Self.folderSearchSize) {
            await Task.yield()
            for ids in batches(of: try store.itemIDsWithoutFingerprint(inFolders: batch), size: batchSize) {
                if try store.mediaItems(ids: ids).contains(where: { previous?.hasFailed($0) != true }) {
                    return true
                }
            }
        }
        return false
    }

    /// Whether reading what is left may go on. It ends when the daily check is due.
    func hasTimeToRead(_ rescan: ScheduledRescan) -> Bool {
        rescan.readsUntil.map { clock.nowMilliseconds() < $0 } ?? true
    }

    /// Reads those of the items that are in `folderIDs` and weren't tried yet, several at once, and
    /// saves their fingerprints in the order of `ids`. Returns false once the limit is used up, or
    /// the daily check is due.
    ///
    /// - Parameter areLabeled: Whether these are photos with a label, a rating or keywords, which
    ///   are counted apart.
    func fingerprint(
        _ ids: [Int64],
        in folderIDs: Set<Int64>,
        areLabeled: Bool = false,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        for batch in batches(of: ids, size: batchSize) {
            var items = try store.mediaItems(ids: batch).makeIterator()
            var goesOn = true
            try await readFiles(atMost: { reader.maxReadsOfACheck }, connection: connection, run: run) { _ in
                while goesOn, let item = items.next() {
                    guard folderIDs.contains(item.folderID), !rescan.hasFailed(item) else { continue }
                    guard hasTimeToRead(rescan), rescan.takeHashAttempt() else {
                        goesOn = false
                        break
                    }
                    return FileToRead(
                        listed: ListedFile(of: item), folder: try folder(of: item),
                        readsMedia: false, readsFingerprint: true, context: item
                    )
                }
                return nil
            } use: { file, reading in
                // While one photo takes long, many others can be read. Saving them all in one go would
                // hold up calls that wait for this actor. No test misses this line: with today's
                // compiler, those get in before each use anyway. But nothing promises that.
                try await giveWay(run)
                readFailures.note(reading, of: file.context.id)
                if let fingerprint = reading.fingerprint {
                    _ = try currentWriter(for: run).saveFingerprint(fingerprint, of: file.context)
                } else {
                    rescan.recordHashFailure(of: file.context)
                    if reading.showsOtherFile { try listAgain(file.folder.id, using: currentWriter(for: run)) }
                }
                reportCheck(rescan.countPhoto(isLabeled: areLabeled), in: file.folder.path, run: run)
            }
            guard goesOn else { return false }
        }
        return true
    }
}
