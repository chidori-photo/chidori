import ChidoriDomain

/// How much lazy fingerprint work a folder rescan may perform.
public enum RescanPolicy: Equatable, Sendable {
    /// Folder-open rescan: hashes no files, so opening a folder never blocks
    /// on sampled reads, except for the few that may be another photo than one with a label
    /// or keywords. New items are provisional until a scheduled rescan
    /// hashes them and can reconcile unambiguous rename/move matches.
    case folderOpen
    /// Scheduled rescan: hashes new and changed files for rename/move matching,
    /// auto-adopts
    /// unambiguous one-to-one matches, and read photos and videos again that
    /// couldn't be read before.
    case scheduled
}

/// What a check found, or reading a photo outside of one, and the window doesn't show yet.
public struct FoundChanges: Equatable, Sendable {
    /// Whether the folder list changed, including states such as `stale`.
    public internal(set) var hasFolderChanges = false
    /// The folders whose items may have changed.
    public internal(set) var itemFolderIDs: Set<Int64> = []
    /// The IDs of items whose place in a folder another item took when a photo was
    /// recognized, with that other item as it was then. Only its file details count. The file
    /// there was still the same one, so a selection can stay on it.
    public internal(set) var replacedItems: [Int64: MediaItem] = [:]
    /// The items whose pictures were forgotten, because another photo is in their place. The window has to
    /// forget them too. What it knows of an item doesn't always tell, because that can be from before
    /// the photo was read.
    public internal(set) var itemIDsWithNewPictures: Set<Int64> = []
    /// The folders that took over a new name, in that order, an element for each.
    public internal(set) var renamedFolders: [FolderRenames] = []

    /// Whether the window has to read anything again. It doesn't for new pictures alone. New names of folders
    /// come with `hasFolderChanges`, unless the check ended early and the window reads everything anyway.
    public var hasCatalogChanges: Bool { hasFolderChanges || !itemFolderIDs.isEmpty }
    public var isEmpty: Bool { !hasCatalogChanges && itemIDsWithNewPictures.isEmpty && renamedFolders.isEmpty }
}

/// One scheduled rescan of the library: how much it may hash, which folders it
/// is done with and what it changed.
///
/// There are two kinds, so that many photos without a fingerprint never keep a change from
/// being noticed (issue #633):
///
/// - One **looks for changes** in every folder. It asks them for their modification times and lists
///   those that changed, and a part of the others (`FolderLook`). It reads the fingerprints only of
///   files that are new, changed or as large as a missing one, and of labeled photos with a twin.
///   At its limit it goes on without them.
/// - The other one **reads what is left**. It takes photos without a fingerprint from the
///   catalog, looks at no folder, and doesn't count as a rescan of the library.
///
/// A check that looks for changes can also be about chosen folders and everything inside them
/// (issue #637). Then it isn't the daily one, and its end says nothing about other folders.
///
/// `CatalogIndexer.rescanScheduledFolders` ends early when it has to make way for
/// other work. Calling it again with the same value continues the rescan, so its
/// parts share one hashing limit. It lives in memory only.
public struct ScheduledRescan: Sendable {
    public static let defaultHashingLimit = 50_000

