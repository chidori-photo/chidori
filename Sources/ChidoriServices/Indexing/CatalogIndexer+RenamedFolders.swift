import ChidoriDomain

/// Finding out which folders that are gone only got another name outside chidori, and giving it to them, so that
/// everything in them stays as it is and nothing has to be read again (issue #643).
///
/// Names, sizes and times of everything inside have to be the same (`FolderLikeness`), and so has the content of
/// every photo with a label, a rating or keywords. Whatever is uncertain goes the long way: the old folder goes
/// missing, the new one is indexed, and matching brings back what it can.
///
/// When this happens, and what the folders do until then, is in `CatalogIndexer+WaitingFolders.swift`.
extension CatalogIndexer {
    /// With more folders gone from one folder, or more new ones in it, none are compared, because each could be
    /// each.
    static let mostFoldersToCompare = 100
    /// With more folders inside, a label would wait for too long (`CatalogWriter.renameFolder`).
    static let mostFoldersInRenamed = 10_000

    /// The user expanded a folder in the tree while folders were compared. What that showed can be newer than what
    /// was found out before.
    private struct ListedInTree: Error {}

    /// Finds out which of the folders that a listing of `parent` no longer shows have another name now, and gives it
    /// to them.
    ///
    /// Whatever ends this, what it has compared is gone with it (`ComparedFolders`), and the next call begins anew.
    /// One check begins only a few times with the same folder before it decides (`ScheduledRescan.mayCompare`).
    ///
    /// It doesn't wait for folders that seem changed or couldn't be read, as matching does before a label moves. No
    /// label moves to another item here, and each stays on the content that it was given to. If the folder itself
    /// was moved elsewhere and this is a copy of it, the copy keeps the labels.
    ///
    /// - Returns: The IDs of all folders that have another path now, those inside included. All others are still gone.
    ///   Or nil if `parent` has to be listed again before anything in it goes missing or is added: an old folder
    ///   isn't surely gone, or is back, a new one is gone by now, the user has expanded a folder meanwhile, or this
    ///   check has begun too often. Others can have got their new names all the same, as `rescan.changes` says.
    func takeNewNames(
        _ names: PossibleNewNames, in parent: Folder,
        connection: RunConnection, run: RunToken, rescan: inout ScheduledRescan
    ) async throws -> Set<Int64>? {
        /// One that is there could be wrongly taken for another.
        func areGone(_ folders: [Folder]) async throws -> Bool {
            try await confirm(Absence(folders: folders), in: parent, connection: connection, run: run)
                .folders.count == folders.count
        }
        guard rescan.mayCompare(in: parent.id) else { return nil }
        var compared = ComparedFolders(names)
        do {
            guard try await areGone(names.gone) else { return nil }
            var renamedIDs: Set<Int64> = []
            if try await canBeCompared(names.gone, run: run) {
                guard let pairs = try await likeFolders(&compared, connection: connection, run: run) else { return nil }
                var hasToWait = false
                for pair in pairs {
                    guard let old = names.gone.first(where: { $0.id == pair.goneID }) else { continue }
                    switch try await giveNewName(
                        pair.newPath, to: old, &compared, connection: connection, run: run, rescan: &rescan
                    ) {
                    case .given(let ids): renamedIDs.formUnion(ids)
                    case .isAnotherFolder: continue
                    case .hasToWait: hasToWait = true
                    }
                }
                guard !hasToWait else { return nil }
                // Comparing can take many minutes, and whoever called this marks the others missing now.
                guard try await areGone(names.gone.filter { !renamedIDs.contains($0.id) }) else { return nil }
            }
            rescan.noteCompared(in: parent.id)
            return renamedIDs
        } catch is ListedInTree {
            return nil
        }
    }

    /// Nothing is renamed without this, and no `await` comes between. Everything else on this actor can run during an
    /// `await`. Whatever lists a folder in a run of its own ends this one (`checkCanContinue`), but expanding a folder
    /// in the tree needs no `RunToken`.
    private func requireNoListingInTree(since compared: ComparedFolders) throws {
        guard compared.names.treeListings == treeListings else { throw ListedInTree() }
    }

