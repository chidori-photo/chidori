import ChidoriDomain

/// Read port for the catalog. Adapters implement this behind the service layer;
/// GRDB and other foreign types stay inside `ChidoriPersistence`.
public protocol CatalogStore: Sendable {
    /// Returns the catalog's single root folder, or nil before one is added.
    func rootFolder() throws -> RootFolder?
    /// Returns the volume matching a normalized identity, if tracked.
    func volume(matching identity: VolumeIdentity) throws -> Volume?
    /// Returns the volume with this catalog ID, if present.
    func volume(id: Int64) throws -> Volume?
    /// Returns the folder with this catalog ID, if present.
    func folder(id: Int64) throws -> Folder?
    /// Returns every known folder, including the root, ordered by ID.
    func folders() throws -> [Folder]
    /// Returns direct child folders of a parent ordered by ID.
    func childFolders(parentID: Int64) throws -> [Folder]
    /// Returns how much of the library is indexed, or nil without a root folder.
    /// All of it is from one moment, also while an index job writes.
    func indexCoverage() throws -> IndexCoverage?
    /// Returns counts of folders that aren't missing, grouped by their
    /// persisted index state.
    func folderIndexStateCounts() throws -> [IndexState: Int]
    /// Returns the same counts for chosen folders only.
    func chosenFolderIndexStateCounts() throws -> [IndexState: Int]
    /// Returns the folders that couldn't be read and aren't missing, in path order.
    func failedFolders() throws -> [Folder]
    /// Returns the folders and files that aren't missing and whose last listing
    /// also showed them in another spelling, in path order.
    func nameConflicts() throws -> [NameConflict]
    /// Returns media items in a folder ordered by stable catalog ID.
    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem]
    /// Returns how many photos and videos that aren't missing are directly in these folders.
    func photoAndVideoCount(inFolders folderIDs: [Int64]) throws -> Int
    /// Returns whether there is a photo or video that isn't missing in the folder's
    /// subfolders, at any depth. It stops at the first one.
    func hasPhotosInSubfolders(of folderID: Int64) throws -> Bool
    /// Returns item IDs in a folder ordered by canonical path then ID.
    func mediaItemIDs(inFolder folderID: Int64) throws -> [Int64]
    /// Returns item IDs in a folder ordered by the requested sort order.
    func mediaItemIDs(
        inFolder folderID: Int64,
        sortedBy order: StoredSortOrder
    ) throws -> [Int64]
    /// Returns media items matching these catalog IDs.
    func mediaItems(ids: [Int64]) throws -> [MediaItem]
    /// Returns the different color labels of these items, where nil stands for no label.
    /// Unknown IDs are left out.
    func colorLabels(ofItems itemIDs: Set<Int64>) throws -> Set<Label?>
    /// Returns the different ratings of these items. Unknown IDs are left out, and so are items
    /// that can't get a rating and have none (`MediaItem.countsForRatings`).
    func ratings(ofItems itemIDs: Set<Int64>) throws -> Set<Rating>
    /// Returns the path of a random photo or video that isn't missing and whose
    /// file isn't empty, or nil if there is none.
    ///
    /// Items anywhere below the folders `folderIDs`, or directly in the folder
    /// `folderID`, are never returned. `inout` lets this function advance the
    /// caller's random numbers.
    func randomPresentItemPath(
        using random: inout SplitMix64,
        outside folderIDs: [Int64],
        notDirectlyIn folderID: Int64?
    ) throws -> RelativePath?
    /// Returns whether any folder is missing.
    func hasMissingFolders() throws -> Bool
    /// Returns the IDs of missing folders that have items directly inside them.
    func missingFolderIDsWithItems() throws -> Set<Int64>
    /// Returns the folders that chidori should index by itself, or nil if there
    /// are none (`IndexScope.automatic`).
    func automaticIndexScope() throws -> IndexScope?
    /// Returns the catalog's single active (queued, running or interrupted) job.
    func activeIndexJob() throws -> IndexJob?
    /// Returns when the last scheduled rescan finished, or nil if none has yet
    /// (#111, #112).
    func lastScheduledRescanAt(volumeID: Int64) throws -> Int64?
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
    /// Returns which of these items have a twin: another item, missing or not, with the same
    /// size and, to the second, the same modification time. An item with the same fingerprint
    /// counts only if `includingCopies` is true.
    func itemIDsWithTwins(among itemIDs: [Int64], includingCopies: Bool) throws -> Set<Int64>
    /// Returns up to `limit` twins, in ID order, of those of the given items that are missing.
    /// The twins themselves aren't missing, so one of the photos may be in the place of one.
    /// Copies are left out.
    func presentTwinIDs(ofMissingItems itemIDs: [Int64], limit: Int) throws -> [Int64]
}