    /// Whether it looks at folders, or only reads the photos that are left.
    public let looksForChanges: Bool
    /// The folders that it is about, with everything inside them, or nil for the whole library.
    public let folderIDs: [Int64]?
    /// Whether everything is read that has to be known before the user moves the folder outside
    /// chidori: also photos elsewhere that could be copies of a labeled one, however many there are.
    let readiesMove: Bool
    /// Folders elsewhere that it only lists, without what is inside them, so that no copy is there that
    /// nobody knows. It reads no photo for them that isn't needed for the chosen folder. What it finds
    /// there isn't part of its report, because the user chose the other one.
    private var otherFolderIDs: Set<Int64>
    /// Whether it ends once it has looked again at the folders that may only have got another name
    /// (`CatalogIndexer.compareRenamedFolders`).
    private(set) var onlyComparesNames = false
    /// Whether it reads all labeled photos with a twin again, also in folders that it doesn't list.
    /// Otherwise only those in the folders that it lists.
    let isDaily: Bool
    /// What the folders said about their modification times. Kept while the check makes way, so that
    /// each folder is asked only once.
    var folderLook = FolderLook()
    /// Whether a folder said that it has changed, and the check isn't through with listing those. A copy of a
    /// labeled photo can be there, so until then no label, rating or keyword moves (`CatalogIndexer.canDecide`).
    var hasChangedFoldersToList = false
    /// The same for folders that couldn't be read before. They are listed after those, whatever their time says.
    var hasUnreadFoldersToList = false
    /// Whether photos may have moved in folders that seemed changed and were listed since it last matched, or
    /// a label may have waited for that.
    var hasChangesToMatch = false
    /// Whether `checkChangedFolders` got to its end.
    var hasCheckedChangedFolders = false
    /// The folder that a check of the whole library begins with, or nil if it doesn't matter.
    let firstFolder: FirstFolder?
    /// How many files it may hash, counting failed attempts (decision 0017).
    let hashingLimit: Int
    private(set) var hashAttempts = 0
    /// How many photos it is done with that were read only for their fingerprint. For showing it.
    private var labeledPhotoCount = 0
    private var otherPhotoCount = 0
    /// Files that couldn't be hashed.
    private(set) var failedFiles = FailedFiles()
    /// What the check knows about twins, or nil if it hasn't looked for any.
    struct Twins: Sendable {
        /// The folders whose missing items it follows.
        let folderIDs: [Int64]
        /// The present items whose files it still has to read again.
        fileprivate(set) var toRead: Set<Int64>
        /// The missing items with a label or keywords whose twins are in `toRead`, or were.
        var followedIDs: Set<Int64>
    }

    var twins: Twins?

    /// Whether it had to leave out a file because its limit was used up.
    public private(set) var hasReachedLimit = false
    /// Whether matching found more twins of photos that went missing than it may read at once.
    var hasLeftOutTwins = false
    /// The twins that couldn't be read for the first time in this check, and hold up matches until its
    /// end (`CatalogIndexer.failedTwinIDs`).
    var failedTwinIDs: Set<Int64> = []
    /// The places that it couldn't look up, and the folders that couldn't be read before, if it doesn't list all. They
    /// hold up labels, ratings and keywords until its end, and also while what it left is read: that lists no folder, so
    /// it may not notice what is there.
    var unknownPlaces = UnknownPlaces()
    /// Whether it has begun to match, so that what is remembered of lookups is its own.
    var hasBegunMatching = false
    /// Whether it has matched what earlier rescans left over.
    var hasMatchedLeftovers = false
    /// How far looking for photos that can be copies has got.
    enum CopySearch {
        /// After this place in the list of all items, or with the first one if it is nil.
        case goesOn(after: SizePosition?)
        case isDone
    }

    /// Kept while the check gives way. Otherwise the search would never end if the user opened a
    /// folder every few seconds. Each check begins anew, because there can be new photos.
    var copySearch = CopySearch.goesOn(after: nil)
    /// Whether a video couldn't be read because ffprobe is missing. The check then tries
    /// no other one, and says so at its end.
    var lacksFFprobe = false
    var ffprobe: CatalogIndexer.FFprobeUse { lacksFFprobe ? .isMissing : .optional }
    /// The missing folders it has looked for already.
    var lookedUpFolderIDs: Set<Int64> = []
    /// The folders it has checked, or couldn't read.
    var checkedFolderIDs: Set<Int64> = []
    /// `folderIDs` and all known folders inside them. Empty for a check of the whole library.
    private(set) var scope: Set<Int64> = []
    /// The folders of which it found out that nobody can tell yet whether they, or those in them, only got another
    /// name. They wait, and so does everything inside them.
    var undecidedFolderIDs: Set<Int64> = []
    /// How often it has begun to compare the folders in one since it last decided about them, by the ID of that one.
    private var comparisonCounts: [Int64: Int] = [:]
    /// How often it may do that. An interruption costs everything that was read, so a large folder could hold up the
    /// rest of the check for a whole day if the user keeps opening others. After this, it waits for the next check.
    static let mostComparisons = 3
    /// Which place the folders have that a check begins with. All others have none.
    private(set) var ranks: [Int64: Int] = [:]
    /// The sizes of the files that were new or changed in the folders that a check of chosen ones
    /// looked at, once they are saved. Unread photos of these sizes can be the same ones, wherever they are.
    var newFileSizes: Set<Int64> = []
    /// What it found in the chosen folders. Unlike `changes`, it is kept until the end.
    private var findings = FolderCheckFindings()
    /// What it changed since `takeChanges` was last called.
    public internal(set) var changes = FoundChanges()
    /// When the check began that this one goes on with, or nil if it starts anew.
    let goingOnSince: Int64?
    /// When reading what is left has to end, because the daily check is due then.
    let readsUntil: Int64?