    /// As `giveWay(_:)`. Also ends a comparison that can't lead to a new name anymore, which could go on for minutes.
    private func giveWay(_ run: RunToken, comparing compared: ComparedFolders) async throws {
        try await giveWay(run)
        try requireNoListingInTree(since: compared)
    }

    // MARK: - Comparing names, sizes and times

    /// Whether the catalog knows enough about all of these folders. If one can't be compared, none is, because that
    /// one could be the right one for any new folder.
    private func canBeCompared(_ gone: [Folder], run: RunToken) async throws -> Bool {
        for old in gone {
            try await giveWay(run)
            let inside = try store.foldersInside(folderID: old.id)
            guard inside.count <= Self.mostFoldersInRenamed else { return false }
            let folders = [old] + inside
            // Indexing stopped in the middle of it. If it is missing, it only matters if the new folder has it
            // (`FolderLikeness.unknown`).
            for folder in folders where folder.wasNeverFinished && !folder.isMissing {
                guard try store.mediaItemIDs(inFolder: folder.id).isEmpty else { return false }
            }
            for batch in batches(of: folders.map(\.id), size: Self.folderSearchSize) {
                try await giveWay(run)
                guard try store.annotatedItemIDsWithoutFingerprint(inFolders: batch).isEmpty else { return false }
            }
        }
        return true
    }

    /// The pairs of which nobody can doubt that they are the same folder, as far as names, sizes and times tell.
    /// Nil if a new folder can't be read because it is gone.
    private func likeFolders(
        _ compared: inout ComparedFolders, connection: RunConnection, run: RunToken
    ) async throws -> [LikeFolders]? {
        var outcomes: [FolderPairOutcome] = []
        var left = compared.names.new.map { (new: $0.path, gone: compared.names.gone) }
        // What couldn't be read is tried once more after everything else. That can lead to folders that nobody
        // has tried yet, so there can be more rounds than two.
        while !left.isEmpty {
            var later: [(new: RelativePath, gone: [Folder])] = []
            for (new, undecided) in left {
                let found = try await compare(undecided, with: new, &compared, connection: connection, run: run)
                outcomes += found.values
                if found.values.contains(.unreadable), let old = undecided.first,
                   try await isGone(new, insteadOf: old, connection: connection) {
                    return nil
                }
                let rest = undecided.filter { found[$0.id] == nil }
                if !rest.isEmpty { later.append((new, rest)) }
            }
            left = later
        }
        return LikeFolders.certain(among: outcomes)
    }

    /// A folder that is known in one of the gone folders, and where it has to be in the new one.
    private struct Place {
        let old: Folder
        let folder: Folder
        let path: RelativePath
    }

    /// Compares folders that are gone with a new one, level by level. Each folder in the new one is listed once for
    /// all of them, because that takes long and the others only cost reads of the catalog.
    ///
    /// - Returns: The outcomes by the IDs of the gone folders. One of which a part couldn't be listed once has none,
    ///   and is left for later.
    private func compare(
        _ gone: [Folder], with new: RelativePath, _ compared: inout ComparedFolders,
        connection: RunConnection, run: RunToken
    ) async throws -> [Int64: FolderPairOutcome] {
        var outcomes: [Int64: FolderPairOutcome] = [:]
        // Something else in them can still differ, which would decide it.
        var laterIDs: Set<Int64> = []
        var unreadableIDs: Set<Int64> = []
        var filesWithContent: [Int64: Int] = [:]
        var level = gone.map { Place(old: $0, folder: $0, path: new) }
        while !level.isEmpty {
            var next: [Place] = []
            for (_, places) in Dictionary(grouping: level, by: \.path.canonicalKey).sorted(by: { $0.key < $1.key }) {
                var listed: ListedPlace?
                for place in places where outcomes[place.old.id] == nil {
                    try await giveWay(run, comparing: compared)
                    let id = place.old.id
                    switch try await compare(
                        place, of: new, &compared, listed: &listed, connection: connection, run: run
                    ) {
                    case .fits(let fitting):
                        filesWithContent[id, default: 0] += fitting.filesWithContent
                        for folder in fitting.subfolders {
                            let path = try Self.path(folder.path, ifIn: place.old.path, was: new)
                            next.append(Place(old: place.old, folder: folder, path: path))
                        }
                    case .fitsUnlisted: break
                    case .later: laterIDs.insert(id)
                    case .unreadable: unreadableIDs.insert(id)
                    case .different: outcomes[id] = .different
                    case .unknown: outcomes[id] = .unknown
                    }
                }
            }
            level = next
        }
        for old in gone where outcomes[old.id] == nil && !laterIDs.contains(old.id) {
            outcomes[old.id] = unreadableIDs.contains(old.id) ? .unreadable : .fits(LikeFolders(
                goneID: old.id, newPath: new, filesWithContent: filesWithContent[old.id] ?? 0))
        }
        return outcomes
    }

