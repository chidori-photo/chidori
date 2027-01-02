import ChidoriDomain

/// Following up on a folder that the user expanded in the folder tree.
extension CatalogIndexer {
    /// Brings the known subfolders of an expanded folder up to date with its
    /// listing: they take over a new spelling, those that came back are no longer
    /// missing, and those that are really gone are (sections 3 and 5 of decision
    /// 0017).
    ///
    /// A check can save something between the listing and this. Then nothing is
    /// done, because what the listing doesn't show may only have another name by
    /// now (`FolderWithSubfolders.isUnchanged`). Expanding the folder again
    /// catches up. The NAS can also have changed, so each of these folders is
    /// looked up again first; otherwise one that was deleted meanwhile would come
    /// back.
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
        guard try isAsListed(listing),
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

    /// Whether the catalog still has what it had when the listing was saved.
    private func isAsListed(_ listing: SubfolderListing) throws -> Bool {
        guard let folder = try store.folder(id: listing.folder.id) else { return false }
        let present = try store.childFolders(parentID: folder.id).filter { !$0.isMissing }
        return FolderWithSubfolders(folder: folder, subfolders: present)
            .isUnchanged(since: FolderWithSubfolders(folder: listing.folder, subfolders: listing.subfolders))
    }
}
