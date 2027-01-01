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
        // Places and photos together, and only now: if this was interrupted, neither has had its one check yet.
        if !rescan.unknownPlaces.waitingSince.isEmpty { earlierUnknownPlaces.add(rescan.unknownPlaces) }
        // The next check looks everywhere again. Only one that was interrupted goes on with these.
        rememberedLookups.forget()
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
    ///
    /// In a library that got its first index not long ago, hundreds of thousands of sizes wait for a photo
    /// without a fingerprint, for weeks. It goes past them (`SizeToMatch`), unless there is a place to look up.
    /// To find that out, the catalog reads about `batchSize` items at once too.
    ///
    /// It looks up a few sizes and saves what that shows, and only then the next ones. So if the user
    /// opens a folder meanwhile, that is done. Only what moves a label, rating or keyword waits until
    /// all sizes were looked up: the place of any photo can have a second file like the new one, and
    /// then the new one may be a copy. What an interrupted round has looked up still counts as long as
    /// it can't be wrong for that (`RememberedLookups`).
    ///
    /// A check of all folders has asked them for their times before. Where those show that a photo can't
    /// have moved to the place of a new one, it isn't looked up (`SkippedLookups`), unless a label,
    /// rating or keyword is about to move. Neither is any photo of a size that has to wait (`canWaitForLookup`).
    private func matchOnce(
        connection: RunConnection,
        run: RunToken,
        summary: inout MoveMatchSummary,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        let missingIDs = try await itemsToFollow(rescan, run: run)
        rememberedLookups.beginRound()
        var sizes = MatchingSizes()
        var present: [MediaItem] = []
        // The sizes after those that an interrupted round was at, and then the others. So it needn't read
        // thousands of sizes from the catalog once more before it gets on. No size is 0, because empty
        // files are never provisional.
        let start = rememberedLookups.lastSize
        for (first, end) in [(start, Int64.max), (0, start)] {
            var last = first
            while last < end {
                try await giveWay(run)
                // A photo that couldn't be read holds up nothing, and the catalog doesn't know of it. So it
                // stops at such a size, or what it found out about the ones after that would be lost.
                let failedSize = rescan.failedFiles.nextSize(after: last)
                let bound = min(end, failedSize ?? end)
                let next = try store.nextFileSizesToMatch(
                    after: last, through: bound, limit: batchSize - sizes.toMatch.count, itemLimit: batchSize)
                if next.isEmpty { last = bound }
                // Only the last one can be a size that is read. While that happens, a photo of the sizes
                // after it can get its fingerprint, so the catalog is asked for those only then.
                for size in next {
                    last = size.fileSize
                    sizes.toMatch.insert(last)
                    if size.hasToWait, last != failedSize {
                        // Nothing about it is looked up or decided, so nothing is read of it.
                        sizes.blocked.insert(last)
                    } else {
                        sizes.itemCounts[last] = try store.countOfItemsToMatch(fileSize: last)
                        present += try await itemsToLookUp(ofSize: last, run: run, rescan: rescan, sizes: &sizes)
                    }
                    if present.count >= lookupsPerStep || sizes.toMatch.count >= batchSize {
                        rememberedLookups.lastSize = last
                        guard try await lookUpAndMatch(
                            present, connection: connection, run: run, sizes: &sizes, summary: &summary,
                            rescan: &rescan
                        ) else {
                            return true
                        }
                        present = []
                    }
                }
            }
        }
        // An interrupted round may have finished with the new photos like some places. They still belong
        // to this one: a photo whose label waits can have moved there since.
        for batch in batches(of: rememberedLookups.placesNotLookedUpInThisRound, size: batchSize) {
            try await giveWay(run)
            present += try store.mediaItems(ids: batch).filter { !$0.isMissing }
        }
        guard try await lookUpAndMatch(
            present, connection: connection, run: run, sizes: &sizes, summary: &summary, rescan: &rescan
        ) else {
            return true
        }
        if !sizes.withLabels.isEmpty {
            try await makeUpForSkipped(connection: connection, run: run, rescan: &rescan, sizes: &sizes)
        }
        sizes.areAllLookedUp = true
        sizes.toMatch.formUnion(sizes.withLabels)
        guard try await matchSizes(
            connection: connection, run: run, sizes: &sizes, summary: &summary, rescan: &rescan
        ) else {
            return true
        }
        try await followMissingItems(missingIDs, connection: connection, run: run, rescan: &rescan, sizes: &sizes)
        guard try await matchSizes(
            connection: connection, run: run, sizes: &sizes, summary: &summary, rescan: &rescan
        ) else {
            return true
        }
        if sizes.hasLeftOutWaiting, rescan.unknownPlaces.itemIDs.isEmpty { sizes.needsAnotherRound = true }
        if sizes.needsNewLookups { rememberedLookups.demandNewLookups() }
        guard sizes.needsNewLookups || sizes.needsAnotherRound else { return false }
        rememberedLookups.demandNewAnswers(lookingUpInstead: sizes.hasNewsSinceFoldersWereAsked)
        return true
    }

    /// Before a label, rating or keyword moves, makes sure of the photos that weren't looked up because of
    /// their folders' times, or because their sizes have to wait. Those like a photo whose label is about to
    /// move are looked up after all. The folders of the others are asked, also if they were before: since then, a
    /// photo can have been moved over one of them, and then a new one that looks like it may be a copy. If one
    /// says another time now, all photos in it are looked up: that labeled photo can as well be in the place of
    /// one that is like no new photo.
    ///
    /// The Mac can still have a folder's time from before that. So it waits first, until all answers are from
    /// after the labeled photos were found gone (`waitUntilFoldersTell`). A change after that can't be the move
    /// of a photo that was gone already. What turns up only later isn't decided in this round (`canDecide`).
    ///
    /// If that happened, the next round looks up the photos also where a folder says its stored time
    /// (`RememberedLookups.looksUpInsteadOfBelieving`). It still asks, but only to find more to look up.
    private func makeUpForSkipped(
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws {
        // One that an interrupted round has begun to look through isn't asked again, or a large folder would
        // begin anew each time.
        let folderIDs = rememberedLookups.foldersToAskAgain.union(
            sizes.skipped.itemIDs.keys.filter { rememberedLookups.placesInChangedFolders[$0] == nil }
        ).sorted()
        guard let folderID = folderIDs.first ?? rememberedLookups.placesInChangedFolders.keys.first else { return }
        try await waitUntilFoldersTell(
            about: sizes.labeledFingerprints, folderID: folderID, connection: connection, run: run)
        // Not before the wait: the Mac could still say that one of them is there.
        try await follow(
            sizes.labeledFingerprints.intersection(sizes.skipped.fingerprints),
            connection: connection, run: run, rescan: &rescan, sizes: &sizes
        )
        let askedAt = clock.awakeTime()
        let believesFolders = !rememberedLookups.looksUpInsteadOfBelieving
        if believesFolders { sizes.noteFoldersAsked(at: askedAt) }
        var folders: [Folder] = []
        for ids in batches(of: folderIDs, size: batchSize) {
            try await giveWay(run)
            folders += try ids.compactMap { try store.folder(id: $0) }
        }
        var idsToLookUp: [Int64] = []
        try await askAgain(folders, connection: connection, run: run) { folder, isUnchanged in
            let ids = sizes.skipped.itemIDs.removeValue(forKey: folder.id) ?? []
            guard isUnchanged else {
                rememberedLookups.noteAsked(folder.id, placesToLookUp: try store.mediaItemIDs(inFolder: folder.id))
                return
            }
            guard believesFolders else {
                idsToLookUp += ids
                rememberedLookups.noteAsked(folder.id)
                return
            }
            // If the check makes way before the label has moved, the next part needn't ask again. If it does
            // so in here, this round ends before anything moves, and the next one begins with all lookups anew
            // but those remembered by then.
            for batch in batches(of: ids, size: batchSize) {
                try await giveWay(run)
                for item in try store.mediaItems(ids: batch) {
                    rememberedLookups.remember(
                        item, readingFingerprint: false, becauseFolderSaidSoAt: askedAt,
                        onlyWhileSizeWaits: sizes.blocked.contains(item.fileSize))
                }
            }
            rememberedLookups.noteAsked(folder.id)
        }
        // Nothing is left of folders that are gone from the catalog.
        sizes.skipped.itemIDs = [:]
        // What was looked up before the wait doesn't count.
        func lookUpAnew(_ ids: [Int64]) async throws {
            try await giveWay(run)
            let found = try await lookUp(
                try store.mediaItems(ids: ids).filter { !$0.isMissing }, mayUseRemembered: false,
                mayBeSkipped: false, connection: connection, run: run, rescan: &rescan, sizes: &sizes
            )
            try await follow(found, connection: connection, run: run, rescan: &rescan, sizes: &sizes)
        }
        for batch in batches(of: idsToLookUp, size: batchSize) { try await lookUpAnew(batch) }
        // Also what is left of those that an interrupted round has begun with.
        for (folderID, ids) in rememberedLookups.placesInChangedFolders.sorted(by: { $0.key < $1.key }) {
            for batch in batches(of: ids, size: batchSize) {
                try await lookUpAnew(batch)
                rememberedLookups.noteLookedUp(batch.count, inChangedFolder: folderID)
            }
        }
    }

    /// Looks up the items that count as present and may have moved, with everything that this leads
    /// to, and then matches the sizes in `toMatch`. Returns the same as `match`.
    private func lookUpAndMatch(
        _ present: [MediaItem],
        connection: RunConnection,
        run: RunToken,
        sizes: inout MatchingSizes,
        summary: inout MoveMatchSummary,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        let found = try await lookUp(present, connection: connection, run: run, rescan: &rescan, sizes: &sizes)
        try await follow(found, connection: connection, run: run, rescan: &rescan, sizes: &sizes)
        return try await matchSizes(
            connection: connection, run: run, sizes: &sizes, summary: &summary, rescan: &rescan
        )
    }

    /// Matches the new items of the sizes in `toMatch`, once everything like them was looked up. What
    /// would move a label, rating or keyword waits (`canDecide`). Returns the same as `match`.
    private func matchSizes(
        connection: RunConnection,
        run: RunToken,
        sizes: inout MatchingSizes,
        summary: inout MoveMatchSummary,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        let toMatch = sizes.toMatch.subtracting(sizes.blocked).sorted()
        sizes.toMatch = []
        // Work from the catalog again after lookups may have changed items.
        var possible: [PossibleMatch] = []
        var unmatched: [MediaItem] = []
        for size in toMatch {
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
                    if sizes.undecided.contains(fingerprint) { continue }
                    if let candidates = missing[fingerprint] {
                        let match = PossibleMatch(new: group, missing: candidates)
                        if try canDecide(match, like: fingerprint, rescan: &rescan, sizes: &sizes) {
                            possible.append(match)
                        }
                    } else {
                        unmatched += group
                    }
                }
                if possible.count >= batchSize {
                    guard try await match(
                        possible, connection: connection, run: run, unmatched: &unmatched, sizes: &sizes,
                        summary: &summary, rescan: &rescan
                    ) else {
                        return false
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
        ), try await matchThoseWithManyTwins(
            connection: connection, run: run, unmatched: &unmatched, sizes: &sizes,
            summary: &summary, rescan: &rescan
        ) else {
            return false
        }
        try markCompared(unmatched, run: run, sizes: &sizes)
        return true
    }

    /// Whether enough was looked up for this match. If it would move a label, rating or keyword, that is
    /// every size of the round, and nothing that an interrupted round has looked up may be too old for it.
    /// Neither may be what a folder said instead of a lookup, also in this round. And a folder that the check
    /// knows to have changed, or that couldn't be read before, has to be listed first: a copy can be there. The match
    /// then stays for the matching after that, and this one needs no other round for it. So it does if the photo can
    /// be in a place that couldn't be looked up, or in such a folder that this check doesn't list
    /// (`waitsForUnknownPlace`, `waitsForUnreadFolder`).
    private func canDecide(
        _ match: PossibleMatch, like fingerprint: ContentFingerprint, rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) throws -> Bool {
        guard match.isForLabel else { return true }
        // The only one. There can be several new ones, and then the label moves to none of them. But they wait like
        // a single one: once they were compared, a copy that turns up later would be the only new one (issue #1335).
        let missing = match.missing[0]
        guard !rescan.hasChangedFoldersToList, !rescan.hasUnreadFoldersToList else { return false }
        rememberedLookups.note(newItemIDs: match.new.map(\.id), like: fingerprint)
        // Before anything is looked up for it, because it can wait for hours, with a check every few minutes.
        if try waitsForUnreadFolder(missing, rescan: rescan) { return false }
        guard sizes.areAllLookedUp else {
            // One that waits already in this check does so whatever the folders say, so none is asked for it.
            if rescan.unknownPlaces.holdUp(missing.id) {
                sizes.hasLeftOutWaiting = true
                return false
            }
            sizes.withLabels.insert(fingerprint.fileSize)
            sizes.labeledFingerprints.insert(fingerprint)
            return false
        }
        if try waitsForUnknownPlace(missing, rescan: &rescan) { return false }
        guard sizes.skipped.allow(fingerprint) else {
            // A label was given, or a labeled photo found, only after the others of this round.
            sizes.needsAnotherRound = true
            return false
        }
        guard rememberedLookups.isRecentEnough(sizes.oldestLookup, for: fingerprint) else {
            sizes.needsNewLookups = true
            return false
        }
        if let askedAt = sizes.foldersAskedAt,
           !rememberedLookups.isRecentEnough(foldersAskedAt: askedAt, for: fingerprint) {
            sizes.needsNewLookups = true
            sizes.hasNewsSinceFoldersWereAsked = true
            return false
        }
        if rememberedLookups.looksUpInsteadOfBelieving, !sizes.labeledFingerprints.contains(fingerprint) {
            // Nothing waited for this one before the folders were asked and the photos looked up. Each label
            // waits only once for that, whatever else leaves its place meanwhile.
            sizes.needsAnotherRound = true
            return false
        }
        return true
    }

    /// Whether this missing photo may be in a place that this check couldn't look up, or in a folder that couldn't be
    /// read. Nobody knows even the size of what is there, so it can be any photo, and a new one like it only a copy.
    ///
    /// Such a place can fail for good, and in a big library each check can have another one. So neither may
    /// hold up a label again and again. A place does so in one check, and once more only after it could be
    /// looked up. And each photo waits in one check, and once more only if it was found and went missing again. If one
    /// of them was a folder, it goes on waiting after that (`waitsForUnreadFolder`).
    private func waitsForUnknownPlace(_ missing: MediaItem, rescan: inout ScheduledRescan) throws -> Bool {
        guard !rescan.unknownPlaces.isEmpty else { return false }
        // It is back since it was read. The next matching sees that.
        // swift-mutation-testing:disable-next-line With false, the label stays too: its photo is found in its place.
        guard let since = try store.missingSince(itemID: missing.id) else { return true }
        if rescan.unknownPlaces.waitingSince[missing.id] != since {
            if earlierUnknownPlaces.waitingSince[missing.id] == since { return false }
            rescan.unknownPlaces.waitingSince[missing.id] = since
        }
        labelsWaitingForFolders.add(missing.id, missingSince: since, waitingFor: rescan.unknownPlaces.folderIDs)
        return true
    }

    /// Whether this missing photo has waited because of a folder that couldn't be read, and no check of all folders has
    /// tried that since. How many other checks there were meanwhile doesn't matter.
    private func waitsForUnreadFolder(_ missing: MediaItem, rescan: ScheduledRescan) throws -> Bool {
        guard let since = labelsWaitingForFolders.missingSince(of: missing.id),
              try store.missingSince(itemID: missing.id) == since else { return false }
        // It can just as well be in one that couldn't be read only later.
        labelsWaitingForFolders.add(missing.id, missingSince: since, waitingFor: rescan.unknownPlaces.folderIDs)
        return true
    }

    /// How many matches with a label, rating or keyword are looked up and then saved together. More
    /// would need fewer lookups of folders that are gone and fewer connection checks. But a photo that
    /// comes back meanwhile isn't noticed, and if the check makes way, these lookups are lost.
    private static let matchesPerStep = 20

    /// How many places are looked up before what is gone from them is saved. If the check makes way,
    /// no more is lost. Three steps of matches follow from it. Each photo that is gone takes a second
    /// lookup, so a check gets on whenever it has time for 120 lookups. Smaller steps would take more
    /// connection checks.
    var lookupsPerStep: Int { min(batchSize, 3 * Self.matchesPerStep) }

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
            let twinIDs = try presentTwinIDs(of: step)
            if twinIDs.count <= Self.maxTwinsToRead, sizes.unreadCount(of: twinIDs) <= lookupsPerStep {
                guard try await lookUpAndSave(
                    step, twinIDs: twinIDs, connection: connection, run: run, unmatched: &unmatched, sizes: &sizes,
                    summary: &summary, rescan: &rescan
                ) else {
                    return false
                }
                continue
            }
            // One photo with very many twins would take the limit and the time of the others.
            for match in step {
                try await giveWay(run)
                let twinIDs = try presentTwinIDs(of: [match])
                let unreadCount = sizes.unreadCount(of: twinIDs)
                guard unreadCount <= lookupsPerStep else {
                    sizes.withManyTwins.append((match, unreadCount))
                    continue
                }
                guard try await lookUpAndSave(
                    [match], twinIDs: twinIDs, connection: connection, run: run, unmatched: &unmatched,
                    sizes: &sizes, summary: &summary, rescan: &rescan
                ) else {
                    return false
                }
            }
        }
        return true
    }

    /// Makes the matches that `match` left for later, each alone and the shortest first.
    /// Returns the same as `match`.
    private func matchThoseWithManyTwins(
        connection: RunConnection,
        run: RunToken,
        unmatched: inout [MediaItem],
        sizes: inout MatchingSizes,
        summary: inout MoveMatchSummary,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        let matches = sizes.withManyTwins.sorted { $0.unreadCount < $1.unreadCount }.map(\.match)
        sizes.withManyTwins = []
        for match in matches {
            try await giveWay(run)
            guard try await lookUpAndSave(
                [match], twinIDs: presentTwinIDs(of: [match]), connection: connection, run: run,
                unmatched: &unmatched, sizes: &sizes, summary: &summary, rescan: &rescan
            ) else {
                return false
            }
        }
        return true
    }

    /// The present twins of the photos that these matches would move. One more than may be read, to
    /// know whether some are left out.
    private func presentTwinIDs(of matches: [PossibleMatch]) throws -> [Int64] {
        try store.presentTwinIDs(
            ofMissingItems: matches.compactMap { $0.move?.missing.id }, limit: Self.maxTwinsToRead + 1
        )
    }

    /// Makes a few matches that would move a label, rating or keyword, after looking everywhere where
    /// that could be wrong: in the places of twins, which the missing photo may have taken unnoticed,
    /// in the new place, and last in the old one. Nothing is read between that and saving them.
    ///
    /// `twinIDs` are what `presentTwinIDs` has just said. Returns the same as `match`.
    private func lookUpAndSave(
        _ step: [PossibleMatch],
        twinIDs: [Int64],
        connection: RunConnection,
        run: RunToken,
        unmatched: inout [MediaItem],
        sizes: inout MatchingSizes,
        summary: inout MoveMatchSummary,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        guard try await readTwins(
            twinIDs, atMost: Self.maxTwinsToRead, connection: connection, run: run, rescan: &rescan, sizes: &sizes
        ).isEmpty else {
            return false
        }
        var inNewPlace: [PossibleMatch] = []
        // The name lets `continue` go on with the next match from inside the inner loop.
        matches: for match in step {
            if let missing = match.move?.missing, isHeldUp(missing, sizes: sizes, rescan: &rescan) {
                continue
            }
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
                case .gone, .unreadable, .unknown:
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

    /// Whether a twin that couldn't be read may be in fact this missing photo, so that a new one
    /// is only a copy. The photo then waits for the next check. Each twin holds up matches in one check
    /// only, because a damaged file would do so for good. Two that fail in the same check do it together.
    ///
    /// Only a twin that really held up a match counts as having failed.
    private func isHeldUp(_ missing: MediaItem, sizes: MatchingSizes, rescan: inout ScheduledRescan) -> Bool {
        let failed = sizes.failedTwins.filter {
            KnownFile(missing).isSameFile(size: $0.fileSize, modifiedAt: $0.modifiedAt)
        }
        for twin in failed where failedTwinIDs.insert(twin.id).inserted {
            rescan.failedTwinIDs.insert(twin.id)
        }
        return failed.contains { rescan.failedTwinIDs.contains($0.id) }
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
    ///
    /// A place can have another file since, also one that this round found itself. So the catalog
    /// leaves out those that aren't the same anymore.
    private func markCompared(_ compared: [MediaItem], run: RunToken, sizes: inout MatchingSizes) throws {
        let unchangedSizes = try Set(compared.map(\.fileSize)).filter { try hasSameItems(ofSize: $0, as: sizes) }
        let items = compared.filter { unchangedSizes.contains($0.fileSize) }
        guard !items.isEmpty else {
            return
        }
        try countingChanges(of: unchangedSizes, in: &sizes) {
            try currentWriter(for: run).markCompared(items)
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

    /// The present photos that a round didn't look up, because the times of the folders show that they
    /// can't have moved to the place of a new one, or because their sizes have to wait (decision 0017,
    /// section 4, "Matching asks folders first").
    private struct SkippedLookups {
        /// Their fingerprints, until all photos with one were looked up after all.
        var fingerprints: Set<ContentFingerprint> = []
        /// Their IDs by folder, until that was asked again.
        var itemIDs: [Int64: [Int64]] = [:]

        mutating func insert(_ item: MediaItem) {
            if let fingerprint = item.contentFingerprint { fingerprints.insert(fingerprint) }
            itemIDs[item.folderID, default: []].append(item.id)
        }

        /// Whether a label, rating or keyword may move between photos with this fingerprint.
        func allow(_ fingerprint: ContentFingerprint) -> Bool {
            itemIDs.isEmpty && !fingerprints.contains(fingerprint)
        }
    }

    /// The file sizes that one matching round works on, and what it knows about them.
    private struct MatchingSizes {
        /// Sizes of new items with a fingerprint.
        var toMatch: Set<Int64> = []
        /// Sizes that wait for the next round.
        var blocked: Set<Int64> = []
        /// The fingerprints of photos of which nobody can tell whether they are still in their places. New photos
        /// like them can be the same ones, so they wait for the next round.
        var undecided: Set<ContentFingerprint> = []
        /// How many items to match each size had during the lookups, corrected by what this
        /// round changed itself.
        var itemCounts: [Int64: Int] = [:]
        /// The twins of missing items that this round has read. Thousands of photos can be twins of
        /// each other, and each match asks for its twins.
        var readTwinIDs: Set<Int64> = []
        /// Those of them that couldn't be read.
        var failedTwins: [MediaItem] = []
        /// Matches that wait until all others of their sizes are done, and how many twins have to be
        /// read for each.
        var withManyTwins: [(match: PossibleMatch, unreadCount: Int)] = []
        /// Sizes with a match that would move a label, rating or keyword, until all are looked up.
        var withLabels: Set<Int64> = []
        var areAllLookedUp = false
        /// The oldest round from which this one uses a lookup, or `.max` if it uses only its own.
        var oldestLookup = Int.max
        /// When the first of those folders was asked that this round believes that a photo is still there,
        /// before a label moves. Nil if there are none.
        var foldersAskedAt: Duration?
        /// Whether a match waits because a lookup from an earlier round, or what a folder said, is too old for it.
        var needsNewLookups = false
        /// Whether that is only because something was found out after the folders were asked.
        var hasNewsSinceFoldersWereAsked = false
        /// The fingerprints of those matches in `withLabels`.
        var labeledFingerprints: Set<ContentFingerprint> = []
        /// Those of which all new photos are without a label, rating or keyword, and were in their folders
        /// before this check asked for times (`hasOldPhotosOnly`).
        var withOldNewPhotosOnly: Set<ContentFingerprint> = []
        var skipped = SkippedLookups()
        /// Whether a match waits because photos like it were skipped, and a label was only noticed after that.
        var needsAnotherRound = false
        /// Whether a label, rating or keyword was left out because it waits for a place that couldn't be looked up.
        /// If this round finds out about that place after all, another one decides about it.
        var hasLeftOutWaiting = false

        mutating func noteFoldersAsked(at time: Duration) {
            foldersAskedAt = min(foldersAskedAt ?? time, time)
        }

        func unreadCount(of twinIDs: [Int64]) -> Int {
            twinIDs.count { !readTwinIDs.contains($0) }
        }
    }

    /// How many twins are read right before a match, for each photo that it moves. Also how many
    /// one round reads for all photos that went missing without a match; the next checks read the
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

    /// Looks up the present items with the fingerprints in `first`, which were found in places that
    /// were looked up, and goes on with what that leads to. `itemsToLookUp` finds the present items
    /// to begin with: those that have the same fingerprint as a new one. A moved photo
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
    /// A size that this leads to may not have had its turn in this round yet. If it has other new
    /// items, its count is wrong until then, so nothing of it is decided before (`hasSameItems`).
    ///
    /// Fingerprints for which it can't be decided wait, and so do sizes with a new item that has no
    /// fingerprint yet. It could get one before its size is matched (`readFingerprints`), and nothing
    /// like it was looked up. The counts show whether that happened to any other item.
    private func follow(
        _ first: Set<ContentFingerprint>,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws {
        var found = first
        while !found.isEmpty {
            found = try await lookUpItems(
                like: found, connection: connection, run: run, rescan: &rescan, sizes: &sizes
            )
        }
    }

    /// Reads the twins of photos with a label or keywords that left their places during this check.
    /// Each may be in the place of a twin, where nothing seems to have changed. One that only turned
    /// out to have left in this round needs that less, because it was looked up for a new photo with
    /// the same content.
    ///
    /// It comes after the matches, which read their own twins, so that these reads hold up no label
    /// that can move without them.
    private func followMissingItems(
        _ missingIDs: [Int64],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws {
        var readsLeft = Self.maxTwinsToRead
        for batch in batches(of: missingIDs, size: Self.matchesPerStep) {
            try await giveWay(run)
            let readCount = sizes.readTwinIDs.count
            let found = try await readTwins(
                store.presentTwinIDs(ofMissingItems: batch, limit: readsLeft + 1),
                atMost: readsLeft, connection: connection, run: run, rescan: &rescan, sizes: &sizes
            )
            readsLeft -= sizes.readTwinIDs.count - readCount
            try await follow(found, connection: connection, run: run, rescan: &rescan, sizes: &sizes)
            // What was found is in the catalog as a new photo, so the next part of the check can go on here.
            rescan.twins?.followedIDs.formUnion(batch)
        }
    }

    /// Reads the twins that a check of all folders hasn't read with their folders: because it listed those
    /// before it knew of them or not at all, or at its limit. Returns false once it has to end. What turns out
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
                    let place = try place(of: item, readsFingerprint: true)
                    // The folder couldn't be listed. A check of folders leaves the twin to the next one then.
                    if rescan.looksForChanges, place.folder.indexState != .indexed { continue }
                    return place
                }
                rescan.recordRead(ofTwin: id)
            }
            return nil
        } use: { place, content in
            var sizes = MatchingSizes()
            switch try await decide(
                about: place, content, connection: connection, run: run, rescan: &rescan, sizes: &sizes
            ) {
            case .changed:
                rescan.changes.itemFolderIDs.insert(place.item.folderID)
            case .gone:
                // During an outage, everything seems to be gone, and then nobody has read the twin.
                try await requireConnection(connection, after: place.folder, absence: Absence(items: [place.item]))
            case .unchanged, .unreadable, .unknown:
                break
            }
            rescan.recordRead(ofTwin: place.item.id)
        }
        return goesOn
    }

    /// Reads those of the first `limit` twins of missing items that this round hasn't read yet.
    /// Returns the fingerprints of the photos that turned out to be in their places. Those that
    /// can't be read are in `failedTwins` then.
    private func readTwins(
        _ twinIDs: [Int64],
        atMost limit: Int,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws -> Set<ContentFingerprint> {
        if twinIDs.count > limit {
            rescan.hasLeftOutTwins = true
        }
        let idsToRead = twinIDs.prefix(limit).filter { !sizes.readTwinIDs.contains($0) }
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
        sizes.skipped.fingerprints.subtract(found)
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
                        mayUseRemembered: false,
                        mayBeSkipped: false,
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
        let fingerprints = Array(Set(present.compactMap(\.contentFingerprint)))
        for start in stride(from: 0, to: fingerprints.count, by: batchSize) {
            let some = Array(fingerprints[start..<min(start + batchSize, fingerprints.count)])
            let recent = try await noteNewItems(like: some, ofSize: size, run: run, rescan: rescan)
            sizes.withOldNewPhotosOnly.formUnion(Set(some).subtracting(recent))
        }
        return present
    }

    /// Notes which new items have these fingerprints before anything like them is looked up. Returns the
    /// fingerprints for which a folder's time can't replace a lookup: one of the new items may have come
    /// after that, or has a label, rating or keyword.
    private func noteNewItems(
        like fingerprints: [ContentFingerprint], ofSize size: Int64, run: RunToken, rescan: ScheduledRescan
    ) async throws -> Set<ContentFingerprint> {
        var recent: Set<ContentFingerprint> = []
        var lastID: Int64? = 0
        while let afterID = lastID {
            try await giveWay(run)
            let page = try store.presentItems(
                fileSize: size, fingerprints: fingerprints, afterID: afterID, limit: batchSize
            )
            lastID = page.count < batchSize ? nil : page.last?.id
            for item in page where item.isProvisional {
                if let fingerprint = item.contentFingerprint {
                    rememberedLookups.note(newItemIDs: [item.id], like: fingerprint)
                    if try item.isAnnotated || !hasOldPhotosOnly(item.folderID, rescan) { recent.insert(fingerprint) }
                }
            }
        }
        return recent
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

    /// Whether the times of the folders show that a photo without a label, rating or keyword can't have moved
    /// to the place of a new one.
    private func isStillThere(_ item: MediaItem, rescan: ScheduledRescan, sizes: MatchingSizes) throws -> Bool {
        guard !item.isAnnotated, let fingerprint = item.contentFingerprint,
              sizes.withOldNewPhotosOnly.contains(fingerprint) else { return false }
        return try hasOldPhotosOnly(item.folderID, rescan)
    }

    /// Whether nothing depends on looking up this photo now, labeled or not: its size has to wait, so this round
    /// decides nothing about it. The round in which it no longer waits looks it up.
    ///
    /// Another labeled photo can be in its place all the same. `makeUpForSkipped` finds that out before a label
    /// moves, by asking the folder. So it needs a stored time. Without one, as after a first index, the first label
    /// that moves would have every photo in the folder looked up.
    ///
    /// Nor does it ask a folder that has changed and whose photos an interrupted round has begun to look up. So
    /// there, a photo that has to be looked up once more is.
    ///
    /// Nor does it hold in a folder that this check has listed. A check of chosen folders keeps the old stored time,
    /// so asking that folder would have all its photos looked up, after a wait.
    private func canWaitForLookup(_ item: MediaItem, rescan: ScheduledRescan, sizes: MatchingSizes) throws -> Bool {
        guard sizes.blocked.contains(item.fileSize),
              !rescan.checkedFolderIDs.contains(item.folderID),
              rememberedLookups.placesInChangedFolders[item.folderID] == nil else { return false }
        return try store.folder(id: item.folderID)?.listedModifiedAt != nil
    }

    /// Looks up these items on the NAS and saves what changed, a few at a time (`lookupsPerStep`).
    /// Returns the fingerprints of other files that are in their places now.
    ///
    /// A listing says nothing about a twin, so the fingerprint is read of each item with a
    /// label or keywords that has one, and of all if `areTwinsOfMissingItems` is true. Here
    /// copies count too: the new photo with the same fingerprint may be the item's own, and a
    /// photo that the catalog has never seen may be in its place.
    private func lookUp(
        _ allPresent: [MediaItem],
        areTwinsOfMissingItems: Bool = false,
        mayUseRemembered: Bool = true,
        mayBeSkipped: Bool = true,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan,
        sizes: inout MatchingSizes
    ) async throws -> Set<ContentFingerprint> {
        var present = allPresent
        var found: Set<ContentFingerprint> = []
        var idsToRead = Set(areTwinsOfMissingItems ? present.map(\.id) : [])
        if !areTwinsOfMissingItems {
            // Nothing of a blocked size is decided in this round, so nothing is read for it.
            let labeled = present.filter { $0.isAnnotated && !sizes.blocked.contains($0.fileSize) }
            for batch in batches(of: labeled.map(\.id), size: batchSize) {
                try await giveWay(run)
                idsToRead.formUnion(try store.itemIDsWithTwins(among: batch, includingCopies: true))
            }
            if mayUseRemembered {
                present.removeAll { item in
                    guard let round = rememberedLookups.roundOfEarlierLookup(
                        of: item, readingFingerprint: idsToRead.contains(item.id),
                        sizeWaits: sizes.blocked.contains(item.fileSize)
                    ) else {
                        return false
                    }
                    sizes.oldestLookup = min(sizes.oldestLookup, round)
                    if let askedAt = rememberedLookups.foldersAskedAt { sizes.noteFoldersAsked(at: askedAt) }
                    return true
                }
            }
            if mayBeSkipped {
                try present.removeAll { item in
                    guard try canWaitForLookup(item, rescan: rescan, sizes: sizes)
                            || isStillThere(item, rescan: rescan, sizes: sizes) else { return false }
                    sizes.skipped.insert(item)
                    return true
                }
            }
        }
        /// A twin of a missing photo is no candidate itself, so it holds up only that one (`isHeldUp`).
        func noteUndecided(_ item: MediaItem, isPlaceUnknown: Bool) {
            if areTwinsOfMissingItems {
                sizes.failedTwins.append(item)
                return
            }
            if let fingerprint = item.contentFingerprint { sizes.undecided.insert(fingerprint) }
            if isPlaceUnknown, !earlierUnknownPlaces.itemIDs.contains(item.id) {
                rescan.unknownPlaces.itemIDs.insert(item.id)
            }
        }
        /// If it fails again one day, that is another problem.
        func notePlaceKnown(_ item: MediaItem) {
            rescan.unknownPlaces.itemIDs.remove(item.id)
            earlierUnknownPlaces.itemIDs.remove(item.id)
        }
        for start in stride(from: 0, to: present.count, by: lookupsPerStep) {
            var items = present[start..<min(start + lookupsPerStep, present.count)].makeIterator()
            var goneItems: [MediaItem] = []
            try await lookAtPlaces(connection: connection, run: run) { _ in
                try items.next().map { try place(of: $0, readsFingerprint: idsToRead.contains($0.id)) }
            } use: { place, content in
                let item = place.item
                let result = try await decide(
                    about: place, content, connection: connection, run: run, rescan: &rescan, sizes: &sizes
                )
                if result.isPlaceKnown { notePlaceKnown(item) }
                switch result {
                case .unchanged: break
                case .changed(let newSize, let fingerprint):
                    rescan.changes.itemFolderIDs.insert(item.folderID)
                    // The other file that is there now may be a missing photo.
                    sizes.toMatch.insert(newSize)
                    if let fingerprint {
                        found.insert(fingerprint)
                    }
                case .gone: goneItems.append(item)
                case .unreadable: noteUndecided(item, isPlaceUnknown: false)
                case .unknown: noteUndecided(item, isPlaceUnknown: true)
                }
                if case .unchanged = result {
                    if areTwinsOfMissingItems {
                        // If it fails again one day, that is another problem.
                        failedTwinIDs.remove(item.id)
                    } else {
                        rememberedLookups.remember(item, readingFingerprint: place.readsFingerprint)
                    }
                }
            }
            // A missing file is only marked missing after its own lookup and a
            // connection check before and after (decision 0016).
            for (folderID, items) in Dictionary(grouping: goneItems, by: \.folderID).sorted(by: { $0.key < $1.key }) {
                var confirmedIDs: Set<Int64> = []
                if let folder = try store.folder(id: folderID) {
                    if try await mayHaveNewName(folder, connection: connection, run: run, rescan: &rescan) {
                        // The photo is in it then. Missing on its own, it could lose its label to a copy.
                        for item in items { noteUndecided(item, isPlaceUnknown: false) }
                        continue
                    }
                    confirmedIDs = Set(try await confirm(
                        Absence(items: items),
                        in: folder,
                        connection: connection,
                        run: run,
                        opensPhotos: areTwinsOfMissingItems
                    ).items.map(\.id))
                    try countingChanges(of: Set(items.map(\.fileSize)), in: &sizes) {
                        try currentWriter(for: run).markMediaItemsMissing(ids: confirmedIDs.sorted())
                    }
                    if !confirmedIDs.isEmpty {
                        rememberedLookups.notePhotoLeft()
                        rescan.changes.itemFolderIDs.insert(folderID)
                    }
                    for item in items where confirmedIDs.contains(item.id) {
                        rescan.record(.missing(itemID: item.id, place: item.path.canonicalKey), in: folderID)
                    }
                }
                for item in items {
                    if confirmedIDs.contains(item.id) {
                        notePlaceKnown(item)
                    } else {
                        noteUndecided(item, isPlaceUnknown: true)
                    }
                }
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
        /// A file with the same size and time is there, but can't be read.
        case unreadable
        /// Any photo can be there.
        case unknown

        /// Whether it is clear which photos can be there. One that seems to be gone needs another look (`confirm`).
        var isPlaceKnown: Bool {
            switch self {
            case .unchanged, .changed, .unreadable: true
            case .gone, .unknown: false
            }
        }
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
    ///
    /// What seems to be another file is opened, too, because the Mac can go on saying the size and time of one
    /// that was there before. Otherwise, a photo that is there would be taken for gone, and a label that waits for
    /// it would go to a copy.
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
                entry = try await reader.read {
                    let found = try fileSystem.entry(atPath: absolutePath)
                    guard let found, let file = ListedFile(found, path: item.path, otherName: item.otherName),
                          !file.isFile(of: item) else { return found }
                    return try fileSystem.openedEntry(atPath: absolutePath, onVolumeAt: mountPath)
                }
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
                return .unreadable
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
        rememberedLookups.notePhotoLeft()
        guard let (listed, decision) = try decision(about: entry, in: folder) else {
            return .unknown
        }
        rescan.countRead()
        if looksUnchanged { await forgetPictures(of: item, in: &rescan.changes) }
        let reading = try await read(
            listed, in: folder, connection: connection, readsMedia: true, readsFingerprint: true,
            rescan: &rescan
        )
        guard reading.fingerprint != nil || !looksUnchanged,
              let outcome = decision.outcome(of: reading) else {
            return .unknown
        }
        let draft = try MediaItemDraft(
            listed, as: reading, owner: outcome.owner, in: folder, dateAdded: clock.nowMilliseconds()
        )
        try countingChanges(of: [item.fileSize, listed.fileSize], in: &sizes) {
            try save([draft], using: currentWriter(for: run))
        }
        for found in FolderCheckFindings.found(outcome, at: item.path.canonicalKey) {
            rescan.record(found, in: folder.id)
        }
        return .changed(fileSize: listed.fileSize, fingerprint: reading.fingerprint)
    }
}