    /// The answers of `FolderLikeness` for one folder, and why there is none.
    private enum PlaceComparison {
        case fits(ComparedFolders.FittingFolder)
        case fitsUnlisted
        case different
        case unknown
        case later
        case unreadable
    }

    /// - Parameter listed: The listing of the place, if it was listed already for another gone folder.
    private func compare(
        _ place: Place, of new: RelativePath, _ compared: inout ComparedFolders, listed: inout ListedPlace?,
        connection: RunConnection, run: RunToken
    ) async throws -> PlaceComparison {
        if let known = compared.likeness(of: place.old, and: new).fitting[place.folder.id] {
            return .fits(known)
        }
        // Before the listing, so that what goes missing after it doesn't count as absent.
        let known = try store.mediaItems(inFolder: place.folder.id)
        let subfolders = try store.childFolders(parentID: place.folder.id)
        switch FolderLikeness.beforeListing(
            place.folder, hasItems: !known.isEmpty, knowsSubfolders: !subfolders.isEmpty
        ) {
        case .hasToBeListed: break
        case .fitsUnlisted: return .fitsUnlisted
        case .unknown: return .unknown
        }
        if listed == nil {
            listed = try await list(place, of: new, &compared, connection: connection)
            // A newer run may have decided about these folders meanwhile.
            try checkCanContinue(run)
        }
        let listing: FolderLikeness.Listing
        switch listed {
        case .listing(let found): listing = found
        case .later, nil: return .later
        case .unreadable: return .unreadable
        }
        switch FolderLikeness.compare(place.folder, items: known, subfolders: subfolders, with: listing) {
        case .unknown: return .unknown
        case .different: return .different
        case .fits(let fit):
            let inAbsentFolders = try await itemIDs(inside: fit.absentSubfolders, run: run)
            let fitting = ComparedFolders.FittingFolder(
                filesWithContent: fit.filesWithContent, subfolders: fit.subfolders,
                absentItemIDs: fit.absentItemIDs.union(inAbsentFolders))
            compared.pairs[.init(place.old, new), default: .init()].fitting[place.folder.id] = fitting
            return .fits(fitting)
        }
    }

    private enum ListedPlace {
        case listing(FolderLikeness.Listing)
        /// It couldn't be listed once, and is tried again after everything else.
        case later
        /// Not the second time either.
        case unreadable
    }

    private func list(
        _ place: Place, of new: RelativePath, _ compared: inout ComparedFolders, connection: RunConnection
    ) async throws -> ListedPlace {
        let folder = try Self.folder(place.folder, at: place.path)
        do {
            let entries = try await listEntries(of: folder, mountPath: connection.mount.path)
            return .listing(FolderLikeness.Listing(
                subfolders: Self.listedEntries(entries, of: .directory, in: folder) { _ in nil }.map {
                    .init(path: $0.path, otherName: $0.otherName)
                },
                files: Self.listedEntries(entries, of: .regularFile, in: folder) { _ in nil }.map {
                    .init(
                        path: $0.path, otherName: $0.otherName, fileSize: $0.entry.fileSize,
                        modifiedAt: $0.entry.modifiedAt)
                }))
        } catch where FolderFailure(indexingError: error) != nil {
            try await requireConnection(connection, after: Self.folder(place.old, at: new))
            return compared.failedFolders.insert(place.path).inserted ? .later : .unreadable
        }
    }