public extension CatalogStore {
    /// Default for lightweight fakes and test stores. The real catalog reads all
    /// of it in one transaction.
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

    /// Default for lightweight fakes and test stores. The real catalog has an index for it.
    func photoAndVideoCount(inFolders folderIDs: [Int64]) throws -> Int {
        try folderIDs.reduce(0) { count, folderID in
            try count + mediaItems(inFolder: folderID).count { !$0.isMissing && $0.kind != .unsupported }
        }
    }

    /// Default for lightweight fakes and test stores. The real catalog has an index for it.
    func hasPhotosInSubfolders(of folderID: Int64) throws -> Bool {
        let folders = try folders()
        guard let path = folders.first(where: { $0.id == folderID })?.path else {
            return false
        }
        return try photoAndVideoCount(inFolders: folders.filter { $0.path.isInside(path) }.map(\.id)) > 0
    }

    /// Whether there are photos in the subfolders of a folder that has none itself. Nil if it
    /// was never read, because then its text only says that.
    ///
    /// The numbers in the folder tree would tell too, but not when the folder opens: they come
    /// some time after the library, and after each change.
    func photosInSubfolders(ofEmpty folder: Folder) throws -> Bool? {
        folder.wasNeverFinished ? nil : try hasPhotosInSubfolders(of: folder.id)
    }

    /// Default for lightweight fakes and test stores; the real catalog stores
    /// the time with the volume.
    func lastScheduledRescanAt(volumeID: Int64) throws -> Int64? {
        nil
    }