    /// A rescan that looks for changes.
    ///
    /// If `start` isn't nil, it goes on with a check that began then: it leaves out the folders
    /// that were listed since and haven't changed after that. `previous` is what is still known about
    /// that one. What it couldn't hash isn't tried again, and twins that it couldn't read still hold up matches. But it
    /// looks for twins again: a photo that went missing since can be in the place of one that was read
    /// before. It begins with `firstFolder`.
    public init(
        goingOnSince start: Int64? = nil,
        with previous: ScheduledRescan? = nil,
        isDaily: Bool = true,
        beginningWith firstFolder: FirstFolder? = nil,
        hashingLimit: Int = Self.defaultHashingLimit
    ) {
        looksForChanges = true
        folderIDs = nil
        readiesMove = false
        otherFolderIDs = []
        self.isDaily = isDaily
        self.firstFolder = firstFolder
        self.hashingLimit = hashingLimit
        goingOnSince = start
        readsUntil = nil
        failedFiles = previous?.failedFiles ?? FailedFiles()
        failedTwinIDs = previous?.failedTwinIDs ?? []
        unknownPlaces = previous?.unknownPlaces ?? UnknownPlaces()
    }

    /// One that looks for changes in these folders and everything inside them. It goes first, so it
    /// doesn't begin with what earlier checks left over elsewhere.
    public init(ofFolders folderIDs: [Int64], hashingLimit: Int = Self.defaultHashingLimit) {
        looksForChanges = true
        self.folderIDs = folderIDs
        readiesMove = false
        otherFolderIDs = []
        isDaily = true
        firstFolder = nil
        self.hashingLimit = hashingLimit
        goingOnSince = nil
        readsUntil = nil
    }

    /// One of a folder that the user wants to move or rename outside chidori (`MoveReadiness`). It has no
    /// limit, because they are waiting for it and know how many photos it has to read.
    ///
    /// - Parameter others: Folders elsewhere that weren't checked for too long (`MoveReadiness`).
    public init(readyingMoveOf folderID: Int64, with others: Set<Int64>) {
        looksForChanges = true
        folderIDs = [folderID]
        readiesMove = true
        otherFolderIDs = others
        isDaily = true
        firstFolder = nil
        hashingLimit = .max
        goingOnSince = nil
        readsUntil = nil
    }

    /// One that only reads what `previous` and those before it left. It matches once, at its end.
    ///
    /// What the last one couldn't hash isn't tried again. Otherwise such files would use up the
    /// limit each time, and rescans would never end. From `end` on, it reads nothing more.
    public init(
        readingWhatIsLeftAfter previous: ScheduledRescan?,
        until end: Int64? = nil,
        hashingLimit: Int = Self.defaultHashingLimit
    ) {
        looksForChanges = false
        folderIDs = nil
        readiesMove = false
        otherFolderIDs = []
        isDaily = false
        firstFolder = nil
        self.hashingLimit = hashingLimit
        goingOnSince = nil
        readsUntil = end
        failedFiles = previous?.failedFiles ?? FailedFiles()
        unknownPlaces = previous?.unknownPlaces ?? UnknownPlaces()
        if let twins = previous?.twins, !twins.toRead.isEmpty { self.twins = twins }
        hasMatchedLeftovers = true
    }

    /// One that only looks again at the folders that may have got another name, right after the user has opened
    /// one of them. It counts as reading photos, because that is what takes long about it.
    init(onlyComparingNamesWithLimit hashingLimit: Int) {
        self.init(readingWhatIsLeftAfter: nil, hashingLimit: hashingLimit)
        onlyComparesNames = true
    }