    /// All items in missing folders that the new folder doesn't have. Also those without a label, because the user
    /// can give them one before the folder gets its name.
    private func itemIDs(inside missing: [Folder], run: RunToken) async throws -> Set<Int64> {
        var ids: Set<Int64> = []
        for folder in missing {
            for inside in [folder] + (try store.foldersInside(folderID: folder.id)) {
                try await giveWay(run)
                ids.formUnion(try store.mediaItemIDs(inFolder: inside.id))
            }
        }
        return ids
    }

    // MARK: - Comparing photos, and the new name

    private enum NewName {
        /// To all of these folders.
        case given(folderIDs: Set<Int64>)
        /// Or nobody can tell.
        case isAnotherFolder
        /// The old folder is back, or the new one is gone.
        case hasToWait
    }

    /// Gives a folder its new name once the catalog agrees that every photo with a label, a rating or keywords was
    /// compared. The catalog says which ones are left, in the transaction that would give the name. So nobody
    /// can forget one, also not one that the user has just labeled.
    private func giveNewName(
        _ new: RelativePath, to old: Folder, _ compared: inout ComparedFolders,
        connection: RunConnection, run: RunToken, rescan: inout ScheduledRescan
    ) async throws -> NewName {
        while true {
            // Before each try, also the first one: without labels, nothing comes between that and the new name.
            guard try await isStillRenamed(old, to: new, connection: connection, run: run) else { return .hasToWait }
            switch try rename(old, to: new, compared, run: run) {
            case .renamed(let ids):
                // It can only cause more lookups.
                rememberedLookups.notePhotoLeft()
                rescan.changes.hasFolderChanges = true
                rescan.changes.itemFolderIDs.formUnion(ids)
                rescan.recordNewName(of: old.id, renamedIDs: ids)
                return .given(folderIDs: ids)
            case .unprovable, .refused:
                return .isAnotherFolder
            case .unproven(let itemIDs):
                switch try await comparePhotos(
                    itemIDs, of: old, in: new, &compared, connection: connection, run: run, rescan: &rescan
                ) {
                case .same: continue
                case .different: return .isAnotherFolder
                case .unreadable:
                    return try await isGone(new, insteadOf: old, connection: connection) ? .hasToWait : .isAnotherFolder
                }
            }
        }
    }

    private func rename(
        _ old: Folder, to new: RelativePath, _ compared: ComparedFolders, run: RunToken
    ) throws -> FolderRename {
        try requireNoListingInTree(since: compared)
        let likeness = compared.likeness(of: old, and: new)
        return try currentWriter(for: run).renameFolder(
            old.id, from: old.path, to: new, compared: likeness.photos, absent: likeness.absentItemIDs)
    }

    /// Opens both folders once more. The old one last, because a wrong answer about it does more harm: the
    /// folder would lose its name although it is there.
    private func isStillRenamed(
        _ old: Folder, to new: RelativePath, connection: RunConnection, run: RunToken
    ) async throws -> Bool {
        let place = try Self.folder(old, at: new)
        guard case .there = try await lookUp(new, as: .directory, opening: true, in: place, connection: connection) else {
            return false
        }
        let absence = try await confirm(Absence(folders: [old]), in: old, connection: connection, run: run)
        return !absence.folders.isEmpty
    }

    private func isGone(
        _ new: RelativePath, insteadOf old: Folder, connection: RunConnection
    ) async throws -> Bool {
        let place = try Self.folder(old, at: new)
        guard case .gone = try await lookUp(new, as: .directory, opening: true, in: place, connection: connection) else {
            return false
        }
        // During an outage, macOS can say so too.
        try await requireConnection(connection, after: place)
        return true
    }

    private enum PhotoComparison {
        case same, different
        /// One couldn't be read twice.
        case unreadable
    }

