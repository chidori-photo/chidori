import ChidoriDomain

/// Reads what matching moved files needs from the catalog: fingerprints, items
/// of a size, twins and the times when items went missing.
///
/// Only the indexer and the app's check of seen photos depend on it. `CatalogDatabase`
/// implements it beside `CatalogStore`; there is still one database.
public protocol MoveMatchingCatalog: Sendable {
    /// Returns the IDs of the items directly in these folders that aren't missing and have no
    /// fingerprint.
    func itemIDsWithoutFingerprint(inFolders folderIDs: [Int64]) throws -> [Int64]
    /// The same for the items of the whole library that have one of these sizes.
    func itemIDsWithoutFingerprint(fileSizes: [Int64]) throws -> [Int64]
    /// Returns those of these sizes that at most `limit` items directly in these folders have,
    /// counting only items that aren't missing and have no fingerprint. Also sizes that none has.
    func fileSizes(
        among sizes: [Int64], ofAtMost limit: Int, withoutFingerprintInFolders folderIDs: [Int64]
    ) throws -> Set<Int64>
    /// Looks through the items of the whole library in the order of their size, and then of their ID,
    /// starting after `last`, or with the first one if it is nil. Returns those that share their size
    /// with another item and aren't missing. Empty files are left out.
    ///
    /// `limit` is how many items it looks at, not how many it returns, so that no step takes long.
    func itemsOfSharedSizes(after last: SizePosition?, limit: Int) throws -> SharedSizesStep
    /// Returns the file sizes of the missing items directly in these folders that a new item can
    /// be matched with. They have a fingerprint, and were compared before or are annotated.
    func missingFileSizesToMatch(inFolders folderIDs: [Int64]) throws -> Set<Int64>
    /// Returns up to `limit` media items of a file size across the whole library, in
    /// ID order, starting after the ID `afterID`. For move matching (#109, #128).
    func mediaItems(fileSize: Int64, afterID: Int64, limit: Int) throws -> [MediaItem]
    /// Returns up to `limit` items of a file size that aren't missing and have one of these
    /// fingerprints, in ID order, starting after the ID `afterID`.
    func presentItems(
        fileSize: Int64, fingerprints: [ContentFingerprint], afterID: Int64, limit: Int
    ) throws -> [MediaItem]
    /// Returns the next larger file size of which there is an item to match: one that
    /// is provisional, isn't missing and has a fingerprint. Nil if there is none.
    func nextFileSizeToMatch(after fileSize: Int64) throws -> Int64?
    /// Returns the next larger file sizes of which there is an item to match, in order: none above `end`,
    /// at most `limit`, and none after the first one that doesn't have to wait (`SizeToMatch`). It ends
    /// sooner once the sizes it returns have `itemLimit` items of any kind together. Empty if there is none.
    func nextFileSizesToMatch(
        after fileSize: Int64, through end: Int64, limit: Int, itemLimit: Int
    ) throws -> [SizeToMatch]
    /// Returns up to `limit` items to match of a file size, sorted by fingerprint and
    /// then ID, starting after the item `last`, or with the first one if it is nil.
    /// So items with the same fingerprint follow each other.
    func itemsToMatch(fileSize: Int64, after last: MediaItem?, limit: Int) throws -> [MediaItem]
    /// Returns how many items to match have each of the fingerprints. Those that none
    /// has are left out.
    func countsOfItemsToMatch(_ fingerprints: [ContentFingerprint]) throws -> [ContentFingerprint: Int]
    /// Returns how many items to match have a file size.
    func countOfItemsToMatch(fileSize: Int64) throws -> Int
    /// Returns the IDs of the items with a label, a rating or keywords directly in these folders
    /// that aren't missing and have no fingerprint. Until they have one, their labels,
    /// ratings and keywords can't follow a move.
    func annotatedItemIDsWithoutFingerprint(inFolders folderIDs: [Int64]) throws -> [Int64]
    /// Returns those of the items that are present and whose files have to be read once more, because
    /// the user gave them something, and they had nothing before and have nothing older by now
    /// (`DueReads`). This is remembered only while chidori runs.
    ///
    /// Until `CatalogWriter.endDueReads`, such an item takes another photo that
    /// `CatalogWriter.upsertMediaItems` finds in its place, with the same size and time.
    func itemIDsWithDueRead(among itemIDs: [Int64]) throws -> Set<Int64>
    /// Returns the IDs of the items with a label, a rating or keywords and a fingerprint directly in
    /// these folders that aren't missing.
    func annotatedItemIDsWithFingerprint(inFolders folderIDs: [Int64]) throws -> [Int64]
    /// Returns the IDs of the missing items with a label, a rating or keywords and a fingerprint directly
    /// in these folders, whose photos may be in the places of twins: those that went missing
    /// after the last complete scheduled rescan ended (`recordScheduledRescan`).
    ///
    /// Items that went missing before the catalog saved when are left out.
    func missingItemIDsToFollow(inFolders folderIDs: [Int64]) throws -> [Int64]
    /// Returns when an item went missing, by the catalog's clock, or nil if it isn't missing. It has another time
    /// each time it goes missing, unless the clock is behind the last complete check, and 0 if that was before the
    /// catalog saved when.
    func missingSince(itemID: Int64) throws -> Int64?
    /// Returns which of these items have a twin: another item, missing or not, with the same
    /// size and, to the second, the same modification time. An item with the same fingerprint
    /// counts only if `includingCopies` is true.
    func itemIDsWithTwins(among itemIDs: [Int64], includingCopies: Bool) throws -> Set<Int64>
    /// Returns up to `limit` twins, in ID order, of those of the given items that are missing.
    /// The twins themselves aren't missing, so one of the photos may be in the place of one.
    /// Copies are left out.
    func presentTwinIDs(ofMissingItems itemIDs: [Int64], limit: Int) throws -> [Int64]
}

/// Only questions that combine others. A requirement gets no answer here: if the real catalog's
/// own one no longer fit, for example after a rename, the compiler would take this one without a
/// word. The answers for tests are in `Tests/CatalogDefaults`.
public extension MoveMatchingCatalog {
    /// Returns the item that is there now in the place of `other`, if its file has this size. It can be
    /// `other` itself.
    ///
    /// Without the size it would have to read the whole folder. Few files have exactly the same one.
    func presentItem(inPlaceOf other: MediaItem, fileSize: Int64) throws -> MediaItem? {
        let limit = 500
        var last: Int64 = 0
        while true {
            let items = try mediaItems(fileSize: fileSize, afterID: last, limit: limit)
            if let found = items.first(where: { !$0.isMissing && $0.isInSamePlace(as: other) }) {
                return found
            }
            guard items.count == limit, let next = items.last?.id else {
                return nil
            }
            last = next
        }
    }
}
