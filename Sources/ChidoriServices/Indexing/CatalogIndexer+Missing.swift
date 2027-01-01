import ChidoriDomain

/// Finding out which files and folders are gone from the NAS, and which came
/// back (section 3 of decision 0017).
extension CatalogIndexer {
    /// Lookups that take longer don't count: the connection may have dropped
    /// and recovered meanwhile (decision 0016).
    static let maxLookupMilliseconds: Int64 = 5_000

    /// The files and folders that a listing no longer shows and that are really
    /// gone.
    struct ConfirmedAbsence {
        var items: [MediaItem] = []
        var folders: [Folder] = []
        /// Whether something couldn't be decided. It still counts as present,
        /// and the next rescan tries again.
        var isUndecided = false
    }

    enum LookupResult {
        case there
        case gone
        /// It took too long to trust the answer.
        case tooSlow
        /// Another error, or no answer within the time limit.
        case failed
    }

    /// Looks up every absent file and folder by its own name.
    ///
    /// A listing alone proves nothing, because it could be empty or cut short by
    /// mistake. The connection must work before and after the lookups, since
    /// during an outage macOS can also say that a file isn't there. One check
    /// before and one after cover all of them.
    ///
    /// Folders are opened, because the Mac can go on saying that one is gone, or still there, for a while after
    /// that has changed. A label could then go to a copy of a photo that is back. Photos are opened only right
    /// before a label, rating or keyword moves (`opensPhotos`). Otherwise they are only looked up: that is a third
    /// of the round trips or less, and a hundred thousand of them can be deleted at once. A photo that is wrongly
    /// marked missing keeps everything that it has, and is found once its folder is listed, within a week.
    ///
    /// With `itemsPerStep`, there is a check after so many files, and `save` gets those that are gone
    /// right after it. Then a check that makes way hasn't lost them.
    /// - Parameter opensPhotos: Whether to open photos too, because a label that is about to move rests on them.
    /// - Throws: `IndexingError.volumeDisconnected` if a check fails.
    func confirm(
        _ absence: Absence,
        in folder: Folder,
        connection: RunConnection,
        run: RunToken,
        opensPhotos: Bool = false,
        itemsPerStep: Int = .max,
        save: ([MediaItem]) throws -> Void = { _ in }
    ) async throws -> ConfirmedAbsence {
        guard !absence.isEmpty else {
            return ConfirmedAbsence()
        }
        guard try await requireConnection(connection, after: folder, absence: absence) else {
            return ConfirmedAbsence(isUndecided: true)
        }

        /// Returns whether the path is gone; nil means that nobody knows.
        func isGone(_ path: RelativePath, _ kind: FileEntryKind, opening: Bool) async throws -> Bool? {
            try checkCanContinue(run)
            switch try await lookUp(path, as: kind, opening: opening, in: folder, connection: connection) {
            case .there:
                return false
            case .gone:
                return true
            case .tooSlow:
                return nil
            case .failed:
                try await requireConnection(connection, after: folder, absence: absence)
                return nil
            }
        }

        var confirmed = ConfirmedAbsence()
        var isUndecided = false
        var goneFolders: [Folder] = []
        for missing in absence.folders {
            switch try await isGone(missing.path, .directory, opening: true) {
            case true?: goneFolders.append(missing)
            case false?: break
            case nil: isUndecided = true
            }
        }
        var rest = absence.items[...]
        // At least once, for the folders.
        repeat {
            var gone: [MediaItem] = []
            for item in rest.prefix(itemsPerStep) {
                switch try await isGone(item.path, .regularFile, opening: opensPhotos) {
                case true?: gone.append(item)
                case false?: break
                case nil: isUndecided = true
                }
            }
            rest = rest.dropFirst(itemsPerStep)
            guard try await requireConnection(connection, after: folder, absence: absence) else {
                confirmed.isUndecided = true
                return confirmed
            }
            try checkCanContinue(run)
            confirmed.folders = goneFolders
            confirmed.items += gone
            try save(gone)
        } while !rest.isEmpty
        confirmed.isUndecided = isUndecided
        return confirmed
    }

    /// So few that a label isn't held up, and so many that a large folder doesn't take long.
    private static let missingPerStep = 500