    /// Counts it too. So call it right before the folders in this one are compared.
    mutating func mayCompare(in folderID: Int64) -> Bool {
        comparisonCounts[folderID, default: 0] += 1
        return comparisonCounts[folderID, default: 0] <= Self.mostComparisons
    }

    /// The folders in this one were compared to the end. So if another one in it is renamed later, that is a new case.
    mutating func noteCompared(in folderID: Int64) { comparisonCounts[folderID] = nil }

    /// Whether it lists all folders that may have changed. Other checks leave out most of the library.
    var isOfAllFolders: Bool { looksForChanges && folderIDs == nil }

    /// Whether an earlier part of the check has looked at the folder, also before quitting.
    func isDone(with folder: Folder, at now: Int64) -> Bool {
        if checkedFolderIDs.contains(folder.id) { return true }
        // A stale folder has to be read again. A time later than now is from a wrong clock.
        guard let goingOnSince, folder.indexState == .indexed, let time = folder.lastCheckedAt else {
            return false
        }
        return time > goingOnSince && time <= now
    }

    /// Whether a check of all folders has still to list this one.
    func hasToList(_ folder: Folder) -> Bool {
        !checkedFolderIDs.contains(folder.id)
            && (folderLook.hasToList(folder.id) || firstFolder?.id == folder.id)
    }

    /// Counts a photo that was read only for its fingerprint, and returns how many there are now.
    mutating func countPhoto(isLabeled: Bool) -> CheckProgress.Amount {
        if isLabeled { labeledPhotoCount += 1 } else { otherPhotoCount += 1 }
        return .photos(labeled: labeledPhotoCount, others: otherPhotoCount)
    }

    /// Call it before reading a file that can wait. Returns false if the limit is used up.
    mutating func takeHashAttempt() -> Bool {
        guard hashAttempts < hashingLimit else {
            hasReachedLimit = true
            return false
        }
        hashAttempts += 1
        return true
    }

    /// Whether `takeHashAttempt` already has the answer that it would have after `count` other files
    /// were read and used. Each of them can still count up to two more reads (`countRead`). Before the
    /// limit is reached with that many files, the next one has to wait for them.
    func isLimitDecided(before count: Int) -> Bool {
        count == 0 || hashAttempts >= hashingLimit || hashAttempts + 2 * count < hashingLimit
    }

    /// Counts a read that the limit doesn't stop: of a file that may be another photo than the
    /// labeled one the catalog knows there, the second one of a file that turned out to be
    /// another photo, because what was begun is finished, and those of matching, which
    /// couldn't decide anything without them.
    mutating func countRead() {
        hashAttempts += 1
    }

    /// Whether to read a fingerprint. Counts the read if so.
    mutating func allows(_ read: FileDecision.FingerprintRead) -> Bool {
        switch read {
        case .no:
            return false
        case .ifLimitAllows:
            return takeHashAttempt()
        case .required:
            countRead()
            return true
        }
    }

    /// Remembers that this file couldn't be hashed.
    mutating func recordHashFailure(of file: ListedFile) {
        failedFiles.insert(file)
    }

    mutating func recordHashFailure(of item: MediaItem) {
        recordHashFailure(of: ListedFile(of: item))
    }

    /// Whether hashing this file has failed. If it changed since, it is another one.
    func hasFailed(_ file: ListedFile) -> Bool {
        failedFiles.contains(file)
    }

    func hasFailed(_ item: MediaItem) -> Bool {
        hasFailed(ListedFile(of: item))
    }

    /// Remembers that a twin was read again, or can't be read.
    mutating func recordRead(ofTwin itemID: Int64) {
        twins?.toRead.remove(itemID)
    }

    /// Finds the folders that it is about, or that it begins with, among all known ones, which
    /// have to be in the order of their IDs. Each part of a check does it, because there can be
    /// new ones.
    mutating func findFolders(among folders: [Folder]) {
        func withAllInside(_ chosen: [Int64]) -> Set<Int64> {
            var found = Set(chosen)
            // The catalog adds a parent before its subfolders, so one pass is enough.
            for folder in folders where folder.parentID.map(found.contains) == true {
                found.insert(folder.id)
            }
            return found
        }
        if let folderIDs {
            scope = withAllInside(folderIDs)
        }
        if let firstFolder {
            let inside = firstFolder.includesSubfolders ? withAllInside([firstFolder.id]) : []
            ranks = Dictionary(uniqueKeysWithValues: inside.map { ($0, 1) })
            ranks[firstFolder.id] = 2
        }
    }

