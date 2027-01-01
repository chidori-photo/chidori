import ChidoriDomain

/// When folders that may only have got another name are compared (`takeNewNames`), and what happens until then
/// (issue #643, decision 0017, section 3).
///
/// Only checks compare, because that can take many minutes. Until it is decided, a folder **waits**: it keeps its
/// name and nothing in it is missing, and the new folders next to it aren't added. Opening a folder only makes them
/// wait, and a check looks at them again soon.
extension CatalogIndexer {
    /// After this, a folder goes missing and the new one is added. That saves each step in the catalog, so it gets
    /// done also if something else always comes in between.
    static let longestWaitForNewName: Int64 = 24 * 60 * 60 * 1_000

    /// Folders that a listing no longer shows, and new ones next to them. Each can be each.
    struct PossibleNewNames {
        /// Folders that aren't missing in the catalog.
        let gone: [Folder]
        /// All folders in the listing that are there in one spelling and that the catalog has neither as present nor
        /// as missing.
        let new: [ListedEntry]
        /// What `CatalogIndexer.treeListings` was then.
        let treeListings: UInt64
        private let newKeys: Set<String>

        init(gone: [Folder], new: [ListedEntry], treeListings: UInt64) {
            (self.gone, self.new, self.treeListings) = (gone, new, treeListings)
            newKeys = Set(new.map(\.path.canonicalKey))
        }

        func includesNew(_ listed: ListedEntry) -> Bool { newKeys.contains(listed.path.canonicalKey) }
    }

    // MARK: - Waiting

    /// Notes which folders a listing no longer shows and which are new, and returns them if they have to be compared.
    ///
    /// Every listing by a run goes through this, so that no folder goes on waiting after it was decided about.
    func noteListing(of folderID: Int64, gone: [Folder], new: [ListedEntry]) -> PossibleNewNames? {
        guard !gone.isEmpty, !new.isEmpty,
              gone.count <= Self.mostFoldersToCompare, new.count <= Self.mostFoldersToCompare else {
            stopWaiting(for: folderID)
            return nil
        }
        // The time stays until the folder is decided, or an interruption right now would begin another day.
        guard !hasWaitedTooLong(folderID) else { return nil }
        return PossibleNewNames(gone: gone, new: new, treeListings: treeListings)
    }

    /// Has a check look at this folder again soon. Noted before anything is compared, so that no interruption
    /// loses it.
    func startWaiting(for folderID: Int64) {
        foldersToCompare.insert(folderID)
        if waitingSince[folderID] == nil { waitingSince[folderID] = clock.nowMilliseconds() }
    }

    /// Call it once it is decided what became of the folder, or of everything in it.
    func stopWaiting(for folderID: Int64) {
        foldersToCompare.remove(folderID)
        waitingSince[folderID] = nil
    }

    /// Also if the clock was set back behind the time when it began, because nobody knows how long it is then.
    private func hasWaitedTooLong(_ folderID: Int64) -> Bool {
        guard let since = waitingSince[folderID] else { return false }
        return !(0..<Self.longestWaitForNewName).contains(clock.nowMilliseconds() - since)
    }

    // MARK: - Looking again

    /// Looks again at the folders that wait, before the check does anything else. Calling
    /// `rescanScheduledFolders` next with the same `rescan` is fine. It ends early in the same ways, and then the
    /// folders that are left still wait.
    ///
    /// Not in a check of chosen folders, which goes before everything else.
    public func compareRenamedFolders(_ rescan: inout ScheduledRescan) async throws {
        try Task.checkCancellation()
        guard rescan.folderIDs == nil, !foldersToCompare.isEmpty else { return }
        let run = try beginRescan()
        defer { endRun(run) }
        try await noticingLostVolume {
            try await compareRenamedFolders(connection: connectToRoot(), run: run, rescan: &rescan)
        }
    }

    /// The same as part of `rescanScheduledFolders`.
    func compareRenamedFolders(
        connection: RunConnection, run: RunToken, rescan: inout ScheduledRescan
    ) async throws {
        guard rescan.folderIDs == nil else { return }
        for id in foldersToCompare.sorted() {
            // First, because looking at it notes again if it still has to wait.
            foldersToCompare.remove(id)
            do {
                guard let folder = try store.folder(id: id), !folder.isMissing,
                      // A check never lists one that wasn't completely indexed. The one above it tells what became
                      // of it.
                      let place = folder.wasNeverFinished ? try self.folder(above: folder) : folder else {
                    stopWaiting(for: id)
                    continue
                }
                guard try canBeListed(place) else {
                    // The index job decides it, but the user can give that up.
                    if hasWaitedTooLong(id) { stopWaiting(for: id) } else { foldersToCompare.insert(id) }
                    continue
                }
                let isRead = try await lookForNewNames(in: place, connection: connection, run: run, rescan: &rescan)
                guard place.id != id else { continue }
                let isUndecided = if isRead {
                    try await isStillShown(folder, connection: connection, run: run)
                } else {
                    true
                }
                if isUndecided, !hasWaitedTooLong(id) { foldersToCompare.insert(id) } else { stopWaiting(for: id) }
            } catch {
                foldersToCompare.insert(id)
                throw error
            }
        }
    }

    /// Whether a folder is gone, but the one above it has just shown it. That can be an old answer of the Mac. If the
    /// one above waits itself, this one is decided with it.
    private func isStillShown(_ folder: Folder, connection: RunConnection, run: RunToken) async throws -> Bool {
        guard let now = try store.folder(id: folder.id), !now.isMissing, now.path == folder.path,
              let parentID = now.parentID, !foldersToCompare.contains(parentID) else { return false }
        return try await !confirm(Absence(folders: [now]), in: now, connection: connection, run: run).folders.isEmpty
    }