    /// Marks a folder that is gone missing, with everything inside it, and returns the IDs of all these
    /// folders.
    ///
    /// It does so in steps, and labels and folders that the user opens go in between. If it is
    /// interrupted, the folder itself isn't missing yet, so the next check or index job finds out that
    /// it is gone, and goes on.
    func markMissing(_ folder: Folder, run: RunToken) async throws -> Set<Int64> {
        // Damaged data ends it here, before the first step.
        let inside = try store.foldersInside(folderID: folder.id)
        while true {
            let isDone = try currentWriter(for: run)
                .markFolderMissing(folderID: folder.id, limit: Self.missingPerStep)
            rememberedLookups.notePhotoLeft()
            if isDone {
                let missingIDs = Set(inside.map(\.id)).union([folder.id])
                // Nobody looks for a new name of what is missing.
                for id in waitingSince.keys where missingIDs.contains(id) { stopWaiting(for: id) }
                return missingIDs
            }
            await Task.yield()
            try checkCanContinue(run)
        }
    }

    /// Decides what a failed listing of `folder` means. Returns true if the
    /// folder is gone, and false if it is there but can't be read, or if nobody
    /// can tell because nothing has been indexed yet.
    /// - Throws: `IndexingError.volumeDisconnected` if the volume disconnected.
    ///   Every folder is inside the root folder, so a problem with that one is a
    ///   problem with the volume too. In a new catalog the connection check
    ///   can't notice it, because there is no file to read yet.
    func isGone(
        _ folder: Folder,
        afterFailedListing error: any Error,
        connection: RunConnection,
        run: RunToken
    ) async throws -> Bool {
        let nothingIsThere: Bool
        switch error {
        case IndexingError.fileSystemFailure(_, .notFound), IndexingError.fileSystemFailure(_, .notDirectory):
            nothingIsThere = true
        default:
            nothingIsThere = false
        }
        guard nothingIsThere, !folder.isRoot else {
            try await requireConnection(connection, after: folder)
            if folder.isRoot {
                throw IndexingError.volumeDisconnected(folderID: folder.id)
            }
            return false
        }
        let confirmed = try await confirm(
            Absence(folders: [folder]),
            in: folder,
            connection: connection,
            run: run
        )
        return !confirmed.folders.isEmpty
    }

    /// Looks up folders on the NAS and returns those that are there. They are no
    /// longer missing then, but what is inside them still is. The catalog also
    /// takes over the names they have in `folders`. The folders that these are in must not
    /// be missing, or the catalog refuses them.
    ///
    /// Finding a folder needs no connection check. If the answer was wrong,
    /// nothing is lost: reading the folder fails next, or the next check finds it.
    func findAgain(
        _ folders: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> [Folder] {
        var found: [Folder] = []
        for folder in folders {
            try checkCanContinue(run)
            switch try await lookUp(
                folder.path, as: .directory, opening: false, in: folder, connection: connection
            ) {
            case .there:
                found.append(try currentWriter(for: run).upsertFolder(
                    volumeID: folder.volumeID,
                    parentID: folder.parentID,
                    path: folder.path,
                    otherName: folder.otherName,
                    foundBy: .other
                ))
                rescan.changes.hasFolderChanges = true
                rescan.record(.returnedFolder(folder.id), in: folder.id)
            case .gone, .tooSlow:
                break
            case .failed:
                try await requireConnection(connection, after: folder)
            }
            rescan.lookedUpFolderIDs.insert(folder.id)
        }
        return found
    }

    /// Something of another kind counts as gone, such as a file where a folder
    /// was.
    ///
    /// - Parameter opening: Whether to open it, so that the answer is never an old one of the Mac
    ///   (`FileSystem.openedEntry`).
    func lookUp(
        _ path: RelativePath,
        as kind: FileEntryKind,
        opening: Bool,
        in folder: Folder,
        connection: RunConnection
    ) async throws -> LookupResult {
        let fileSystem = self.fileSystem
        let clock = self.clock
        let mountPath = connection.mount.path
        let absolutePath = Self.absolutePath(mountPath: mountPath, relative: path)
        do {
            // Timed on the read's own thread, so that waiting for a free thread
            // doesn't count.
            let (found, duration) = try await reader.read {
                let start = clock.nowMilliseconds()
                let found = opening
                    ? try fileSystem.openedEntry(atPath: absolutePath, onVolumeAt: mountPath)?.kind
                    : try fileSystem.entryKind(atPath: absolutePath)
                return (found, clock.nowMilliseconds() - start)
            }
            if found == kind {
                return .there
            }
            // The Mac's clock may be set back meanwhile.
            return (0...Self.maxLookupMilliseconds).contains(duration) ? .gone : .tooSlow
        } catch FileSystemError.unavailable {
            throw IndexingError.volumeDisconnected(folderID: folder.id)
        } catch is FileSystemError {
            return .failed
        } catch NASReadError.timedOut {
            return .failed
        }
    }
}