    /// Whether it is about this folder.
    func covers(_ folderID: Int64) -> Bool {
        folderIDs == nil || scope.contains(folderID) || otherFolderIDs.contains(folderID)
    }

    /// Whether it only lists this folder (`otherFolderIDs`).
    func onlyLists(_ folderID: Int64) -> Bool {
        otherFolderIDs.contains(folderID) && !scope.contains(folderID)
    }

    /// The same for these folders, which came back inside such a one.
    mutating func onlyList(_ folderIDs: [Int64]) {
        otherFolderIDs.formUnion(folderIDs)
    }

    /// Remembers what it found in one of the chosen folders, once that is in the catalog.
    mutating func record(_ found: FolderCheckFindings.Found, in folderID: Int64) {
        if scope.contains(folderID) {
            findings.add(found)
        }
    }

    /// Remembers that a folder got another name outside chidori.
    /// - Parameter renamedIDs: All folders that have another path now.
    mutating func recordNewName(of folderID: Int64, renamedIDs: Set<Int64>) {
        // The one with the new name can be above the chosen ones.
        if !scope.isDisjoint(with: renamedIDs) { findings.add(.renamedFolder(folderID)) }
    }

    /// Remembers that a new item turned out to be a photo that was in another place before.
    mutating func recordMove(of itemID: Int64, from oldFolderID: Int64, to newItem: MediaItem) {
        if scope.contains(oldFolderID) || scope.contains(newItem.folderID) {
            findings.addMove(of: itemID, to: newItem.path.canonicalKey)
        }
    }

    /// Notes which of the chosen folders it leaves to an index job, given all that wait for one.
    mutating func recordWaiting(_ waitingIDs: Set<Int64>) {
        findings.waitingFolderIDs = waitingIDs.intersection(scope).subtracting(checkedFolderIDs)
    }

    /// Notes which of the chosen folders are missing once everything was compared, given all folders
    /// in the order of their IDs, and those missing ones that have photos directly in them.
    mutating func recordMissing(among folders: [Folder], withItems foldersWithItems: Set<Int64>) {
        guard let folderIDs else { return }
        let missing = folders.filter(\.isMissing)
        findings.goneFolderIDs = Set(missing.map(\.id))
        findings.goneInsideIDs = Set(missing.filter { $0.parentID.map(findings.goneFolderIDs.contains) == true }.map(\.id))
        findings.missingChosenFolders = missing.filter { folderIDs.contains($0.id) }
        // These and everything inside them. One that was missing before is no news, unless it was chosen.
        var newlyMissing = findings.missingFolderIDs.union(findings.missingChosenFolders.map(\.id))
        for folder in missing where folder.parentID.map(newlyMissing.contains) == true {
            newlyMissing.insert(folder.id)
        }
        findings.areFoldersMissingWithPhotos = !newlyMissing.isDisjoint(with: foldersWithItems)
    }

    /// What it found in the chosen folders so far, or nil if it is about the whole library.
    public var folderReport: FolderCheckReport? {
        folderIDs.map { findings.report(of: $0, checkedFolderIDs: checkedFolderIDs.intersection(scope)) }
    }

    /// Returns the changes that weren't shown yet, and forgets them.
    public mutating func takeChanges() -> FoundChanges {
        defer { changes = FoundChanges() }
        return changes
    }

    /// The same for only what the window can't see by reading everything again: the items with new pictures,
    /// and the old names of folders. All other changes stay.
    mutating func takeWhatOnlyTheCheckKnows() -> FoundChanges {
        defer {
            changes.itemIDsWithNewPictures = []
            changes.renamedFolders = []
        }
        return FoundChanges(
            itemIDsWithNewPictures: changes.itemIDsWithNewPictures, renamedFolders: changes.renamedFolders)
    }
}

