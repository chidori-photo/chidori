import ChidoriDomain

/// Read port for the catalog. Adapters implement this behind the service layer;
/// GRDB and other foreign types stay inside `ChidoriPersistence`.
///
/// The port includes the smaller read roles `CatalogLookup` and
/// `ConnectionCheckCatalog`. Moved-file matching has its own port,
/// `MoveMatchingCatalog`, which only the indexer and the app's check of seen
/// photos depend on.
public protocol CatalogStore: CatalogLookup, ConnectionCheckCatalog, Sendable {
    /// Returns every known folder, including the root, ordered by ID.
    func folders() throws -> [Folder]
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
    /// Returns all folders inside a folder, at any depth, also missing ones. Throws
    /// `CatalogError.invalidStoredData` if one of them is damaged, or if the folder is inside itself.
    func foldersInside(folderID: Int64) throws -> [Folder]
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
    /// Returns when the last scheduled rescan ended that was complete (`recordScheduledRescan`), or nil if
    /// none did yet. It is a time by the catalog's own clock.
    func lastCompleteRescanAt(volumeID: Int64) throws -> Int64?
}

/// Only questions that combine others. A requirement gets no answer here: if the real catalog's
/// own one no longer fit, for example after a rename, the compiler would take this one without a
/// word. The answers for tests are in `Tests/CatalogDefaults`.
public extension CatalogStore {
    /// Whether there are photos in the subfolders of a folder that has none itself. Nil if it
    /// was never read, because then its text only says that.
    ///
    /// The numbers in the folder tree would tell too, but not when the folder opens: they come
    /// some time after the library, and after each change.
    func photosInSubfolders(ofEmpty folder: Folder) throws -> Bool? {
        folder.wasNeverFinished ? nil : try hasPhotosInSubfolders(of: folder.id)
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

/// A folder and all its direct subfolders that aren't missing, by ID.
public struct FolderWithSubfolders: Equatable, Sendable {
    public let folder: Folder
    public let subfolders: [Folder]

    public init(folder: Folder, subfolders: [Folder]) {
        self.folder = folder
        self.subfolders = subfolders
    }

    /// Whether this still says what `earlier` did, so that what was read on the NAS in between still counts
    /// (#1463): the folder is at the same path, didn't go missing, didn't become indexed, has the same time of
    /// its last complete check and has the same subfolders under the same names.
    ///
    /// Every check and index job that finishes a folder makes it indexed, also one that keeps the time, as
    /// opening the folder does. So that notices what changed and changed back.
    ///
    /// Not noticed is a check or job that listed the folder meanwhile, found the same and didn't finish it,
    /// because it is still under way or was stopped. Nor one that finished it before a later check couldn't
    /// read it. The catalog would have to keep when each folder was last listed. A subfolder that is gone by
    /// now can then be saved once more, until the folder is listed again, which marks it as missing. A check
    /// only lists a folder that a job has finished once (`Folder.canBeRescanned`); otherwise expanding it
    /// again or an index job does.
    public func isUnchanged(since earlier: FolderWithSubfolders) -> Bool {
        folder.path.hasSameDisplaySpelling(as: earlier.folder.path)
            && folder.isMissing == earlier.folder.isMissing
            && (earlier.folder.indexState == .indexed || folder.indexState != .indexed)
            && folder.lastCheckedAt == earlier.folder.lastCheckedAt
            && subfolders.count == earlier.subfolders.count
            // Both are sorted by ID, so the same folders are side by side.
            && zip(subfolders, earlier.subfolders).allSatisfy { now, then in
                now.id == then.id && now.isListed(as: then.path, otherName: then.otherName)
            }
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

/// The file that was read for an annotated photo in the new place of its folder. Its size is part of
/// the fingerprint.
public struct ComparedPhoto: Equatable, Sendable {
    /// In milliseconds since the Unix epoch.
    public let modifiedAt: Int64
    public let fingerprint: ContentFingerprint

    public init(modifiedAt: Int64, fingerprint: ContentFingerprint) {
        self.modifiedAt = modifiedAt
        self.fingerprint = fingerprint
    }
}

/// What became of a folder that should get the name it has outside chidori (`CatalogWriter.renameFolder`).
public enum FolderRename: Equatable, Sendable {
    /// All folders that have another path now, this one included. And the highest ID that a smart collection has
    /// had so far, 0 if there was none: one that the user makes later never found photos by the old name
    /// (`FolderRenames`).
    case renamed(folderIDs: Set<Int64>, newestCollectionID: Int64)
    /// Annotated photos that are left to read in the new place, in the order of their IDs. They weren't
    /// compared, or stand for another file by now. The user can have labeled one at any moment.
    case unproven(itemIDs: [Int64])
    /// Annotated photos without a fingerprint in the catalog, in the order of their IDs. Nothing that is read
    /// in the new place can show that it is the same photo, so there is no reason to ask again.
    case unprovable(itemIDs: [Int64])
    /// The catalog isn't as it was when the folders were compared: the folder is gone, missing or has
    /// another path, or a folder has the new name.
    case refused
}

/// Write port for the catalog. The eventual `CatalogWriter` actor is the one
/// serialized write path; all persistence errors surface as `CatalogError`.
public protocol CatalogWriter: Sendable {
    /// Adds the single root folder atomically and returns it in `notIndexed` state.
    func addRootFolder(_ command: AddRootFolderCommand) throws -> RootFolder
    /// Applies a domain-planned index scope and queues a job. All
    /// folders in the scope are chosen from then on, and so are missing ones
    /// inside it, although the job leaves those out.
    ///
    /// Like everything here that changes a job, it checks all folders first and changes nothing if
    /// one is damaged. Then it saves a few folders at a time, so that a label doesn't wait for all of
    /// them. If chidori quits before the end, the job can go on as if it hadn't. Only one of these
    /// runs at a time; another one waits.
    func applyIndexScopePlan(_ plan: IndexScopePlan, scope: IndexScope) throws -> IndexJob
    /// Registers missing subtree folders and queues the selected scope. An active
    /// job or an invalid selection leaves the catalog unchanged.
    func registerSubtreeFoldersAndQueueScope(
        volumeID: Int64,
        rootID: Int64,
        newFolders: [NewFolderPath],
        selectedPaths: [RelativePath]
    ) throws -> SubtreeScopeResult
    /// Queues an automatic job for the folders in `IndexScope.automatic`. Returns
    /// nil without changing anything if there are none, or if any other job is
    /// active.
    func queueAutomaticIndexJob() throws -> IndexJob?
    /// Deletes the active job if it is automatic and queued or interrupted, to
    /// make room for the user's own. The stop rule applies to its folders, which
    /// stay chosen, so that they are queued again later. Returns whether there
    /// was such a job; any other stays as it is.
    func discardAutomaticIndexJob() throws -> Bool
    /// Starts the queued or interrupted job. Failed folders in its scope, and
    /// everything inside them, keep their state. The user's own job chooses them.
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
    ///
    /// `listedModifiedAt` is the folder's own modification time if the next check needn't list the folder
    /// as long as that stays the same (`Folder.listedModifiedAt`).
    func recordFolderCheck(folderID: Int64, checkedAt: Int64, listedModifiedAt: Int64?) throws -> Folder
    /// Saves when the last scheduled rescan finished or reached its hashing limit.
    ///
    /// `isComplete` says that it read everything it wanted to. Then nobody has to look for the
    /// items that are missing by now anymore (`MoveMatchingCatalog.missingItemIDsToFollow`).
    func recordScheduledRescan(volumeID: Int64, at time: Int64, isComplete: Bool) throws
    /// Records why an `indexing` folder couldn't be read, and applies the stop
    /// rule to it and to every folder inside it that is still `indexing`.
    /// Returns the IDs of those folders inside it.
    func recordFolderFailure(folderID: Int64, failure: FolderFailure) throws -> Set<Int64>
    /// Marks a folder that is gone from the NAS missing, together with all
    /// folders and items inside it (`Folder.markMissing`). IDs, color labels and
    /// dates added stay. The root folder is refused with
    /// `CatalogError.invalidFolder`.
    ///
    /// One call is one transaction. It marks at most `limit` items and folders, so that a label doesn't
    /// wait for thousands of them, and returns whether everything is missing by now. If not, call it
    /// again: it goes on with what is left, also after quitting.
    ///
    /// The folder itself goes missing last, and each folder in it after everything inside. So whatever
    /// is saved at any moment could also be found by a check: photos that are gone from a folder, and
    /// folders that are gone.
    func markFolderMissing(folderID: Int64, limit: Int) throws -> Bool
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
    /// Gives a folder the name that it got outside chidori, with everything inside it. All IDs stay, so
    /// labels, ratings, keywords and dates added do too, and what is missing stays missing. The next
    /// check lists each of these folders once.
    ///
    /// Only for a folder that was compared with the one in the new place. It compares the catalog's side
    /// again and writes in one transaction, and changes nothing unless the result is `.renamed`.
    ///
    /// The caller makes sure that there aren't more than 10,000 folders inside, or a label waits for too
    /// long (docs/benchmarks/missing-folders.md).
    ///
    /// - Parameters:
    ///   - old: The path that the folder had when it was compared.
    ///   - new: A path in the same folder. Another place, a name that differs only by case or Unicode
    ///     form, and the root folder are refused with `CatalogError.invalidFolder`.
    ///   - compared: What was read in the new place, by item ID.
    ///   - absent: The items that were missing when the folders were compared, and whose files the new place
    ///     didn't have. These alone needn't be in `compared` if they are annotated. One that is missing by now
    ///     but isn't among them may have its file there, and the next check would bring it back.
    func renameFolder(
        _ folderID: Int64, from old: RelativePath, to new: RelativePath,
        compared: [Int64: ComparedPhoto], absent: Set<Int64>
    ) throws -> FolderRename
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
    /// them. A missing folder is refused with `CatalogError.invalidFolder`.
    ///
    /// A listing that arrives late could add a folder again under a name that it
    /// no longer has. So `known` is the folder as it was before the listing
    /// began. If that isn't so any more (`FolderWithSubfolders.isUnchanged`),
    /// this saves nothing and returns nil.
    func addSubfolders(
        _ listed: [ListedSubfolder], ifUnchanged known: FolderWithSubfolders
    ) throws -> FolderWithSubfolders?
    /// Upserts a batch of indexed media item drafts, preserving identity on known
    /// paths, which take over the draft's spelling. `KnownFile.owner` decides
    /// which item a file belongs to, from the labels, ratings and keywords in the catalog: a missing item
    /// comes back only for the same file, and one with a label, a rating or keywords never
    /// takes over another photo. A present item that loses its place becomes missing
    /// if it has any of them, and is removed otherwise. One batch must not spell the same path in
    /// two ways. Color labels, ratings and keywords stay. If any of the folders is missing, nothing
    /// is saved, and this throws `CatalogError.folderMissing`.
    ///
    /// A provisional item stays provisional, also if its draft says otherwise: the draft may be older
    /// than what made the item new again. Only an empty file never is.
    func upsertMediaItems(_ drafts: [MediaItemDraft]) throws
    /// Makes provisional items ordinary that were compared with all others, and changes nothing else
    /// about them. `compared` are the items as they were read for that.
    ///
    /// Leaves out each one that isn't the same anymore: it is missing or gone, or has another folder,
    /// name, size, modification time or fingerprint. Whatever is there now wasn't compared. It
    /// compares and writes in one transaction.
    func markCompared(_ compared: [MediaItem]) throws
    /// Marks existing items missing in one transaction and forgets their second
    /// names; unknown IDs fail.
    func markMediaItemsMissing(ids: [Int64]) throws
    /// Atomically marks IDs missing, removes matched provisional items and
    /// adopts missing items at their new paths, all or nothing. A missing folder is
    /// refused with `CatalogError.folderMissing`.
    ///
    /// Color labels, ratings and keywords come from the catalog, never from the given items.
    /// The adopted item gets the keywords of both. If the labels or ratings
    /// of the two items can't be merged (`MediaItem.takingOver(_:)`), one of them has any although
    /// the caller didn't expect that (`RenameMoveAdoption.mayMoveAnnotations`), or the missing
    /// item no longer has the given fingerprint or the provisional one the given file, both
    /// stay as they are, and the result leaves that adoption out.
    func applyRenameMoveAdoptions(
        markingMissingIDs: [Int64],
        adoptions: [RenameMoveAdoption]
    ) throws -> [MediaItem]
    /// Transitions a folder to `stale` through the legal state table.
    func markFolderStale(folderID: Int64) throws -> Folder
    /// Sets or clears a folder's color label, also of a missing one. Returns the label from before too.
    /// Throws `CatalogError.folderNotFound` if it is gone.
    func setFolderColorLabel(folderID: Int64, label: Label?) throws -> (folder: Folder, before: Label?)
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
    /// A folder gets back the label that it had, also if it is missing or has another name by now. One that
    /// is gone from the catalog, or has another label than the one from the change, is left out and counted.
    ///
    /// If another keyword in the same place has the name of a deleted one by now, that one
    /// comes back with a number, such as "Rome 2" (`newNames`). If another one has the old
    /// name of a renamed keyword, nothing changes (`takenName`).
    ///
    /// A change to smart collections or their folders is undone completely or not at all. If it no
    /// longer fits, nothing changes, and `refusal` says why (`CollectionTree.checkUndo`).
    ///
    /// Only `CatalogError.storageFailure`, `macFull`, `damaged` and `invalidStoredData` are thrown. What can't be
    /// done because of what is in the catalog by now is left out, such as giving back a
    /// keyword that is gone. Otherwise the step would stay in the way of all before it.
    ///
    /// The change that it returns has only what it really did. Undoing that one is redo.
    func undo(_ change: UndoableChange) throws -> UndoneChange
    /// Saves the fingerprint that was read from the file of `item`, if the item is
    /// still in that place with that file (`MediaItem.isStillInPlace(_:)`) and has
    /// none yet. It compares and writes in one transaction. Returns whether it saved.
    ///
    /// An item that went missing meanwhile gets it too: it still stands for the file
    /// that was read, and needs the fingerprint to be found again. A provisional item
    /// stays provisional, because it wasn't compared with the others.
    func saveFingerprint(_ fingerprint: ContentFingerprint, of item: MediaItem) throws -> Bool
    /// The files of these items were read once more, or can't be. From now on, all that is on them
    /// belongs to the photos that the catalog knows (`MoveMatchingCatalog.itemIDsWithDueRead`).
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
    ///
    /// Each of them says what it changed, with the ID of what is new, read in the same transaction.
    func createSmartCollection(
        named name: CollectionName, rules: RuleTree, inFolder folderID: Int64?
    ) throws -> CollectionChange
    /// Gives a smart collection another name. Others that use it go on using it. Another
    /// spelling of its own name is fine, as for a folder.
    @discardableResult
    func renameSmartCollection(_ id: Int64, to name: CollectionName) throws -> CollectionChange
    /// Puts a smart collection into a collection folder, or at the top level for nil. Its rules
    /// and those that use it don't change.
    @discardableResult
    func moveSmartCollection(_ id: Int64, toFolder folderID: Int64?) throws -> CollectionChange
    /// Replaces the rules of a smart collection, compared in the same way.
    ///
    /// If it would use itself, directly or through others, nothing changes, and this throws
    /// `CatalogError.smartCollectionLoop`. It checks and writes in one transaction.
    @discardableResult
    func setRules(_ rules: RuleTree, ofSmartCollection id: Int64) throws -> CollectionChange
    /// Gives a smart collection a name, a place and rules in one transaction, with the checks and
    /// errors of all three. If one of them is refused, nothing changes. The name only has to be free in
    /// the new place.
    ///
    /// - Parameter destination: Nil if it stays where it is by then.
    func changeSmartCollection(
        _ id: Int64, to name: CollectionName, movingTo destination: CollectionDestination?, rules: RuleTree
    ) throws -> CollectionChange
    /// Deletes a smart collection, but none of its photos. If others use it, nothing
    /// changes, and this throws `CatalogError.smartCollectionInUse`: "is not in" a deleted
    /// collection would suddenly find everything.
    @discardableResult
    func deleteSmartCollection(_ id: Int64) throws -> CollectionChange
    /// Makes an empty collection folder in another one, or at the top level for nil.
    func createCollectionFolder(named name: CollectionName, inFolder parentID: Int64?) throws -> CollectionChange
    @discardableResult
    func renameCollectionFolder(_ id: Int64, to name: CollectionName) throws -> CollectionChange
    /// Puts a collection folder with everything in it into another one, or at the top level for
    /// nil. It can't go into itself or a folder inside it
    /// (`CatalogError.collectionFolderInsideItself`).
    @discardableResult
    func moveCollectionFolder(_ id: Int64, toFolder parentID: Int64?) throws -> CollectionChange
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
    @discardableResult
    func deleteCollectionFolder(_ id: Int64, expecting contents: CollectionFolderContents) throws -> CollectionChange
}

public extension CatalogWriter {
    func addKeywords(_ choices: [KeywordChoice], to shown: [MediaItem]) throws -> KeywordChange {
        try addKeywords(choices, moving: [], to: shown)
    }

    /// Saves a new smart collection at the top level.
    func createSmartCollection(named name: CollectionName, rules: RuleTree) throws -> CollectionChange {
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
    /// Whether the two items may have a label, rating or keywords. False if the caller saw none and
    /// left out the lookups that such a match needs. The user can have given them one since.
    public let mayMoveAnnotations: Bool

    public init(item: MediaItem, removeProvisionalID: Int64? = nil, mayMoveAnnotations: Bool = true) {
        self.item = item
        self.removeProvisionalID = removeProvisionalID
        self.mayMoveAnnotations = mayMoveAnnotations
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
