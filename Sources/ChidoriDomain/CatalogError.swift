/// Typed errors returned by catalog use cases and ports.
///
/// The domain and services expose these codes instead of GRDB or SQLite
/// errors or user-facing sentences; the presentation layer decides the copy.
public enum CatalogError: Error, Equatable, Sendable {
    /// The catalog already has its single root folder (decision 0003 / D2).
    case rootFolderAlreadyExists
    /// The catalog has no root folder yet.
    case rootFolderNotFound
    /// No folder with this catalog ID exists.
    case folderNotFound(Int64)
    /// This folder is missing, so it can't be indexed, and nothing can be saved as present
    /// inside it.
    case folderMissing(Int64)
    /// An index scope selection is empty, contains invalid IDs, or an automatic job covers
    /// the whole root.
    case invalidIndexScope
    /// A caller supplied a malformed index-scope plan.
    case invalidIndexScopePlan
    /// A folder index-state change violates the legal transition table (D19).
    case invalidIndexTransition(from: IndexState, to: IndexState)
    /// A planned folder change no longer matches the stored folder state.
    case indexStateConflict(folderID: Int64, expected: IndexState, actual: IndexState)
    /// The catalog already has a queued, running or interrupted indexing job.
    case indexJobAlreadyActive
    /// A job status change violates the legal job transition table.
    case invalidIndexJobTransition(from: IndexJobStatus, to: IndexJobStatus)
    /// A job cannot complete while folders in its scope are still `indexing`.
    case indexScopeIncomplete
    /// The persistence adapter failed to read or write the catalog.
    case storageFailure
    /// There was no room on the Mac's disk for the change. SQLite took the whole change back, so the
    /// catalog is as it was before.
    case macFull
    /// SQLite found the catalog's file damaged, or it isn't a catalog at all.
    case damaged
    /// The catalog has migrations this build doesn't know, usually because a
    /// newer version of chidori made them.
    case unknownMigrations
    /// A stored row violates the domain's canonical encoding or value rules.
    case invalidStoredData
    /// Technical metadata has an out-of-range dimension, duration or codec.
    case invalidTechnicalMetadata
    /// A media item has invalid identity, size, kind or metadata pairing.
    case invalidMediaItem
    /// A content fingerprint has an invalid size or hash encoding.
    case invalidContentFingerprint
    /// A folder row or lookup has an invalid parent, volume or path shape, or facts about a folder
    /// contradict each other.
    case invalidFolder
    /// A media item ID snapshot has an invalid folder or duplicate/non-positive IDs.
    case invalidIDSnapshot
    /// Two items would have the same path, or one batch spells a path in two ways.
    case pathCollision(volumeID: Int64, canonicalKey: String)
    /// Index coverage counts or the active job are inconsistent with the root.
    case invalidIndexCoverage
    /// No media item with this catalog ID exists.
    case mediaItemNotFound(Int64)
    /// The media item has another place or file now than the one it was shown with.
    case mediaItemMoved(Int64)
    /// The media item exists but is not currently marked missing.
    case mediaItemNotMissing(Int64)
    /// No keyword with this catalog ID exists.
    case keywordNotFound(Int64)
    /// This other keyword in the same place already has the name.
    case keywordNameTaken(by: Int64)
    /// Keywords contain each other, or share an ID or a name under one parent.
    case invalidKeywordTree
    /// The moves of one step name a keyword twice, or come without a keyword or photos to
    /// give it to.
    case invalidKeywordMoves
    /// None of the items can get keywords (`MediaItem.canGetKeywords`).
    case noItemCanGetKeywords
    /// The name for a color label is longer than `LabelName.maxLength`.
    case labelNameTooLong
    /// This other color label is called that, or it is the word for its color.
    case labelNameTaken(by: Label)
    /// A color label can't be called what the choice without a label is called.
    case labelNameMeansNone
    /// Nothing visible is left of the name of a collection or a collection folder.
    case invalidCollectionName
    /// The rules of a smart collection have an empty group, too many levels or too many rules.
    case invalidRuleTree
    /// No smart collection with this catalog ID exists.
    case smartCollectionNotFound(Int64)
    /// With these rules, the first of these smart collections would use itself. Each one
    /// uses the next, and the last one uses the first.
    case smartCollectionLoop([CollectionReference])
    /// The rules of these smart collections name the one to delete, or one that is in the
    /// collection folder to delete.
    case smartCollectionInUse(by: [CollectionReference])
    /// No collection folder with this catalog ID exists.
    case collectionFolderNotFound(Int64)
    /// This other collection or folder in the same collection folder already has the name.
    case collectionNameTaken(by: CollectionEntry)
    /// The collection folder with this ID would be inside itself, directly or through others.
    case collectionFolderInsideItself(Int64)
    /// Something changed in the collection folder since the user was asked about deleting it.
    /// This is what it would delete now.
    case collectionFolderChanged(CollectionFolderContents)
    /// This collection or collection folder isn't as the change left it that was to be undone.
    case collectionEntryChanged(CollectionEntry)
    /// Collection folders contain each other, share an ID or are inside one that isn't there.
    case invalidCollectionTree
    /// This version can't read the rules or the name of a smart collection: a newer one
    /// saved them, or they are damaged.
    case unreadableSmartCollection(CollectionReference)
    /// The rules of this smart collection name keywords or folders that were deleted since.
    case deletedTargets([RuleTarget], of: CollectionReference)
    /// This smart collection uses too many others, too many shared ones use each other, or
    /// all their rules together are too many. Nil if its rules aren't saved.
    case smartCollectionTooLarge(CollectionReference?)
    /// A thumbnail render spec has an invalid version, pixel size or quality.
    case invalidThumbnailSpec
    /// A thumbnail cache key is malformed or its identity inputs are invalid.
    case invalidThumbnailKey
    /// A thumbnail cache entry has invalid size, access time or duplicates.
    case invalidThumbnailCacheEntry
    /// A thumbnail cache budget has invalid low/high thresholds.
    case invalidThumbnailCacheBudget
}
