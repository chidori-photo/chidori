import ChidoriDomain

/// Whole-library matching of provisional items with missing
/// items (decision 0017, section 4; issues #109 and #128).
extension CatalogIndexer {
    /// Runs one matching round over the whole library, and another one if that finds out
    /// that a twin is in the new place of a photo by now. Each time, a file has really changed.
    func matchAcrossLibrary(
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> MoveMatchSummary {
        var summary = MoveMatchSummary()
        while try await matchOnce(connection: connection, run: run, summary: &summary, rescan: &rescan) {}
        return summary
    }

    /// Runs one matching round. Returns whether it has to be repeated.
    ///
    /// Present items that still carry a matching fingerprint are looked up on
    /// the NAS first, so a copy stays a copy and a moved original becomes a
    /// missing candidate. Missing candidates are then paired with provisional
    /// items one-to-one, unless they turn out to be back (`lookUpOriginals`).
    ///
    /// Without a match, fingerprinted provisional items become ordinary ones.
    /// Nothing is cleared when another provisional item of the same size has
    /// not been hashed yet in this pass.
    ///
    /// The user can change labels meanwhile, so only the catalog decides whether
    /// they allow a match, in the transaction that makes it.
    ///
    /// Nearly all photos can be provisional, and thousands can have the same size. So
    /// it reads at most `batchSize` items at once, one file size after the other, and
    /// gives way before each read.
    private func matchOnce(
        connection: RunConnection,
        run: RunToken,
        summary: inout MoveMatchSummary,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        let missingIDs = try await itemsToFollow(rescan, run: run)
        var sizes = try await lookUpPresentItems(
            following: missingIDs, connection: connection, run: run, rescan: &rescan
        )
        rescan.twins?.followedIDs.formUnion(missingIDs)

        // Work from the catalog again after lookups may have changed items.
        var possible: [PossibleMatch] = []
        var unmatched: [MediaItem] = []
        for size in sizes.toMatch.subtracting(sizes.blocked).sorted() {
            guard let missing = try await missingItems(ofSize: size, run: run, rescan: rescan) else {
                continue
            }
            // Items with the same fingerprint follow each other, but the next read may go on
            // with the last one. So those items wait here until all of them are known.
            var items: [MediaItem] = []
            var isAtEnd = false
            while !isAtEnd {
                try await giveWay(run)
                guard try hasSameItems(ofSize: size, as: sizes) else {
                    break
                }
                let page = try store.itemsToMatch(fileSize: size, after: items.last, limit: batchSize)
                isAtEnd = page.count < batchSize
                items += page
                while let fingerprint = items.first?.contentFingerprint,
                      isAtEnd || fingerprint != items.last?.contentFingerprint {
                    let group = Array(items.prefix { $0.contentFingerprint == fingerprint })
                    items.removeFirst(group.count)
                    if let candidates = missing[fingerprint] {
                        possible.append(PossibleMatch(new: group, missing: candidates))
                    } else {
                        unmatched += group
                    }
                }
                if possible.count >= batchSize {
                    guard try await match(
                        possible, connection: connection, run: run, unmatched: &unmatched, sizes: &sizes,
                        summary: &summary, rescan: &rescan
                    ) else {
                        return true
                    }
                    possible = []
                }
                if unmatched.count >= batchSize {
                    try markCompared(unmatched, run: run, sizes: &sizes)
                    unmatched = []
                }
            }
        }
        guard try await match(
            possible, connection: connection, run: run, unmatched: &unmatched, sizes: &sizes,
            summary: &summary, rescan: &rescan
        ) else {
            return true
        }
        try markCompared(unmatched, run: run, sizes: &sizes)
        return false
    }

    /// How many matches with a label, rating or keyword are looked up and then saved together. More
    /// would need fewer lookups of folders that are gone and fewer connection checks. But a photo that
    /// comes back meanwhile isn't noticed, and if the check makes way, these lookups are lost.
    private static let matchesPerStep = 20

    /// Makes those matches that are really moves, and adds the other new items to `unmatched`.
    /// What can't be decided stays new. This is the only way to a match, whatever started it, so the
    /// last looks at the NAS belong here.
    ///
    /// Only a match that would move a label, rating or keyword needs them. If an item got one since
    /// it was read, the catalog refuses the match, and the next check looks.
    ///
    /// Returns false if a place had another photo than the catalog knew, or a folder is back.
    /// Then everything has to be compared anew.
    private func match(
        _ possible: [PossibleMatch],
        connection: RunConnection,
        run: RunToken,
        unmatched: inout [MediaItem],
        sizes: inout MatchingSizes,
        summary: inout MoveMatchSummary,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        for match in possible where !match.isForLabel {
            try await giveWay(run)
            try save(match, run: run, unmatched: &unmatched, sizes: &sizes, summary: &summary, rescan: &rescan)
        }
        // By folder, because each takes a connection check before and after.
        let labeled = possible.filter(\.isForLabel).sorted {
            ($0.missing[0].folderID, $0.missing[0].id) < ($1.missing[0].folderID, $1.missing[0].id)
        }
        for start in stride(from: 0, to: labeled.count, by: Self.matchesPerStep) {
            try await giveWay(run)
            let step = Array(labeled[start..<min(start + Self.matchesPerStep, labeled.count)])
            guard try await lookUpAndSave(
                step, connection: connection, run: run, unmatched: &unmatched, sizes: &sizes,
                summary: &summary, rescan: &rescan
            ) else {
                return false
            }
        }
        return true
    }

    /// Makes a few matches that would move a label, rating or keyword, after looking everywhere where
    /// that could be wrong: in the places of twins, which the missing photo may have taken unnoticed,
    /// in the new place, and last in the old one. Nothing is read between that and saving them.
    ///
    /// Returns the same as `match`.
    private func lookUpAndSave(
        _ step: [PossibleMatch],
        connection: RunConnection,
        run: RunToken,
        unmatched: inout [MediaItem],
        sizes: inout MatchingSizes,
        summary: inout MoveMatchSummary,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        guard try await readTwins(
            of: step.compactMap { $0.move?.missing.id },
            connection: connection, run: run, rescan: &rescan, sizes: &sizes
        ).isEmpty else {
            return false
        }
        var inNewPlace: [PossibleMatch] = []
        // The name lets `continue` go on with the next match from inside the inner loop.
        matches: for match in step {
            // All of them, because one that has moved on doesn't make the others ambiguous.
            for new in match.new {
                switch try await lookUpNewPlace(
                    of: new, isOnlyOne: match.new.count == 1, connection: connection, run: run,
                    rescan: &rescan, sizes: &sizes
                ) {
                case .unchanged: break
                case .changed:
                    rescan.changes.itemFolderIDs.insert(new.folderID)
                    return false
                case .gone, .unknown:
                    continue matches
                }
            }
            inNewPlace.append(match)
        }
        guard let originals = try await lookUpOriginals(
            of: inNewPlace, connection: connection, run: run, rescan: &rescan
        ) else {
            return false
        }
        for match in inNewPlace {
            switch match.move.map({ originals[$0.missing.id] ?? .unknown }) {
            case .gone, nil:
                try save(match, run: run, unmatched: &unmatched, sizes: &sizes, summary: &summary, rescan: &rescan)
            case .inPlace: unmatched += match.new
            case .unknown: break
            }
        }
        return true
    }

    /// Saves a match if it is a move and the catalog allows it. Otherwise, its new items have been
    /// compared, unless one of its items got a label since: then they stay new, because nothing
    /// was looked up for that.
    private func save(
        _ match: PossibleMatch,
        run: RunToken,
        unmatched: inout [MediaItem],
        sizes: inout MatchingSizes,
        summary: inout MoveMatchSummary,
        rescan: inout ScheduledRescan
    ) throws {
        let size = match.new[0].fileSize
        guard try hasSameItems(ofSize: size, as: sizes) else {
            return
        }
        let isAdopted = try countingChanges(of: [size], in: &sizes) {
            try adopt(match, run: run, summary: &summary, rescan: &rescan)
        }
        if !isAdopted, match.isForLabel || match.move == nil {
            unmatched += match.new
        }
    }

    /// Finds out whether a new photo is still in its place, right before a label or keyword
    /// moves there. Its fingerprint may be from an earlier check, and a twin can have taken
    /// the place since. Reads nothing if it has no twin.
    ///
    /// If there are several new photos with this fingerprint, they are twins of each other as
    /// well: only one of them may still have the photo.
    private func lookUpNewPlace(
        of new: MediaItem,
        isOnlyOne: Bool,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws -> PresentItemLookup {
        guard try !store.itemIDsWithTwins(among: [new.id], includingCopies: !isOnlyOne).isEmpty else {
            return .unchanged
        }
        return try await probePresentItem(
            new, readsFingerprint: true, connection: connection, run: run, rescan: &rescan, sizes: &sizes
        )
    }

    /// Makes new items ordinary that were compared but found no match.
    ///
    /// Pass all items with the same fingerprint at once. If chidori quit after only one of
    /// two copies became ordinary, the other would be the only new one next time, and
    /// could get the label of a missing photo that may as well be the first.
    ///
    /// The same would happen if another copy got its fingerprint after these were compared.
    /// They may have waited here while other sizes were read, so this asks once more, and
    /// leaves out all items of a size that changed. They stay new until the next round.
    private func markCompared(_ compared: [MediaItem], run: RunToken, sizes: inout MatchingSizes) throws {
        let unchangedSizes = try Set(compared.map(\.fileSize)).filter { try hasSameItems(ofSize: $0, as: sizes) }
        let items = compared.filter { unchangedSizes.contains($0.fileSize) }
        guard !items.isEmpty else {
            return
        }
        let drafts = try items.map {
            try MediaItemDraft(
                unchanged: $0,
                path: $0.path,
                otherName: $0.otherName,
                contentFingerprint: $0.contentFingerprint
            )
        }
        try countingChanges(of: unchangedSizes, in: &sizes) {
            try currentWriter(for: run).upsertMediaItems(drafts)
        }
    }

    /// Returns the missing items of a size that a new one may be, by fingerprint, or nil if
    /// the size has to wait for a new item without a fingerprint.
    private func missingItems(
        ofSize size: Int64,
        run: RunToken,
        rescan: ScheduledRescan
    ) async throws -> [ContentFingerprint: [MediaItem]]? {
        var missing: [ContentFingerprint: [MediaItem]] = [:]
        var lastID: Int64? = 0
        while let afterID = lastID {
            let page = try await items(ofSize: size, afterID: afterID, run: run)
            lastID = page.count < batchSize ? nil : page.last?.id
            for item in page {
                if try waitsForFingerprint(item, rescan) {
                    return nil
                }
                if item.isMissing, item.canBeMatched, let fingerprint = item.contentFingerprint {
                    missing[fingerprint, default: []].append(item)
                }
            }
        }
        return missing
    }

    /// Reads the next items of a size, after giving way.
    private func items(ofSize size: Int64, afterID: Int64, run: RunToken) async throws -> [MediaItem] {
        try await giveWay(run)
        return try store.mediaItems(fileSize: size, afterID: afterID, limit: batchSize)
    }

    /// Whether this is a new item without a fingerprint that nobody has tried to read yet.
    /// It could be the same photo as others of its size, so they wait for it.
    ///
    /// Not if indexing its folder failed before it was ever finished, because then nothing reads it
    /// (`foldersToRead`), maybe for good. If it is an identical copy, nobody notices, and a label can
    /// go to the other one. A folder that failed only later is read by the next check of all folders.
    private func waitsForFingerprint(_ item: MediaItem, _ rescan: ScheduledRescan) throws -> Bool {
        guard item.isProvisional, !item.isMissing, item.contentFingerprint == nil, !rescan.hasFailed(item) else {
            return false
        }
        guard let folder = try store.folder(id: item.folderID) else { return true }
        return folder.failure == nil || !folder.wasNeverFinished
    }

    /// Lets waiting calls run, such as opening a folder, and ends this run if one
    /// of them took over. An actor runs nothing else until its current call
    /// suspends, so a long loop without an `await` would hold up everything.
    func giveWay(_ run: RunToken) async throws {
        await Task.yield()
        try checkCanContinue(run)
    }

    /// Lets the only missing candidate take over the only new item. Returns whether
    /// it did.
    private func adopt(
        _ match: PossibleMatch,
        run: RunToken,
        summary: inout MoveMatchSummary,
        rescan: inout ScheduledRescan
    ) throws -> Bool {
        guard let (missing, provisional, candidate) = match.move else {
            return false
        }
        let adopted = try currentWriter(for: run).applyRenameMoveAdoptions(
            markingMissingIDs: [],
            adoptions: [RenameMoveAdoption(
                item: candidate, removeProvisionalID: provisional.id, mayMoveAnnotations: match.isForLabel
            )]
        )
        guard !adopted.isEmpty else {
            return false
        }
        summary.destinationFolderByProvisionalKey[provisional.path.canonicalKey] = provisional.folderID
        summary.originalFolderByItemID[missing.id] = missing.folderID
        rescan.changes.itemFolderIDs.formUnion([provisional.folderID, missing.folderID])
        rescan.changes.replacedItems[provisional.id] = candidate
        rescan.recordMove(of: missing.id, from: missing.folderID, to: provisional)
        // A missing folder is only shown while it has items.
        if try store.folder(id: missing.folderID)?.isMissing == true {
            rescan.changes.hasFolderChanges = true
        }
        return true
    }

    /// The file sizes that one matching round works on, and what it knows about them.
    private struct MatchingSizes {
        /// Sizes of new items with a fingerprint.
        var toMatch: Set<Int64> = []
        /// Sizes that wait for the next round.
        var blocked: Set<Int64> = []
        /// How many items to match each size had during the lookups, corrected by what this
        /// round changed itself.
        var itemCounts: [Int64: Int] = [:]
        /// The twins of missing items that this round has read. Thousands of photos can be twins of
        /// each other, and each match asks for its twins.
        var readTwinIDs: Set<Int64> = []
    }

    /// How many twins one round reads for photos that went missing. The next checks read the
    /// others with their folders (`findTwins`).
    private static let maxTwinsToRead = 1_000

    /// Whether nobody else has added items to match of this size since the lookups.
    ///
    /// Whenever matching gives way, `readFingerprints` can save the fingerprint of a photo
    /// that the user has just labeled. Nothing like it was looked up on the NAS, so its
    /// size has to wait for the next round. Ask again after each `await`.
    private func hasSameItems(ofSize size: Int64, as sizes: MatchingSizes) throws -> Bool {
        try store.countOfItemsToMatch(fileSize: size) == sizes.itemCounts[size, default: 0]
    }

    /// Runs `write` and corrects the counts of these sizes by what it changed. Nothing else
    /// can run meanwhile, because it has no `await`.
    private func countingChanges<Value>(
        of changed: Set<Int64>, in sizes: inout MatchingSizes, _ write: () throws -> Value
    ) throws -> Value {
        for size in changed {
            sizes.itemCounts[size, default: 0] -= try store.countOfItemsToMatch(fileSize: size)
        }
        let value = try write()
        for size in changed {
            sizes.itemCounts[size, default: 0] += try store.countOfItemsToMatch(fileSize: size)
        }
        return value
    }

    /// Looks up present items that have the same fingerprint as a new one. A moved photo
    /// whose source folder hasn't been scanned yet still counts as present, but
    /// is gone from the NAS.
    ///
    /// A photo with a label or keywords has a fingerprint right away, so it may have moved while it was
    /// provisional itself. If another provisional item has the same one, that may be
    /// its new place, and it is looked up as well.
    ///
    /// Another photo may be in the place of one that is looked up. It is new there, so
    /// everything like it is looked up as well, and so on. Otherwise, matching would take it
    /// for a photo it has never seen, or for a missing copy, although it was only moved
    /// (issue #479). This ends, because a place leads further only once, unless its photo is
    /// replaced again meanwhile.
    ///
    /// The photos `missingIDs` with a label or keywords left their places during this check.
    /// Each may be in the place of a twin, where nothing seems to have changed. So their twins
    /// are read as well. One that only turns out to have left here needs that less, because it
    /// was looked up for a new photo with the same content.
    ///
    /// Returns the sizes for which that was done. Sizes for which it can't be decided are
    /// blocked, and so are those with a new item that has no fingerprint yet. It could get
    /// one before its size is matched (`readFingerprints`), and nothing like it was looked up.
    /// The counts show whether that happened to any other item.
    private func lookUpPresentItems(
        following missingIDs: [Int64],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> MatchingSizes {
        var sizes = MatchingSizes()
        var present: [MediaItem] = []
        var lastSize: Int64 = 0
        // Empty files are never provisional, so no size is 0.
        while let size = try store.nextFileSizeToMatch(after: lastSize) {
            lastSize = size
            sizes.toMatch.insert(size)
            sizes.itemCounts[size] = try store.countOfItemsToMatch(fileSize: size)
            present += try await itemsToLookUp(ofSize: size, run: run, rescan: rescan, sizes: &sizes)
        }
        var found = try await lookUp(present, connection: connection, run: run, rescan: &rescan, sizes: &sizes)
        found.formUnion(try await readTwins(
            of: missingIDs, connection: connection, run: run, rescan: &rescan, sizes: &sizes
        ))
        while !found.isEmpty {
            found = try await lookUpItems(
                like: found, connection: connection, run: run, rescan: &rescan, sizes: &sizes
            )
        }
        return sizes
    }

    /// Reads the twins that a check of all folders had to leave out at its limit, where their
    /// folders weren't listed anymore. Returns false once it has to end. What turns out
    /// to be in their places is matched at the end of the rescan.
    func readLeftOutTwins(
        connection: RunConnection, run: RunToken, rescan: inout ScheduledRescan
    ) async throws -> Bool {
        var ids = (rescan.twins?.toRead.sorted() ?? []).makeIterator()
        var goesOn = true
        try await lookAtPlaces(connection: connection, run: run) { unusedCount in
            while goesOn, rescan.isLimitDecided(before: unusedCount), let id = ids.next() {
                try await giveWay(run)
                // `decide` counts the read. At the limit, `takeHashAttempt` only notes that.
                guard hasTimeToRead(rescan),
                      rescan.hashAttempts < rescan.hashingLimit || rescan.takeHashAttempt() else {
                    goesOn = false
                    break
                }
                if let item = try store.mediaItems(ids: [id]).first, !item.isMissing {
                    return try place(of: item, readsFingerprint: true)
                }
                rescan.recordRead(ofTwin: id)
            }
            return nil
        } use: { place, content in
            var sizes = MatchingSizes()
            if case .changed = try await decide(
                about: place, content, connection: connection, run: run, rescan: &rescan, sizes: &sizes
            ) {
                rescan.changes.itemFolderIDs.insert(place.item.folderID)
            }
            rescan.recordRead(ofTwin: place.item.id)
        }
        return goesOn
    }

    /// Reads the present twins of missing items that this round hasn't read yet. Returns the
    /// fingerprints of the photos that turned out to be in their places.
    ///
    /// A twin that can't be read holds up nothing, because that may be so for good.
    private func readTwins(
        of missingIDs: [Int64],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws -> Set<ContentFingerprint> {
        var twinIDs: Set<Int64> = []
        for batch in batches(of: missingIDs, size: batchSize) where twinIDs.count <= Self.maxTwinsToRead {
            try await giveWay(run)
            // One more, to know whether some are left out.
            twinIDs.formUnion(try store.presentTwinIDs(ofMissingItems: batch, limit: Self.maxTwinsToRead + 1))
        }
        if twinIDs.count > Self.maxTwinsToRead {
            rescan.hasLeftOutTwins = true
        }
        // Sorted, so that which ones are left out doesn't depend on the order of a set.
        let idsToRead = twinIDs.sorted().prefix(Self.maxTwinsToRead).filter { !sizes.readTwinIDs.contains($0) }
        sizes.readTwinIDs.formUnion(idsToRead)
        var found: Set<ContentFingerprint> = []
        for batch in batches(of: idsToRead, size: batchSize) {
            found.formUnion(try await lookUp(
                try store.mediaItems(ids: batch),
                areTwinsOfMissingItems: true,
                connection: connection,
                run: run,
                rescan: &rescan,
                sizes: &sizes
            ))
        }
        return found
    }

    /// Looks up the present items with the fingerprints of photos that were just found, also
    /// those that were looked up before, because they may have moved since. Returns the
    /// fingerprints that this leads to.
    ///
    /// It reads nothing else of these sizes, since many photos can have the same one. So it
    /// doesn't notice new items without a fingerprint. Matching does (`missingItems`), and if
    /// one gets its fingerprint before that, the count of its size is wrong (`hasSameItems`).
    private func lookUpItems(
        like found: Set<ContentFingerprint>,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws -> Set<ContentFingerprint> {
        var next: Set<ContentFingerprint> = []
        for (size, fingerprints) in Dictionary(grouping: found, by: \.fileSize).sorted(by: { $0.key < $1.key }) {
            for start in stride(from: 0, to: fingerprints.count, by: batchSize) {
                let some = Array(fingerprints[start..<min(start + batchSize, fingerprints.count)])
                var lastID: Int64? = 0
                while let afterID = lastID {
                    try await giveWay(run)
                    let page = try store.presentItems(
                        fileSize: size, fingerprints: some, afterID: afterID, limit: batchSize
                    )
                    lastID = page.count < batchSize ? nil : page.last?.id
                    // Each page is looked up before the next one is read, so that a photo
                    // with very many copies doesn't fill the memory.
                    next.formUnion(try await lookUp(
                        itemsLikeNewOnes(in: page),
                        connection: connection,
                        run: run,
                        rescan: &rescan,
                        sizes: &sizes
                    ))
                }
            }
        }
        return next
    }

    /// Returns the items of a size that count as present and have the same fingerprint as
    /// a new one. Blocks the size if a new item has no fingerprint yet.
    private func itemsToLookUp(
        ofSize size: Int64,
        run: RunToken,
        rescan: ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws -> [MediaItem] {
        var present: [MediaItem] = []
        var lastID: Int64? = 0
        while let afterID = lastID {
            let page = try await items(ofSize: size, afterID: afterID, run: run)
            lastID = page.count < batchSize ? nil : page.last?.id
            if try page.contains(where: { try waitsForFingerprint($0, rescan) }) {
                sizes.blocked.insert(size)
            }
            present += try itemsLikeNewOnes(in: page)
        }
        return present
    }

    /// Returns those of `items` that count as present and have the same fingerprint as a
    /// new one.
    private func itemsLikeNewOnes(in items: [MediaItem]) throws -> [MediaItem] {
        let known = items.filter { !$0.isMissing && $0.canBeMatched }
        guard !known.isEmpty else {
            return []
        }
        let newItemCounts = try store.countsOfItemsToMatch(known.compactMap(\.contentFingerprint))
        return known.filter { item in
            let count = item.contentFingerprint.flatMap { newItemCounts[$0] } ?? 0
            // A provisional one is counted itself.
            return count > (item.isProvisional ? 1 : 0)
        }
    }

    /// Looks up these items on the NAS and saves what changed. Returns the fingerprints of
    /// other files that are in their places now.
    ///
    /// A listing says nothing about a twin, so the fingerprint is read of each item with a
    /// label or keywords that has one, and of all if `areTwinsOfMissingItems` is true. Here
    /// copies count too: the new photo with the same fingerprint may be the item's own, and a
    /// photo that the catalog has never seen may be in its place.
    private func lookUp(
        _ present: [MediaItem],
        areTwinsOfMissingItems: Bool = false,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws -> Set<ContentFingerprint> {
        var found: Set<ContentFingerprint> = []
        var goneItems: [MediaItem] = []
        var idsToRead = Set(areTwinsOfMissingItems ? present.map(\.id) : [])
        if !areTwinsOfMissingItems {
            // Nothing of a blocked size is decided in this round, so nothing is read for it.
            let labeled = present.filter { $0.isAnnotated && !sizes.blocked.contains($0.fileSize) }
            for batch in batches(of: labeled.map(\.id), size: batchSize) {
                try await giveWay(run)
                idsToRead.formUnion(try store.itemIDsWithTwins(among: batch, includingCopies: true))
            }
        }
        var items = present.makeIterator()
        try await lookAtPlaces(connection: connection, run: run) { _ in
            try items.next().map { try place(of: $0, readsFingerprint: idsToRead.contains($0.id)) }
        } use: { place, content in
            let item = place.item
            switch try await decide(
                about: place, content, connection: connection, run: run, rescan: &rescan, sizes: &sizes
            ) {
            case .unchanged: break
            case .changed(let newSize, let fingerprint):
                rescan.changes.itemFolderIDs.insert(item.folderID)
                // The other file that is there now may be a missing photo.
                sizes.toMatch.insert(newSize)
                if let fingerprint {
                    found.insert(fingerprint)
                }
            case .gone: goneItems.append(item)
            case .unknown:
                // A twin of a missing photo is no candidate itself, so nothing waits for it.
                if !areTwinsOfMissingItems {
                    sizes.blocked.insert(item.fileSize)
                }
            }
        }
        // A missing file is only marked missing after its own lookup and a
        // connection check before and after (decision 0016).
        for (folderID, items) in Dictionary(grouping: goneItems, by: \.folderID).sorted(by: { $0.key < $1.key }) {
            var confirmedIDs: Set<Int64> = []
            if let folder = try store.folder(id: folderID) {
                confirmedIDs = Set(try await confirm(
                    Absence(items: items),
                    in: folder,
                    connection: connection,
                    run: run
                ).items.map(\.id))
                try countingChanges(of: Set(items.map(\.fileSize)), in: &sizes) {
                    try currentWriter(for: run).markMediaItemsMissing(ids: confirmedIDs.sorted())
                }
                if !confirmedIDs.isEmpty {
                    rescan.changes.itemFolderIDs.insert(folderID)
                }
                for item in items where confirmedIDs.contains(item.id) {
                    rescan.record(.missing(itemID: item.id, place: item.path.canonicalKey), in: folderID)
                }
            }
            for item in items where !confirmedIDs.contains(item.id) {
                sizes.blocked.insert(item.fileSize)
            }
        }
        return found
    }

    private enum PresentItemLookup {
        case unchanged
        case gone
        /// Another file is there, which has this size, or the item had no fingerprint yet.
        /// The fingerprint is nil if it couldn't be read.
        case changed(fileSize: Int64, fingerprint: ContentFingerprint?)
        case unknown
    }

    /// An item that still counts as present, whose place is looked up on the NAS.
    private struct Place: Sendable {
        let item: MediaItem
        let folder: Folder
        /// Whether to read its file, also if nothing seems to have changed.
        let readsFingerprint: Bool
    }

    /// What the NAS says about a place.
    private enum PlaceContent: Sendable {
        /// Nothing, or something else than a file.
        case nothing
        /// It doesn't say how large the file is or when it was changed.
        case unknownFile
        /// The lookup failed. That may be an outage.
        case failure
        /// `reading` is nil if there was no reason to read it.
        case file(FileEntry, ListedFile, reading: FileReading?)
    }

    /// Looks up an item that still counts as present on the NAS.
    private func probePresentItem(
        _ item: MediaItem,
        readsFingerprint: Bool,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws -> PresentItemLookup {
        var items = [item].makeIterator()
        var result = PresentItemLookup.unknown
        try await lookAtPlaces(connection: connection, run: run) { _ in
            try items.next().map { try place(of: $0, readsFingerprint: readsFingerprint) }
        } use: { place, content in
            result = try await decide(
                about: place, content, connection: connection, run: run, rescan: &rescan, sizes: &sizes
            )
        }
        return result
    }

    private func place(of item: MediaItem, readsFingerprint: Bool) throws -> Place {
        Place(item: item, folder: try folder(of: item), readsFingerprint: readsFingerprint)
    }

    /// Looks up places on the NAS and reads what is there if that is needed, several at once
    /// (`readTogether`).
    private func lookAtPlaces(
        connection: RunConnection,
        run: RunToken,
        next: (_ unusedCount: Int) async throws -> Place?,
        use: (Place, PlaceContent) async throws -> Void
    ) async throws {
        let (fileSystem, decoder, contentHasher, reader) = (fileSystem, decoder, contentHasher, reader)
        let mountPath = connection.mount.path
        try await readTogether(atMost: { reader.maxReadsOfACheck }, connection: connection, run: run) { unusedCount in
            try await next(unusedCount).map { .read($0) }
        } read: { place in
            let (item, folder) = (place.item, place.folder)
            let absolutePath = Self.absolutePath(mountPath: mountPath, relative: item.path)
            let entry: FileEntry?
            do {
                entry = try await reader.read { try fileSystem.entry(atPath: absolutePath) }
            } catch FileSystemError.unavailable {
                throw IndexingError.volumeDisconnected(folderID: folder.id)
            } catch where error is FileSystemError || error is NASReadError {
                return PlaceContent.failure
            }
            guard let entry, entry.kind == .regularFile else {
                return .nothing
            }
            guard let file = ListedFile(entry, path: item.path, otherName: item.otherName) else {
                return .unknownFile
            }
            guard file.isFile(of: item), place.readsFingerprint
                    || KnownFile(item).needsProof(ofFileModifiedAt: file.modifiedAt, hasTwin: false) else {
                return .file(entry, file, reading: nil)
            }
            return .file(entry, file, reading: try await Self.read(
                file, atPath: absolutePath, in: folder, readsMedia: false, readsFingerprint: true,
                ffprobe: .required, decoder: decoder, contentHasher: contentHasher, reader: reader
            ))
        } folderInDoubt: { place, content in
            if case .file(_, _, reading: let reading?) = content, reading.needsConnectionCheck {
                place.folder
            } else {
                nil
            }
        } isCheckedByUse: { _, content in
            // `decide` does that. Other files of the folder will do then, such as one that was just read.
            if case .failure = content { true } else { false }
        } use: { place, content in
            if case .file(_, let file, reading: let reading?) = content, reading.showsThatNASAnswers(file) {
                connection.readFiles.add(file.path)
            }
            try await use(place, content)
        }
    }

    /// Compares an item with what the NAS says about its place, and saves what changed.
    private func decide(
        about place: Place,
        _ content: PlaceContent,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws -> PresentItemLookup {
        let (item, folder) = (place.item, place.folder)
        let entry: FileEntry
        let looksUnchanged: Bool
        switch content {
        case .nothing:
            return .gone
        case .unknownFile:
            return .unknown
        case .failure:
            // One slow or unreadable file doesn't mean that the NAS is gone. If
            // another file can be read, only this one stays undecided.
            try await requireConnection(connection, after: folder, absence: Absence(items: [item]))
            return .unknown
        case .file(let found, let file, let reading):
            entry = found
            looksUnchanged = file.isFile(of: item)
            guard looksUnchanged else { break }
            guard let reading else {
                return .unchanged
            }
            rescan.countRead()
            guard let fingerprint = reading.fingerprint else {
                return .unknown
            }
            guard item.contentFingerprint != nil else {
                try countingChanges(of: [item.fileSize], in: &sizes) {
                    _ = try currentWriter(for: run).saveFingerprint(fingerprint, of: item)
                }
                return .changed(fileSize: item.fileSize, fingerprint: fingerprint)
            }
            if fingerprint == item.contentFingerprint {
                return .unchanged
            }
        }
        // Another file is there. The catalog may let the item go missing for it.
        let comparison = try compare([entry], with: folder)
        guard let listed = comparison.listedFiles.first else {
            return .unknown
        }
        rescan.countRead()
        if looksUnchanged { await forgetPictures(item) }
        let reading = try await read(
            listed, in: folder, connection: connection, readsMedia: true, readsFingerprint: true,
            rescan: &rescan
        )
        if reading.fingerprint == nil,
           looksUnchanged || comparison.isInDoubt(listed, as: comparison.item(for: listed)) {
            return .unknown
        }
        let owner = comparison.item(for: listed, fingerprint: reading.fingerprint)
        let draft = try MediaItemDraft(
            listed, as: reading, owner: owner, in: folder, dateAdded: clock.nowMilliseconds()
        )
        try countingChanges(of: [item.fileSize, listed.fileSize], in: &sizes) {
            try currentWriter(for: run).upsertMediaItems([draft])
        }
        for found in FolderCheckFindings.found(
            at: item.path.canonicalKey, replacing: comparison.presentItem(named: listed), by: owner
        ) {
            rescan.record(found, in: folder.id)
        }
        return .changed(fileSize: listed.fileSize, fingerprint: reading.fingerprint)
    }
}