    /// Default for lightweight fakes and test stores, like the next four. The real
    /// catalog has indexes for them.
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
            .filter { $0.isMissing && $0.contentFingerprint != nil && (!$0.isProvisional || $0.isAnnotated) }
            .map(\.fileSize))
    }

    /// Returns the folders that the active index job will index when it starts or is
    /// resumed. A rescan must not mark them `indexed`: the job would then skip
    /// them, but only an index job reads every file again.
    ///
    /// Without a job it doesn't read the folders, because a rescan asks again
    /// whenever missing folders came back, which can be thousands of times.
    func foldersWaitingForActiveJob() throws -> Set<Int64> {
        guard let job = try activeIndexJob() else {
            return []
        }
        return try job.folderIDsToResume(in: folders())
    }

    /// Default for lightweight fakes and test stores, like the next five. The real
    /// catalog has indexes for them.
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

    /// Default for stores in which nobody labels anything.
    func itemIDsWithDueRead(among itemIDs: [Int64]) throws -> Set<Int64> { [] }

    /// Default for lightweight fakes and test stores, which don't know when an item went missing.
    func missingItemIDsToFollow(inFolders folderIDs: [Int64]) throws -> [Int64] {
        try folderIDs
            .flatMap { try mediaItems(inFolder: $0) }
            .filter { $0.isMissing && $0.isAnnotated && $0.contentFingerprint != nil }
            .map(\.id)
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

    /// Default for lightweight fakes and test stores; adapters override with a
    /// targeted query so rescans do not load the entire folder tree per folder.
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

/// One cumulative folder path to register while selecting subtrees.
///
/// Paths are ordered parent-before-child; `parentPath` is the cumulative path
/// of the parent folder or of the root folder.
public struct NewFolderPath: Hashable, Sendable {
    public let path: RelativePath
    public let parentPath: RelativePath

    public init(path: RelativePath, parentPath: RelativePath) {
        self.path = path
        self.parentPath = parentPath
    }
}

/// One subfolder in a folder's listing.
public struct ListedSubfolder: Hashable, Sendable {
    public let path: RelativePath
    /// The second of two names that differ only by case or Unicode form.
    public let otherName: String?

    public init(path: RelativePath, otherName: String? = nil) {
        self.path = path
        self.otherName = otherName
    }
}

/// A folder and all its direct subfolders that aren't missing.
public struct FolderWithSubfolders: Equatable, Sendable {
    public let folder: Folder
    public let subfolders: [Folder]

    public init(folder: Folder, subfolders: [Folder]) {
        self.folder = folder
        self.subfolders = subfolders
    }
}

/// Result of registering selected subtree folders and queueing their scope.
public struct SubtreeScopeResult: Equatable, Sendable {
    public let plan: IndexScopePlan
    public let job: IndexJob

    public init(plan: IndexScopePlan, job: IndexJob) {
        self.plan = plan
        self.job = job
    }
}

/// Write port for the catalog. The eventual `CatalogWriter` actor is the one
/// serialized write path; all persistence errors surface as `CatalogError`.
public protocol CatalogWriter: Sendable {
    /// Adds the single root folder atomically and returns it in `notIndexed` state.
    func addRootFolder(_ command: AddRootFolderCommand) throws -> RootFolder
    /// Applies a domain-planned index scope and queues a job atomically. All
    /// folders in the scope are chosen from then on, and so are missing ones
    /// inside it, although the job leaves those out.
    func applyIndexScopePlan(_ plan: IndexScopePlan, scope: IndexScope) throws -> IndexJob
    /// Registers missing subtree folders and queues the selected scope in one
    /// transaction, leaving the catalog unchanged if any step fails.
    func registerSubtreeFoldersAndQueueScope(
        volumeID: Int64,
        rootID: Int64,
        newFolders: [NewFolderPath],
        selectedPaths: [RelativePath]
    ) throws -> SubtreeScopeResult
    /// Queues an automatic job for the folders in `IndexScope.automatic`, in one
    /// transaction. Returns nil without changing anything if there are none, or
    /// if any other job is active.
    func queueAutomaticIndexJob() throws -> IndexJob?
    /// Deletes the active job if it is automatic and queued or interrupted, to
    /// make room for the user's own. The stop rule applies to its folders, which
    /// stay chosen, so that they are queued again later. Returns whether there
    /// was such a job; any other stays as it is.
    func discardAutomaticIndexJob() throws -> Bool
    /// Starts the earliest queued or interrupted job. Failed folders in its
    /// scope, and everything inside them, stay as they are.
    func startNextIndexJob() throws -> IndexJob?
    /// Interrupts the running job and applies the stop rule
    /// (`Folder.stopIndexing`) to the folders it was still indexing.
    func interruptActiveIndexJob() throws -> IndexJob?
    /// Deletes the queued or interrupted job, applying the stop rule to its
    /// folders. Those that were never completely indexed are no longer chosen,
    /// also if they failed or are missing. Returns the deleted job, or nil if none was active; a running
    /// job is refused with `CatalogError.indexJobAlreadyActive`.
    func abandonActiveIndexJob() throws -> IndexJob?
    /// Completes the running job once no folder in its scope is still `indexing`.
    func completeActiveIndexJob() throws -> IndexJob?
    /// Marks a folder completely indexed at `checkedAt`, in milliseconds since
    /// the Unix epoch.
    func markFolderIndexed(folderID: Int64, checkedAt: Int64) throws -> Folder
    /// Records that a scheduled rescan finished a folder at `checkedAt`.
    /// An already indexed folder keeps its state; a stale folder becomes
    /// indexed. Other states are refused with `CatalogError.invalidIndexTransition`.
    func recordFolderCheck(folderID: Int64, checkedAt: Int64) throws -> Folder
    /// Saves when the last scheduled rescan finished or reached its hashing limit.
    ///
    /// `isComplete` says that it read everything it wanted to. Then nobody has to look for the
    /// items that are missing by now anymore (`missingItemIDsToFollow`).
    func recordScheduledRescan(volumeID: Int64, at time: Int64, isComplete: Bool) throws
    /// Records why an `indexing` folder couldn't be read, and applies the stop
    /// rule to it and to every folder inside it that is still `indexing`.
    /// Returns the IDs of those folders inside it.
    func recordFolderFailure(folderID: Int64, failure: FolderFailure) throws -> Set<Int64>
    /// Marks a folder that is gone from the NAS missing, together with all
    /// folders and items inside it, in one transaction (`Folder.markMissing`).
    /// IDs, color labels and dates added stay. Returns the IDs of the folder and
    /// of all folders inside it. The root folder is refused with
    /// `CatalogError.invalidFolder`.
    func markFolderMissing(folderID: Int64) throws -> Set<Int64>
    /// Registers a child folder that is on the NAS, idempotently. An existing
    /// folder is no longer missing, and `Folder.markFound` decides whether it is
    /// indexed; what is inside it stays missing until it is found too. A new
    /// folder is chosen if its parent is.
    ///
    /// A missing parent is refused with `CatalogError.folderMissing`: it has to be found
    /// again first.
    ///
    /// `path` and `otherName` are the names in the parent's listing. If the
    /// folder is known in another spelling, it takes over the new one, and so do
    /// the paths of all folders and items below it, in the same transaction.
    func upsertFolder(
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        otherName: String?,
        foundBy finder: FolderFinder
    ) throws -> Folder
    /// Adds the subfolders that a listing of a folder shows, and remembers that
    /// its subfolders are known, in one transaction. New ones are `notIndexed`,
    /// and chosen if the folder is.
    ///
    /// If a `notIndexed` one has no subfolders except missing ones, those are no
    /// longer known. Otherwise a folder that was empty once would look empty in
    /// the folder tree for good, because only expanding it lists it again.
    ///
    /// Nothing else about known folders changes, not even their names, and missing
    /// ones stay missing. So this is safe while an index job or rescan works on
    /// them, and a listing that arrives late can't undo what they found out. A
    /// missing folder is refused with `CatalogError.invalidFolder`.
    func addSubfolders(_ listed: [ListedSubfolder], to folderID: Int64) throws -> FolderWithSubfolders
    /// Upserts a batch of indexed media item drafts, preserving identity on known
    /// paths, which take over the draft's spelling. `KnownFile.owner` decides
    /// which item a file belongs to, from the labels, ratings and keywords in the catalog: a missing item
    /// comes back only for the same file, and one with a label, a rating or keywords never
    /// takes over another photo. A present item that loses its place becomes missing
    /// if it has any of them, and is removed otherwise. One batch must not spell the same path in
    /// two ways. Color labels, ratings and keywords stay. If any of the folders is missing, nothing
    /// is saved, and this throws `CatalogError.folderMissing`.
    func upsertMediaItems(_ drafts: [MediaItemDraft]) throws
    /// Marks existing items missing in one transaction and forgets their second
    /// names; unknown IDs fail.
    func markMediaItemsMissing(ids: [Int64]) throws
    /// Replaces a missing item's path/state/metadata with a validated present item. A
    /// missing folder is refused with `CatalogError.folderMissing`.
    func adoptMissingMediaItem(_ item: MediaItem) throws -> MediaItem
    /// Atomically marks IDs missing, removes matched provisional items and
    /// adopts missing items at their new paths, all or nothing. A missing folder is
    /// refused with `CatalogError.folderMissing`.
    ///
    /// Color labels, ratings and keywords come from the catalog, never from the given items.
    /// The adopted item gets the keywords of both. If the labels or ratings
    /// of the two items can't be merged (`MediaItem.takingOver(_:)`), or
    /// the provisional item no longer has the given file, both stay as they are,
    /// and the result leaves that adoption out.
    func applyRenameMoveAdoptions(
        markingMissingIDs: [Int64],
        adoptions: [RenameMoveAdoption]
    ) throws -> [MediaItem]
    /// Transitions a folder to `stale` through the legal state table.
    func markFolderStale(folderID: Int64) throws -> Folder
    /// Sets or clears a folder's color label.
    func setFolderColorLabel(folderID: Int64, label: Label?) throws -> Folder
    /// Gives a color label a name of the user's own, or takes it away for nil, and returns the
    /// names of all of them (`LabelNames.naming`). It checks and writes in one transaction, and
    /// removes names that were damaged.
    ///
    /// - Throws: `CatalogError.labelNameTaken` if another label is called that, and
    ///   `labelNameMeansNone`. Then nothing changes.
    func setLabelName(_ name: LabelName?, for label: Label) throws -> LabelNames
    /// Sets or clears the color labels of media items as the user sees them.
    ///
    /// `shown` are the items the window shows. Matching can give an item another
    /// place before the window shows that, and the label is for the photo the user
    /// saw. So if any item has another path or file now
    /// (`MediaItem.isStillInPlace(_:)`), this throws `CatalogError.mediaItemMoved`.
    /// It checks and writes in one transaction, all or nothing.
    ///
    /// Returns all the items as they are now, and what changed about them.
    func setMediaItemColorLabels(
        _ shown: [MediaItem], label: Label?
    ) throws -> (items: [MediaItem], change: ColorLabelChange)
    /// Rates or rejects media items as the user sees them, or removes their ratings.
    ///
    /// It compares and writes as `setMediaItemColorLabels` does. Items that can't get a rating
    /// (`MediaItem.canGetRating`), as they are in the catalog now, are left out and counted. But
    /// removing a rating reaches them too, because they can have one from before.
    func setMediaItemRatings(
        _ shown: [MediaItem], rating: Rating
    ) throws -> (items: [MediaItem], change: RatingChange)
    /// Gives keywords to media items as the user sees them, creating new ones. Before that,
    /// it puts the keywords of `moves` into their new places, one after the other.
    ///
    /// It compares the items as `setMediaItemColorLabels` does, and does everything in
    /// one transaction: if one item has moved or has another file, nothing is written, and no
    /// keyword is moved or left over. A keyword to create that exists there by now is
    /// used as it is. Throws `CatalogError.keywordNotFound` for a deleted one. Without
    /// items or keywords, it does nothing, but refuses to move any
    /// (`CatalogError.invalidKeywordMoves`).
    ///
    /// Items that can't get keywords (`MediaItem.canGetKeywords`), as they are in the catalog
    /// now, are left out and counted. If no other is there, this throws
    /// `CatalogError.noItemCanGetKeywords`, and no keyword is moved or created. Only this
    /// asks for that: all other changes, undo and matches included, treat them like any item.
    ///
    /// A keyword can't be moved to where another one has its name
    /// (`CatalogError.keywordNameTaken`), nor into itself or something inside it
    /// (`invalidKeywordTree`, also if something in there has its name). Nor can a new keyword
    /// take the place that a moved one has just left. `moves` can't name a keyword twice
    /// (`invalidKeywordMoves`), because undo couldn't tell where it was before.
    ///
    /// The items it returns need a fingerprint now. `UndoableChanges` sees to that.
    func addKeywords(
        _ choices: [KeywordChoice], moving moves: [KeywordMove], to shown: [MediaItem]
    ) throws -> KeywordChange
    /// Takes a keyword away from media items, compared in the same way.
    func removeKeyword(_ keywordID: Int64, from shown: [MediaItem]) throws -> KeywordChange
    /// Gives a keyword another name. If another keyword under the same parent has that
    /// name, nothing changes, and this throws `CatalogError.keywordNameTaken`. Another
    /// spelling of the keyword's own name is fine.
    func renameKeyword(_ keywordID: Int64, to name: KeywordName) throws -> KeywordRename
    /// Puts a keyword with everything nested in it into another one, or at the top for nil. No
    /// photo gains or loses a keyword by it.
    ///
    /// It refuses the same places as `addKeywords` (`keywordNameTaken`, `invalidKeywordTree`),
    /// and throws `keywordNotFound` if either keyword is gone. If the keyword is there already,
    /// the change is empty.
    func moveKeyword(_ keywordID: Int64, into parentID: Int64?) throws -> KeywordChange
    /// Deletes a keyword, all that are nested in it, and all their links, in one
    /// transaction. Returns every photo that had any of them, also missing ones.
    func deleteKeyword(_ keywordID: Int64) throws -> KeywordChange
    /// Gives photos back what they had before a change, in one transaction. `UndoRule` decides
    /// which ones are left out.
    ///
    /// A photo whose item is gone, or has a file with another size or modification time
    /// (`ChangedPhoto.hasSameFile`), is left out and counted. Its place doesn't matter.
    /// So is one whose label or keyword isn't only from this change, because a match
    /// brought it along since (`MatchHistory`). Its other keywords are still taken away.
    /// Keywords that were created for the change are deleted again, unless a photo or
    /// another keyword still uses them, and deleted ones come back with their old IDs.
    /// Moved keywords go back to where they were, or stay if they can't (`notMoved`).
    ///
    /// If another keyword in the same place has the name of a deleted one by now, that one
    /// comes back with a number, such as "Rome 2" (`newNames`). If another one has the old
    /// name of a renamed keyword, nothing changes (`takenName`).
    ///
    /// Only `CatalogError.storageFailure` and `invalidStoredData` are thrown. What can't be
    /// done because of what is in the catalog by now is left out, such as giving back a
    /// keyword that is gone. Otherwise the step would stay in the way of all before it.
    ///
    /// The change that it returns has only what it really did. Undoing that one is redo.
    func undo(_ change: AnnotationChange) throws -> UndoneChange
    /// Saves the fingerprint that was read from the file of `item`, if the item is
    /// still in that place with that file (`MediaItem.isStillInPlace(_:)`) and has
    /// none yet. It compares and writes in one transaction. Returns whether it saved.
    ///
    /// An item that went missing meanwhile gets it too: it still stands for the file
    /// that was read, and needs the fingerprint to be found again. A provisional item
    /// stays provisional, because it wasn't compared with the others.
    func saveFingerprint(_ fingerprint: ContentFingerprint, of item: MediaItem) throws -> Bool
    /// The files of these items were read once more, or can't be. From now on, all that is on them
    /// belongs to the photos that the catalog knows (`CatalogStore.itemIDsWithDueRead`).
    func endDueReads(of itemIDs: Set<Int64>)
    /// Saves a new smart collection in a collection folder, or at the top level. Its rules can
    /// only name keywords, folders and smart collections that exist (`keywordNotFound`,
    /// `folderNotFound`, `smartCollectionNotFound`).
    ///
    /// Everything directly in one collection folder has different names, collections and
    /// folders together, and so has everything at the top level. This and all other changes of
    /// a name or a place throw `CatalogError.collectionNameTaken` with the one that has the
    /// name, and `collectionFolderNotFound`. Then nothing changes. Like deleting a folder, they
    /// also throw `invalidCollectionTree` if folders contain each other, which only a damaged
    /// catalog can have.
    func createSmartCollection(
        named name: CollectionName, rules: RuleTree, inFolder folderID: Int64?
    ) throws -> SmartCollection
    /// Gives a smart collection another name. Others that use it go on using it. Another
    /// spelling of its own name is fine, as for a folder.
    func renameSmartCollection(_ id: Int64, to name: CollectionName) throws
    /// Puts a smart collection into a collection folder, or at the top level for nil. Its rules
    /// and those that use it don't change.
    func moveSmartCollection(_ id: Int64, toFolder folderID: Int64?) throws
    /// Replaces the rules of a smart collection, compared in the same way.
    ///
    /// If it would use itself, directly or through others, nothing changes, and this throws
    /// `CatalogError.smartCollectionLoop`. It checks and writes in one transaction.
    func setRules(_ rules: RuleTree, ofSmartCollection id: Int64) throws
    /// Gives a smart collection a name, a place and rules in one transaction, with the checks and
    /// errors of all three. If one of them is refused, nothing changes. The name only has to be free in
    /// the new place.
    ///
    /// - Parameter destination: Nil if it stays where it is by then.
    func changeSmartCollection(
        _ id: Int64, to name: CollectionName, movingTo destination: CollectionDestination?, rules: RuleTree
    ) throws -> SmartCollection
    /// Deletes a smart collection, but none of its photos. If others use it, nothing
    /// changes, and this throws `CatalogError.smartCollectionInUse`: "is not in" a deleted
    /// collection would suddenly find everything.
    func deleteSmartCollection(_ id: Int64) throws
    /// Makes an empty collection folder in another one, or at the top level for nil.
    func createCollectionFolder(named name: CollectionName, inFolder parentID: Int64?) throws -> CollectionFolder
    func renameCollectionFolder(_ id: Int64, to name: CollectionName) throws
    /// Puts a collection folder with everything in it into another one, or at the top level for
    /// nil. It can't go into itself or a folder inside it
    /// (`CatalogError.collectionFolderInsideItself`).
    func moveCollectionFolder(_ id: Int64, toFolder parentID: Int64?) throws
    /// Deletes a collection folder with all folders and collections in it, but none of their
    /// photos, in one transaction.
    ///
    /// While a collection outside uses one inside, nothing changes, and this throws
    /// `CatalogError.smartCollectionInUse` with those outside. Collections inside may use each
    /// other.
    ///
    /// - Parameter contents: What the user agreed to, from `CollectionTree.contents(of:)`. If
    ///   it would delete anything else by now, nothing changes, and this throws
    ///   `CatalogError.collectionFolderChanged` with what is in it now.
    func deleteCollectionFolder(_ id: Int64, expecting contents: CollectionFolderContents) throws
}

public extension CatalogWriter {
    func addKeywords(_ choices: [KeywordChoice], to shown: [MediaItem]) throws -> KeywordChange {
        try addKeywords(choices, moving: [], to: shown)
    }

    /// Saves a new smart collection at the top level.
    func createSmartCollection(named name: CollectionName, rules: RuleTree) throws -> SmartCollection {
        try createSmartCollection(named: name, rules: rules, inFolder: nil)
    }

    /// Registers a folder that has only one name in its parent's listing.
    /// Protocol requirements can't have default arguments, so this overload
    /// stands in for `otherName: nil`.
    func upsertFolder(
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        foundBy finder: FolderFinder
    ) throws -> Folder {
        try upsertFolder(
            volumeID: volumeID,
            parentID: parentID,
            path: path,
            otherName: nil,
            foundBy: finder
        )
    }
}

/// One validated rename/move adoption request.
///
/// `removeProvisionalID` names the fingerprintless item created by an earlier
/// deferred rescan at the new path; the adoption deletes that provisional row
/// and preserves the missing item's identity in its place.
public struct RenameMoveAdoption: Hashable, Sendable {
    public let item: MediaItem
    public let removeProvisionalID: Int64?

    public init(item: MediaItem, removeProvisionalID: Int64? = nil) {
        self.item = item
        self.removeProvisionalID = removeProvisionalID
    }
}

/// Input for adding the catalog's single root folder in place.
public struct AddRootFolderCommand: Hashable, Sendable {
    public let volumeIdentity: VolumeIdentity
    public let rootPath: RelativePath

    public init(volumeIdentity: VolumeIdentity, rootPath: RelativePath) {
        self.volumeIdentity = volumeIdentity
        self.rootPath = rootPath
    }
}
