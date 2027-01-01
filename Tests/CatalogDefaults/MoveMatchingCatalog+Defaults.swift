import ChidoriDomain
import ChidoriServices

/// Answers for fakes and other small stores in tests and benchmarks, which then only need the
/// functions that they are about.
///
/// A store that asks for `MoveMatchingCatalog` beside `CatalogStore` gets these, so it only
/// implements the moved-file matching reads that its test is about.
public extension MoveMatchingCatalog where Self: CatalogStore {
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