/// Summary of one folder rescan.
///
/// `addedItemCount` counts newly created items, `updatedItemCount` counts
/// existing items whose file identity, metadata or spelling changed (including a
/// restored missing item), `newlyMissingItemCount` counts items that became
/// missing and were not adopted as a rename/move, and `adoptedRenameMoveCount`
/// counts missing items whose identity moved to a new path. Fingerprint-only
/// backfills of unchanged items are not counted as updates.
/// `addedSubfolderCount` counts child folders registered for the first time, and
/// `updatedSubfolderCount` those whose name changed only in case or Unicode form
/// or whose second spelling appeared or went away, and those that were missing
/// and came back. `missingSubfolderCount` counts those that became missing.
public struct RescanReport: Equatable, Sendable {
    public let folderID: Int64
    public let addedItemCount: Int
    public let updatedItemCount: Int
    public let newlyMissingItemCount: Int
    public let adoptedRenameMoveCount: Int
    public let addedSubfolderCount: Int
    public let updatedSubfolderCount: Int
    public let missingSubfolderCount: Int
    /// Whether the folder itself is gone. It and everything inside it was marked
    /// missing, and all counts are 0.
    public let isFolderMissing: Bool
    /// Whether the folder itself was `stale` and is `indexed` again.
    public internal(set) var becameIndexed = false
    /// Whether the folder, or some in it, may only have got another name. Then nothing was decided about those, and
    /// a check has to find it out (`CatalogIndexer.compareRenamedFolders`).
    public internal(set) var waitsForNewName = false

    /// Whether the rescan changed anything the folder's contents show.
    public var itemsChanged: Bool {
        addedItemCount > 0
            || updatedItemCount > 0
            || newlyMissingItemCount > 0
            || adoptedRenameMoveCount > 0
            || isFolderMissing
    }

    /// Whether the rescan changed anything the folder list shows about the folders in this one.
    public var subfoldersChanged: Bool {
        addedSubfolderCount > 0
            || updatedSubfolderCount > 0
            || missingSubfolderCount > 0
            || isFolderMissing
    }
}

/// The folder that a check of the whole library begins with.
public struct FirstFolder: Equatable, Sendable {
    let id: Int64
    /// Whether everything inside it comes before the other folders, too.
    let includesSubfolders: Bool

    public init(id: Int64, includesSubfolders: Bool) {
        self.id = id
        self.includesSubfolders = includesSubfolders
    }
}

/// What a check of chosen folders found in them, for telling the user.
///
/// It isn't the sum of what happened. A photo that was new or missing for a moment, until the check
/// recognized it, only counts as moved.
public struct FolderCheckReport: Equatable, Sendable {
    public let folderIDs: [Int64]
    /// How many of these folders and those inside them it looked at. Those that were never completely
    /// indexed are left out, and so are those that couldn't be read or are missing.
    public let checkedFolderCount: Int
    public var newCount = 0
    public var movedCount = 0
    public var changedCount = 0
    /// Photos that were missing and are there again.
    public var returnedCount = 0
    public var missingCount = 0
    public var newFolderCount = 0
    public var returnedFolderCount = 0
    /// Folders inside the chosen ones that are gone since the check began. What was in them isn't counted.
    public var missingFolderCount = 0
    /// Folders that got another name, without what is in them. They can be above the chosen ones.
    public var renamedFolderCount = 0
    /// Those of the chosen folders that are gone themselves, whenever that happened.
    public var missingFolders: [Folder] = []
    /// Whether photos are missing after the check that may be in a folder that it didn't look at: those
    /// that went missing during it, and those in folders that did or were chosen.
    public var mayHaveMovedAway = false
    public var unreadableFolderIDs: [Int64] = []
    /// Folders that an index job still has to read, so the check left them out.
    public var waitingFolderCount = 0

    public init(folderIDs: [Int64], checkedFolderCount: Int) {
        self.folderIDs = folderIDs
        self.checkedFolderCount = checkedFolderCount
    }
}

/// Collects what a check of chosen folders finds, each photo and folder once. The check can end and
/// go on in the middle of a folder, so only what is in the catalog counts.
struct FolderCheckFindings: Sendable {
    /// Places are canonical paths, because a new item has no ID before it is saved.
    enum Found: Sendable {
        case new(place: String)
        case changed(place: String)
        case returned(itemID: Int64)
        case missing(itemID: Int64, place: String)
        case newFolder(Int64)
        case returnedFolder(Int64)
        case missingFolder(Int64)
        case renamedFolder(Int64)
        case unreadableFolder(Int64)
    }