    private struct PhotoToCompare: Sendable {
        let item: MediaItem
        let folder: RelativePath
    }

    /// Reads the files of these items in the new folder, and compares each with the fingerprint that the catalog
    /// has for it now. Those that couldn't be read once come last. Ends early if one is another photo.
    ///
    /// They count for the check's limit, but it doesn't stop them: the folder keeps its old name until they are read.
    private func comparePhotos(
        _ itemIDs: [Int64], of old: Folder, in new: RelativePath, _ compared: inout ComparedFolders,
        connection: RunConnection, run: RunToken, rescan: inout ScheduledRescan
    ) async throws -> PhotoComparison {
        // All of the new folder is in doubt if one file in it can't be read, because it can have got a third name.
        let place = try Self.folder(old, at: new)
        var failedIDs: [Int64] = []
        var folders: [Int64: RelativePath] = [:]
        for isLastTry in [false, true] {
            var left = batches(of: isLastTry ? failedIDs : itemIDs, size: batchSize)[...]
            // The next one last, so that taking it moves no others.
            var items: [MediaItem] = []
            var result = PhotoComparison.same
            try await readFiles(
                atMost: { reader.maxReadsOfACheck }, connection: connection, run: run
            ) { _ -> FileToRead<PhotoToCompare>? in
                guard result == .same else { return nil }
                while items.isEmpty, let batch = left.popFirst() {
                    items = try store.mediaItems(ids: batch).reversed()
                }
                guard let item = items.popLast() else { return nil }
                let folder = try folders[item.folderID]
                    ?? Self.path(self.folder(of: item).path, ifIn: old.path, was: new)
                folders[item.folderID] = folder
                rescan.countRead()
                return FileToRead(
                    listed: ListedFile(
                        path: try RelativePath(folder.displayPath + "/" + item.path.lastComponent, inside: folder),
                        otherName: nil, fileSize: item.fileSize, modifiedAt: item.modifiedAt),
                    folder: place, readsMedia: false, readsFingerprint: true,
                    context: PhotoToCompare(item: item, folder: folder)
                )
            } use: { file, reading in
                let item = file.context.item
                if let fingerprint = reading.fingerprint {
                    if fingerprint == item.contentFingerprint {
                        // The file has this size and time, or reading it would have failed.
                        let photo = ComparedPhoto(modifiedAt: item.modifiedAt, fingerprint: fingerprint)
                        compared.pairs[.init(old, new), default: .init()].photos[item.id] = photo
                    } else {
                        result = .different
                    }
                } else if reading.showsOtherFile {
                    result = .different
                } else if isLastTry {
                    result = .unreadable
                } else {
                    failedIDs.append(item.id)
                }
                reportCheck(rescan.countPhoto(isLabeled: true), in: file.context.folder, run: run)
                try await giveWay(run, comparing: compared)
            }
            guard result == .same else { return result }
        }
        return .same
    }

    // MARK: - Small helpers

    /// Where a folder inside `old` is if that is called `new` now.
    /// - Throws: `CatalogError.invalidStoredData` if its path doesn't begin with that of `old`.
    private static func path(
        _ path: RelativePath, ifIn old: RelativePath, was new: RelativePath
    ) throws -> RelativePath {
        // Bytes, because for a string, a slash and an accent after it are one character.
        let (bytes, oldBytes) = (path.displayPath.utf8, old.displayPath.utf8)
        let rest = bytes.dropFirst(oldBytes.count)
        guard bytes.starts(with: oldBytes), rest.isEmpty || rest.first == UInt8(ascii: "/") else {
            throw CatalogError.invalidStoredData
        }
        return try RelativePath(new.displayPath + String(Substring(rest)))
    }

    /// Stands for a known folder in its new place, which the catalog doesn't have yet. For reading there, and for
    /// connection checks: those read no file that is known in it, and none in the new place.
    private static func folder(_ known: Folder, at path: RelativePath) throws -> Folder {
        try Folder(
            id: known.id, volumeID: known.volumeID, parentID: known.parentID, path: path, indexState: .notIndexed)
    }
}