    /// Lists a folder only because of the names in it. That doesn't count as its turn in the check, or labeled
    /// twins in it would wait for another day.
    /// - Returns: False if it is there but can't be read. One that waits says nothing about that.
    private func lookForNewNames(
        in folder: Folder, connection: RunConnection, run: RunToken, rescan: inout ScheduledRescan
    ) async throws -> Bool {
        let isChecked = rescan.checkedFolderIDs.contains(folder.id)
        // `defer` also runs if this throws.
        defer { if !isChecked { rescan.checkedFolderIDs.remove(folder.id) } }
        try await bringUpToDate(
            [folder], countsAsCheck: false, connection: connection, policy: .scheduled, run: run, rescan: &rescan)
        guard let now = try store.folder(id: folder.id) else { return false }
        return try now.isMissing || now.indexState != .stale || isUndecided([now] + foldersAbove(now), rescan)
    }

    /// Whether a check may list the folder. One that waits for an index job is left to that.
    private func canBeListed(_ folder: Folder) throws -> Bool {
        try folder.canBeRescanned && !store.foldersWaitingForActiveJob().contains(folder.id)
    }

    private func folder(above folder: Folder) throws -> Folder? {
        try folder.parentID.flatMap { try store.folder(id: $0) }
    }

    // MARK: - A folder that is gone itself

    enum NewNameOfFolder {
        /// It is called this now, or a folder above it has another name.
        case given(Folder)
        /// A check has to find out first.
        case mayHaveOne
        /// It is missing already, or has to go missing.
        case none
    }

    /// Finds out whether a folder that was to be listed, and is gone, has another name now. The folder above it says
    /// so. That can be gone as well, for example if this one is deep inside a renamed folder.
    ///
    /// In a check, it lists that one with everything that follows from it. Otherwise it only looks whether there may
    /// be another name.
    func findNewName(
        of folder: Folder, connection: RunConnection, policy: RescanPolicy, run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> NewNameOfFolder {
        let allAbove = try foldersAbove(folder)
        guard !isUndecided(allAbove, rescan) else { return .mayHaveOne }
        var gone = folder
        // A check lists only folders that were completely indexed once. So it has to look up the others.
        for above in allAbove.prefix(while: { $0.wasNeverFinished && !$0.isRoot }) {
            let absence = try await confirm(
                Absence(folders: [above]), in: above, connection: connection, run: run)
            guard !absence.folders.isEmpty else { break }
            gone = above
        }
        guard let parent = try self.folder(above: gone), try canBeListed(parent) else { return .none }
        if policy == .scheduled {
            var isRead = false
            // Twice, because one slow answer mustn't cost the folder its label.
            for _ in 1...2 where !isRead {
                isRead = try await lookForNewNames(in: parent, connection: connection, run: run, rescan: &rescan)
            }
            guard isRead else { return .none }
            guard let now = try store.folder(id: folder.id) else { throw CatalogError.folderNotFound(folder.id) }
            guard !now.isMissing else { return .none }
            guard now.path.canonicalKey == folder.path.canonicalKey else { return .given(now) }
            // That one waits, and this one is decided with it.
            guard try !isUndecided(foldersAbove(now), rescan) else { return .mayHaveOne }
        } else {
            do {
                let comparison = try await listAndCompare(
                    parent, looksForNewNames: true, connection: connection, run: run)
                if comparison.possibleNewNames != nil {
                    startWaiting(for: parent.id)
                    return .mayHaveOne
                }
                guard comparison.shows(gone) else { return .none }
            } catch where FolderFailure(indexingError: error) != nil {
                if try await isGone(parent, afterFailedListing: error, connection: connection, run: run) {
                    return try await findNewName(
                        of: parent, connection: connection, policy: policy, run: run, rescan: &rescan)
                }
            }
        }
        // The folder above still shows this one, which can be an old answer of the Mac. Or it couldn't be read, and
        // the check that comes next tries that again.
        guard !hasWaitedTooLong(gone.id) else { return .none }
        startWaiting(for: gone.id)
        rescan.undecidedFolderIDs.insert(gone.id)
        return .mayHaveOne
    }

    /// Whether a folder is gone that the catalog has as present, and a check has to find out first if it only has
    /// another name. For whoever finds a photo in it gone.
    func mayHaveNewName(
        _ folder: Folder, connection: RunConnection, run: RunToken, rescan: inout ScheduledRescan
    ) async throws -> Bool {
        guard !folder.isRoot, !folder.isMissing else { return false }
        let absence = try await confirm(Absence(folders: [folder]), in: folder, connection: connection, run: run)
        guard !absence.folders.isEmpty else { return false }
        // Only a look, because whoever asks is in the middle of matching.
        return switch try await findNewName(
            of: folder, connection: connection, policy: .folderOpen, run: run, rescan: &rescan
        ) {
        case .mayHaveOne: true
        case .given, .none: false
        }
    }

    /// Whether this check has found out already that it can't decide yet about one of these folders. Without this,
    /// each of thousands of folders inside would have that one listed again.
    private func isUndecided(_ folders: [Folder], _ rescan: ScheduledRescan) -> Bool {
        folders.contains { rescan.undecidedFolderIDs.contains($0.id) }
    }

    /// All folders around this one, beginning with the one that it is in.
    /// - Throws: `CatalogError.invalidStoredData` if they contain each other. Going up would never end then.
    private func foldersAbove(_ folder: Folder) throws -> [Folder] {
        var (found, ids): ([Folder], Set<Int64>) = ([], [folder.id])
        var last = folder
        while let above = try self.folder(above: last) {
            guard ids.insert(above.id).inserted else { throw CatalogError.invalidStoredData }
            found.append(above)
            last = above
        }
        return found
    }
}