    private var newPlaces: Set<String> = []
    private var changedPlaces: Set<String> = []
    private var movedIDs: Set<Int64> = []
    private var returnedIDs: Set<Int64> = []
    private var missingIDs: Set<Int64> = []
    private var newFolderIDs: Set<Int64> = []
    private var returnedFolderIDs: Set<Int64> = []
    private(set) var missingFolderIDs: Set<Int64> = []
    private var renamedFolderIDs: Set<Int64> = []
    private var unreadableFolderIDs: Set<Int64> = []
    var waitingFolderIDs: Set<Int64> = []
    /// These four are only known at the end (`ScheduledRescan.recordMissing`). The first has the
    /// missing folders of the whole library, and the second those of them that are inside another.
    var goneFolderIDs: Set<Int64> = []
    var goneInsideIDs: Set<Int64> = []
    var missingChosenFolders: [Folder] = []
    var areFoldersMissingWithPhotos = false

    /// What a file that is saved means to the user.
    static func found(_ outcome: FileDecision.Outcome, at place: String) -> [Found] {
        var found: [Found] = []
        if let displaced = outcome.displaced {
            found.append(.missing(itemID: displaced.id, place: place))
        }
        if let owner = outcome.owner {
            found.append(owner.isMissing ? .returned(itemID: owner.id) : .changed(place: place))
        } else {
            found.append(.new(place: place))
        }
        return found
    }

    mutating func add(_ found: Found) {
        switch found {
        case .new(let place):
            newPlaces.insert(place)
        case .changed(let place):
            if !newPlaces.contains(place) { changedPlaces.insert(place) }
        case .returned(let id):
            // One that this check missed before is just there.
            if missingIDs.remove(id) == nil { returnedIDs.insert(id) }
        case .missing(let id, let place):
            changedPlaces.remove(place)
            // What came and went during the check is no news.
            if newPlaces.remove(place) == nil, returnedIDs.remove(id) == nil { missingIDs.insert(id) }
        case .newFolder(let id):
            newFolderIDs.insert(id)
        case .returnedFolder(let id):
            if missingFolderIDs.remove(id) == nil { returnedFolderIDs.insert(id) }
        case .missingFolder(let id):
            if newFolderIDs.remove(id) == nil, returnedFolderIDs.remove(id) == nil { missingFolderIDs.insert(id) }
        case .renamedFolder(let id):
            renamedFolderIDs.insert(id)
        case .unreadableFolder(let id):
            unreadableFolderIDs.insert(id)
        }
    }

    mutating func addMove(of itemID: Int64, to place: String) {
        newPlaces.remove(place)
        changedPlaces.remove(place)
        missingIDs.remove(itemID)
        movedIDs.insert(itemID)
    }

    /// `checkedFolderIDs` are the folders that the check is done with, also those it couldn't read.
    func report(of folderIDs: [Int64], checkedFolderIDs: Set<Int64>) -> FolderCheckReport {
        let lookedAt = checkedFolderIDs.subtracting(unreadableFolderIDs).subtracting(goneFolderIDs)
        var report = FolderCheckReport(folderIDs: folderIDs, checkedFolderCount: lookedAt.count)
        report.newCount = newPlaces.count
        report.movedCount = movedIDs.count
        report.changedCount = changedPlaces.count
        report.returnedCount = returnedIDs.count
        report.missingCount = missingIDs.count
        report.newFolderCount = newFolderIDs.count
        report.returnedFolderCount = returnedFolderIDs.count
        report.renamedFolderCount = renamedFolderIDs.count
        report.missingFolders = missingChosenFolders
        // One inside another is only noticed on its own if it was looked at first.
        report.missingFolderCount = missingFolderIDs
            .subtracting(goneInsideIDs).subtracting(missingChosenFolders.map(\.id)).count
        report.mayHaveMovedAway = !missingIDs.isEmpty || areFoldersMissingWithPhotos
        report.unreadableFolderIDs = unreadableFolderIDs.sorted()
        report.waitingFolderCount = waitingFolderIDs.count
        return report
    }
}
