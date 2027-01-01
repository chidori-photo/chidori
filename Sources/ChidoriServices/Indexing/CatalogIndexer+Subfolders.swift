import ChidoriDomain

/// Following up on a folder that the user expanded in the folder tree.
extension CatalogIndexer {
    /// Brings the known subfolders of an expanded folder up to date with its
    /// listing: they take over a new spelling, those that came back are no longer
    /// missing, and those that are really gone are (sections 3 and 5 of decision
    /// 0017).
    ///
    /// The listing may be older than what an index job or rescan found out since.
    /// So each of these folders is looked up again first; otherwise one that was
    /// deleted meanwhile would come back. If the listed folder itself went missing
    /// since, nothing is looked up: it has to be found again before what is in it, by
    /// expanding the folder above it or by a scheduled rescan.
    ///
    /// Does nothing while an index job or rescan runs, because it may be reading
    /// these folders. Expanding the folder again later catches up, and so does a
    /// job that covers it. If one starts meanwhile, it takes over, and this
    /// throws `CancellationError`, like a rescan.
    /// - Returns: Whether anything changed.
    public func updateKnownSubfolders(from listing: SubfolderListing) async throws -> Bool {
        try await noticingLostVolume { try await saveKnownSubfolders(from: listing) }
    }

    private func saveKnownSubfolders(from listing: SubfolderListing) async throws -> Bool {
        let folderID = listing.folder.id
        // Whoever compares folders right now begins anew, whichever folder this is: it can be the old one, or be in
        // it. That holds up little, because the tree lists only folders that may have changed.
        treeListings += 1
        guard currentRun == nil else { return false }
        guard !listing.changed.isEmpty || !listing.absent.isEmpty else {
            stopWaiting(for: folderID)
            return false
        }
        guard try store.folder(id: folderID)?.isMissing == false,
              // A job that a crash left `running` is resumed first.
              try store.activeIndexJob()?.status != .running else {
            return false
        }
        let run = beginRun(.rescan)
        defer { endRun(run) }
        let connection = try await connectToRoot()
        // No rescan of the library: what this notes down isn't needed.
        var rescan = ScheduledRescan()
        let found = try await findAgain(
            listing.changed, connection: connection, run: run, rescan: &rescan
        )
        let gone = try await confirm(
            Absence(folders: listing.absent),
            in: listing.folder,
            connection: connection,
            run: run
        )
        for subfolder in gone.folders {
            _ = try await markMissing(subfolder, run: run)
        }
        // `ListSubfolders` has added all new folders in it. So once the old ones are missing, nobody waits for a name.
        // Otherwise a check has to find out the rest.
        if gone.folders.count == listing.absent.count { stopWaiting(for: folderID) }
        return !found.isEmpty || !gone.folders.isEmpty
    }
}
