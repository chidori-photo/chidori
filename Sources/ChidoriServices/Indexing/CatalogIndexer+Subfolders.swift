import ChidoriDomain

/// Following up on a folder that the user expanded in the folder tree.
extension CatalogIndexer {
    /// Brings the known subfolders of an expanded folder up to date with its
    /// listing: they take over a new spelling, and those that are really gone are
    /// marked missing (sections 3 and 5 of decision 0017).
    ///
    /// Does nothing while an index job or rescan runs, because it may be reading
    /// these folders. Expanding the folder again later catches up, and so does a
    /// job that covers it. If one starts meanwhile, it takes over, and this
    /// throws `CancellationError`, like a rescan.
    /// - Returns: Whether anything changed.
    public func updateKnownSubfolders(from listing: SubfolderListing) async throws -> Bool {
        guard !listing.renamed.isEmpty || !listing.absent.isEmpty,
              currentRun == nil,
              // A job that a crash left `running` is resumed first.
              try store.activeIndexJob()?.status != .running else {
            return false
        }
        let run = beginRun(.rescan)
        defer { endRun(run) }
        for subfolder in listing.renamed {
            // `.notIndexed` never changes the state of a known folder.
            _ = try currentWriter(for: run).upsertFolder(
                volumeID: listing.folder.volumeID,
                parentID: listing.folder.id,
                path: subfolder.path,
                otherName: subfolder.otherName,
                indexState: .notIndexed
            )
        }
        guard !listing.absent.isEmpty else {
            return true
        }
        let gone = try await confirm(
            Absence(folders: listing.absent),
            in: listing.folder,
            connection: connectToRoot(),
            run: run
        )
        for subfolder in gone.folders {
            _ = try currentWriter(for: run).markFolderMissing(folderID: subfolder.id)
        }
        return !listing.renamed.isEmpty || !gone.folders.isEmpty
    }
}
