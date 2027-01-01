import ChidoriDomain
import ChidoriServices

/// Answers for fakes and other small stores in tests and benchmarks, which then only need the
/// functions that they are about.
///
/// They go through all folders with all their photos, which the real library is much too large
/// for. So the app must not depend on this module: without it, `CatalogDatabase` doesn't compile
/// if one of its functions is missing.
public extension CatalogStore {
    /// The real catalog reads all of it in one transaction.
    func indexCoverage() throws -> IndexCoverage? {
        let folders = try folders()
        guard let root = folders.first(where: \.isRoot) else {
            return nil
        }
        return try IndexCoverage(
            root: root,
            folderCounts: folderIndexStateCounts(),
            activeJob: activeIndexJob(),
            failedFolders: failedFolders(),
            nameConflicts: nameConflicts(),
            hasMissingFolders: hasMissingFolders(),
            chosenFolderCounts: chosenFolderIndexStateCounts(),
            hasFoldersToChoose: folders.contains(where: \.isLeftToChoose)
        )
    }

    func photoAndVideoCount(inFolders folderIDs: [Int64]) throws -> Int {
        try folderIDs.reduce(0) { count, folderID in
            try count + mediaItems(inFolder: folderID).count { !$0.isMissing && $0.kind != .unsupported }
        }
    }

    func hasPhotosInSubfolders(of folderID: Int64) throws -> Bool {
        let folders = try folders()
        guard let path = folders.first(where: { $0.id == folderID })?.path else {
            return false
        }
        return try photoAndVideoCount(inFolders: folders.filter { $0.path.isInside(path) }.map(\.id)) > 0
    }

    func lastScheduledRescanAt(volumeID: Int64) throws -> Int64? {
        nil
    }

    func lastCompleteRescanAt(volumeID: Int64) throws -> Int64? {
        nil
    }

    func failedFolders() throws -> [Folder] {
        try folders()
            .filter { $0.failure != nil && !$0.isMissing }
            .sorted { $0.path.canonicalKey < $1.path.canonicalKey }
    }

    func nameConflicts() throws -> [NameConflict] {
        var conflicts: [NameConflict] = []
        for folder in try folders() {
            if let otherName = folder.otherName, !folder.isMissing {
                conflicts.append(NameConflict(kind: .folder, path: folder.path, otherName: otherName))
            }
            for item in try mediaItems(inFolder: folder.id) where !item.isMissing {
                if let otherName = item.otherName {
                    conflicts.append(NameConflict(kind: .file, path: item.path, otherName: otherName))
                }
            }
        }
        return conflicts.sorted { $0.path.canonicalKey < $1.path.canonicalKey }
    }

    func automaticIndexScope() throws -> IndexScope? {
        let folders = try folders()
        return try folders.first(where: \.isRoot).flatMap {
            try IndexScope.automatic(rootID: $0.id, folders: folders)
        }
    }

    func foldersInside(folderID: Int64) throws -> [Folder] {
        let folders = try folders()
        guard let path = folders.first(where: { $0.id == folderID })?.path else { return [] }
        return folders.filter { $0.path.isInside(path) }
    }

    func hasMissingFolders() throws -> Bool {
        try folders().contains(where: \.isMissing)
    }

    func missingFolderIDsWithItems() throws -> Set<Int64> {
        Set(try folders()
            .filter { try $0.isMissing && !mediaItems(inFolder: $0.id).isEmpty }
            .map(\.id))
    }

    func mediaItemIDs(
        inFolder folderID: Int64,
        sortedBy order: StoredSortOrder
    ) throws -> [Int64] {
        if order == .filename {
            return try mediaItemIDs(inFolder: folderID)
        }
        return FolderSort.sorted(try mediaItems(inFolder: folderID), by: order).map(\.id)
    }

    func mediaItemIDs(inFolder folderID: Int64) throws -> [Int64] {
        try mediaItems(inFolder: folderID)
            .sorted {
                if $0.path.canonicalKey != $1.path.canonicalKey {
                    return $0.path.canonicalKey < $1.path.canonicalKey
                }
                return $0.id < $1.id
            }
            .map(\.id)
    }

    func colorLabels(ofItems itemIDs: Set<Int64>) throws -> Set<Label?> {
        Set(try mediaItems(ids: Array(itemIDs)).map(\.colorLabel))
    }

    func ratings(ofItems itemIDs: Set<Int64>) throws -> Set<Rating> {
        Set(try mediaItems(ids: Array(itemIDs)).filter(\.countsForRatings).map(\.rating))
    }

    func mediaItems(ids: [Int64]) throws -> [MediaItem] {
        let wanted = Set(ids.filter { $0 > 0 })
        guard !wanted.isEmpty else {
            return []
        }
        var found: [MediaItem] = []
        for folder in try folders() {
            found.append(contentsOf: try mediaItems(inFolder: folder.id).filter { wanted.contains($0.id) })
        }
        return found.sorted { $0.id < $1.id }
    }
}
