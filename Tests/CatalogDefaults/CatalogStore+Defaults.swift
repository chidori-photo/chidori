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

    func itemIDsWithoutFingerprint(inFolders folderIDs: [Int64]) throws -> [Int64] {
        try folderIDs
            .flatMap { try mediaItems(inFolder: $0) }
            .filter { !$0.isMissing && $0.contentFingerprint == nil }
            .map(\.id)
    }

    func itemIDsWithoutFingerprint(fileSizes: [Int64]) throws -> [Int64] {
        try folders()
            .flatMap { try mediaItems(inFolder: $0.id) }
            .filter { !$0.isMissing && $0.contentFingerprint == nil && fileSizes.contains($0.fileSize) }
            .map(\.id)
    }

    func fileSizes(
        among sizes: [Int64], ofAtMost limit: Int, withoutFingerprintInFolders folderIDs: [Int64]
    ) throws -> Set<Int64> {
        let items = try mediaItems(ids: itemIDsWithoutFingerprint(inFolders: folderIDs))
        return Set(sizes.filter { size in items.count { $0.fileSize == size } <= limit })
    }

    func itemsOfSharedSizes(after last: SizePosition?, limit: Int) throws -> SharedSizesStep {
        let start = last ?? .beforeAll
        let items = try folders()
            .flatMap { try mediaItems(inFolder: $0.id) }
            .sorted { ($0.fileSize, $0.id) < ($1.fileSize, $1.id) }
        let found = items.filter { ($0.fileSize, $0.id) > (start.fileSize, start.itemID) }.prefix(limit)
        return SharedSizesStep(
            items: found
                .filter { item in !item.isMissing && items.count { $0.fileSize == item.fileSize } > 1 }
                .map { ItemOfSharedSize(id: $0.id, shape: FileShape($0), hasFingerprint: $0.contentFingerprint != nil) },
            last: found.count == limit
                ? found.last.map { SizePosition(fileSize: $0.fileSize, itemID: $0.id) } : nil
        )
    }

    func missingFileSizesToMatch(inFolders folderIDs: [Int64]) throws -> Set<Int64> {
        Set(try folderIDs
            .flatMap { try mediaItems(inFolder: $0) }
            .filter { $0.isMissing && $0.canBeMatched }
            .map(\.fileSize))
    }

    func mediaItems(fileSize: Int64, afterID: Int64, limit: Int) throws -> [MediaItem] {
        let found = try folders()
            .flatMap { try mediaItems(inFolder: $0.id) }
            .filter { $0.fileSize == fileSize && $0.id > afterID }
            .sorted { $0.id < $1.id }
        return Array(found.prefix(limit))
    }

    func presentItems(
        fileSize: Int64, fingerprints: [ContentFingerprint], afterID: Int64, limit: Int
    ) throws -> [MediaItem] {
        let found = try mediaItems(fileSize: fileSize, afterID: afterID, limit: .max).filter { item in
            !item.isMissing && item.contentFingerprint.map(fingerprints.contains) ?? false
        }
        return Array(found.prefix(limit))
    }

    func nextFileSizeToMatch(after fileSize: Int64) throws -> Int64? {
        try itemsToMatch().map(\.fileSize).filter { $0 > fileSize }.min()
    }

    func nextFileSizesToMatch(
        after fileSize: Int64, through end: Int64, limit: Int, itemLimit: Int
    ) throws -> [SizeToMatch] {
        var found: [SizeToMatch] = []
        var itemCount = 0
        while found.count < limit, itemCount < itemLimit, found.last?.hasToWait != false,
              let size = try nextFileSizeToMatch(after: found.last?.fileSize ?? fileSize), size <= end {
            let items = try mediaItems(fileSize: size, afterID: 0, limit: .max)
            found.append(SizeToMatch(fileSize: size, hasToWait: try hasToWait(items)))
            itemCount += items.count
        }
        return found
    }

    /// Whether a size with these items has to wait.
    private func hasToWait(_ items: [MediaItem]) throws -> Bool {
        guard items.count <= SizeToMatch.mostItems else { return false }
        let present = items.filter { !$0.isMissing }
        let isHeldUp = try present.contains { item in
            guard item.isProvisional, item.contentFingerprint == nil else { return false }
            let folder = try folder(id: item.folderID)
            return folder?.failure == nil || folder?.wasNeverFinished == false
        }
        let hasCopy = present.contains { item in
            item.canBeMatched && present.contains {
                $0.isProvisional && $0.id != item.id && $0.contentFingerprint == item.contentFingerprint
            }
        }
        return isHeldUp && !hasCopy
    }

    func itemsToMatch(fileSize: Int64, after last: MediaItem?, limit: Int) throws -> [MediaItem] {
        // Swift compares tuples from left to right, as SQLite does with row values.
        func key(_ item: MediaItem) -> (String, Int64) { (item.contentFingerprint?.sha256 ?? "", item.id) }
        let found = try itemsToMatch()
            .filter { item in item.fileSize == fileSize && (last.map { key(item) > key($0) } ?? true) }
            .sorted { key($0) < key($1) }
        return Array(found.prefix(limit))
    }

    func countsOfItemsToMatch(_ fingerprints: [ContentFingerprint]) throws -> [ContentFingerprint: Int] {
        let wanted = Set(fingerprints)
        return Dictionary(grouping: try itemsToMatch().compactMap(\.contentFingerprint)) { $0 }
            .filter { wanted.contains($0.key) }
            .mapValues(\.count)
    }

    func countOfItemsToMatch(fileSize: Int64) throws -> Int {
        try itemsToMatch().count { $0.fileSize == fileSize }
    }

    private func itemsToMatch() throws -> [MediaItem] {
        try folders()
            .flatMap { try mediaItems(inFolder: $0.id) }
            .filter { $0.isProvisional && !$0.isMissing && $0.contentFingerprint != nil }
    }

    func annotatedItemIDsWithoutFingerprint(inFolders folderIDs: [Int64]) throws -> [Int64] {
        try folderIDs
            .flatMap { try mediaItems(inFolder: $0) }
            .filter { !$0.isMissing && $0.isAnnotated && $0.contentFingerprint == nil }
            .map(\.id)
    }

    func annotatedItemIDsWithFingerprint(inFolders folderIDs: [Int64]) throws -> [Int64] {
        try folderIDs
            .flatMap { try mediaItems(inFolder: $0) }
            .filter { !$0.isMissing && $0.isAnnotated && $0.contentFingerprint != nil }
            .map(\.id)
    }

    /// As if nobody labeled anything.
    func itemIDsWithDueRead(among itemIDs: [Int64]) throws -> Set<Int64> { [] }

    /// Such a store doesn't know when an item went missing.
    func missingItemIDsToFollow(inFolders folderIDs: [Int64]) throws -> [Int64] {
        try folderIDs
            .flatMap { try mediaItems(inFolder: $0) }
            .filter { $0.isMissing && $0.isAnnotated && $0.contentFingerprint != nil }
            .map(\.id)
    }

    func missingSince(itemID: Int64) throws -> Int64? {
        try mediaItems(ids: [itemID]).contains(where: \.isMissing) ? 0 : nil
    }

    func itemIDsWithTwins(among itemIDs: [Int64], includingCopies: Bool) throws -> Set<Int64> {
        Set(try twins(ofItems: itemIDs, includingCopies: includingCopies).map(\.item.id))
    }

    func presentTwinIDs(ofMissingItems itemIDs: [Int64], limit: Int) throws -> [Int64] {
        let found = try twins(ofItems: itemIDs, includingCopies: false).filter { $0.item.isMissing && !$0.twin.isMissing }
        return Array(Set(found.map(\.twin.id)).sorted().prefix(limit))
    }

    private func twins(
        ofItems itemIDs: [Int64], includingCopies: Bool
    ) throws -> [(item: MediaItem, twin: MediaItem)] {
        let all = try folders().flatMap { try mediaItems(inFolder: $0.id) }
        return all.filter { itemIDs.contains($0.id) }.flatMap { item in
            all.filter { other in
                other.id != item.id
                    && KnownFile(item).isSameFile(size: other.fileSize, modifiedAt: other.modifiedAt)
                    && (includingCopies || item.contentFingerprint == nil
                        || item.contentFingerprint != other.contentFingerprint)
            }.map { (item, $0) }
        }
    }

    func childFolders(parentID: Int64) throws -> [Folder] {
        try folders().filter { $0.parentID == parentID }.sorted { $0.id < $1.id }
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

    func randomPresentItemPath(
        using random: inout SplitMix64,
        outside folderIDs: [Int64],
        notDirectlyIn folderID: Int64?
    ) throws -> RelativePath? {
        let folders = try folders()
        let excluded = folders.filter { folderIDs.contains($0.id) }.map(\.path)
        return try folders
            .flatMap { try mediaItems(inFolder: $0.id) }
            .filter { item in
                !item.isMissing && item.fileSize > 0 && item.kind != .unsupported
                    && item.folderID != folderID
                    && !excluded.contains { item.path.isInside($0) }
            }
            .randomElement(using: &random)?.path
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

private extension FileShape {
    init(_ item: MediaItem) {
        let (width, height): (Int?, Int?) = switch item.metadata {
        case .photo(let photo): (photo.width, photo.height)
        case .video(let video): (video.width, video.height)
        case .unsupported: (nil, nil)
        }
        self.init(fileSize: item.fileSize, width: width, height: height)
    }
}
