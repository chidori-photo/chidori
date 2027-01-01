/// Whether the user can move or rename a folder outside chidori without losing a label, a rating or
/// keywords (issue #1055, decision 0017).
///
/// All of these stay in the catalog, with the photo's fingerprint. After a move, a check finds a
/// new file with that fingerprint, and only if exactly one photo is missing and exactly one is new do
/// they follow. So the answer is only yes if that is certain for each photo, as far as the last checks
/// can tell. Whatever isn't known is an obstacle.
public struct MoveReadiness: Equatable, Sendable {
    /// Why a labeled photo might not be recognized. Each photo has only the first that applies.
    public enum PhotoObstacle: Hashable, Sendable {
        /// Its file is empty, and all empty files are the same.
        case empty
        /// It still has to be read.
        case unread
        case unreadable(PhotoReadFailure)
        /// It is in the folder more than once. After a move, all of them are new.
        case copyInside
        /// A photo with the same content is missing. Nobody could tell which of the two was moved.
        case missingCopy
        /// Another photo with the same size still has to be read, and could be a copy.
        case possibleCopy
        /// The same, but chidori couldn't read that one, or no check reads its folder. If it can be read
        /// after a move, it may get the label (decision 0017).
        case unreadablePossibleCopy
        /// A copy is new, and wasn't compared yet. After a move, both would be new.
        case newCopy
    }

    /// Why nobody knows what is in a folder now.
    public enum FolderObstacle: Hashable, CaseIterable, Sendable {
        case neverIndexed
        /// An index job is working on it, or will soon. A check leaves it to that.
        case indexing
        case unreadable
        /// It wasn't listed for a day, or has to be listed again.
        case unchecked
        /// It, or a file directly in it, has a name in two spellings. Which of the two chidori shows
        /// can change with a move.
        case twoSpellings
        /// It is elsewhere in the library, and wasn't checked for changes for two days. A copy that
        /// nobody knows could be there. If it is found after a move, before the moved photo or together
        /// with it, that one doesn't get the label. Or a known copy is gone, and both would be missing.
        case otherUnchecked
        /// The same, but the last check couldn't read the folder. The first one that can finds the copy.
        case otherUnreadable
        /// The same, but an index job still has to look into the folder.
        case otherIndexing
    }

    /// How many photos and videos in the folder and everything inside it have a label, a rating or
    /// keywords. Missing ones don't count, because they can't be moved.
    public internal(set) var photoCount = 0
    public internal(set) var photos: [PhotoObstacle: Int] = [:]
    public internal(set) var folders: [FolderObstacle: Int] = [:]
    /// How many of these folders have a color label of their own. It doesn't move along to another folder. The
    /// root folder doesn't count, because only those inside it can be moved.
    public internal(set) var labeledFolderCount = 0
    /// How many of those also lose it with another name in the same place. Nothing shows that it is the same folder
    /// if no file with content is in the one that is renamed, or in one inside it (`LikeFolders.certain`).
    public internal(set) var unrecognizedFolderCount = 0
    /// The smart collections with a rule about one of these folders, or about a path with the name of
    /// the one that is moved. A move changes no rules.
    public internal(set) var collectionNames: [CollectionName] = []
    /// When the one was checked that was checked longest ago. Nil if one never was.
    public internal(set) var lastCheckedAt: Int64?
    /// Whether every folder of the library was completely indexed. If not, a copy can be where nobody
    /// has looked, and a move to such a folder isn't noticed.
    public internal(set) var isLibraryIndexed = true
    /// The folders behind `otherUnchecked` that a check can look at.
    public internal(set) var otherFolderIDsToCheck: Set<Int64> = []

    public init() {}

    public var isSafe: Bool { photoCount > 0 && photos.isEmpty && folders.isEmpty }

    /// Whether some photos can't be recognized after a move, however much chidori reads.
    public var isImpossible: Bool {
        photos.keys.contains { [.empty, .copyInside, .missingCopy].contains($0) }
    }

    /// Whether a check of the folder that also reads its photos can remove an obstacle.
    var canCheckHelp = false

    /// The same, and none is there that lasts.
    public var canImprove: Bool { canCheckHelp && !isImpossible }
}

/// Works out the `MoveReadiness` of a folder from what the catalog has. It has the rules, and the
/// catalog only finds the rows.
///
/// It keeps no photo longer than it needs, because a library has millions.
public struct MoveReadinessCount {
    /// What matters about a folder.
    public struct FolderFacts: Sendable {
        let id: Int64
        let parentID: Int64?
        let indexState: IndexState
        /// When it was last listed.
        let lastCheckedAt: Int64?
        /// When a check of all folders last found that nothing directly in it was created, deleted, renamed or
        /// moved since it was listed, or nil if that isn't known. A file that was overwritten in place doesn't
        /// show (`FolderLook`).
        let unchangedAt: Int64?
        let hasFailed: Bool
        let isMissing: Bool
        let subfoldersKnown: Bool
        let hasOtherName: Bool
        let hasLabel: Bool
        let isChosen: Bool

        public init(
            id: Int64, parentID: Int64?, indexState: IndexState, lastCheckedAt: Int64?, unchangedAt: Int64?, hasFailed: Bool,
            isMissing: Bool, isChosen: Bool, subfoldersKnown: Bool, hasOtherName: Bool, hasLabel: Bool
        ) {
            self.id = id
            self.parentID = parentID
            self.indexState = indexState
            self.lastCheckedAt = lastCheckedAt
            self.unchangedAt = unchangedAt
            self.hasFailed = hasFailed
            self.isMissing = isMissing
            self.subfoldersKnown = subfoldersKnown
            self.hasOtherName = hasOtherName
            self.hasLabel = hasLabel
            self.isChosen = isChosen
        }

        /// - Parameter lastLookAt: When the last check of all folders ended.
        public init(_ folder: Folder, lastLookAt: Int64?) {
            self.init(
                id: folder.id, parentID: folder.parentID, indexState: folder.indexState,
                lastCheckedAt: folder.lastCheckedAt,
                unchangedAt: folder.listedModifiedAt == nil ? nil : lastLookAt, hasFailed: folder.failure != nil, isMissing: folder.isMissing,
                isChosen: folder.isChosen, subfoldersKnown: folder.subfoldersKnown, hasOtherName: folder.otherName != nil,
                hasLabel: folder.colorLabel != nil)
        }
    }

    /// What matters about a photo or video. `Fingerprint` is whatever tells two contents apart.
    public struct Photo<Fingerprint: Equatable & Sendable>: Sendable {
        public let id: Int64
        public let folderID: Int64
        public let fileSize: Int64
        public let modifiedAt: Int64
        /// Nil also if it is present and its file has to be read once more (`DueReads`).
        public let fingerprint: Fingerprint?
        public let isMissing: Bool
        public let isProvisional: Bool
        public let isAnnotated: Bool

        public init(
            id: Int64, folderID: Int64, fileSize: Int64, modifiedAt: Int64, fingerprint: Fingerprint?,
            isMissing: Bool, isProvisional: Bool, isAnnotated: Bool
        ) {
            self.id = id
            self.folderID = folderID
            self.fileSize = fileSize
            self.modifiedAt = modifiedAt
            self.fingerprint = fingerprint
            self.isMissing = isMissing
            self.isProvisional = isProvisional
            self.isAnnotated = isAnnotated
        }
    }

    /// The folder is the one that the user works on, and checking it takes little time. So only a listing
    /// counts, which also shows a photo that was overwritten in place.
    private static let daysInside: Int64 = 1
    /// Here it also counts if a check only saw that the folder hasn't changed, because this is about new and
    /// missing copies. All folders are listed only once a week. Two days, so that the answer isn't no after
    /// each day without chidori.
    private static let daysElsewhere: Int64 = 2

    /// The folders whose photos no check reads (`CatalogIndexer.foldersToRead`).
    private let unreadFolderIDs: Set<Int64>
    private let rootID: Int64?
    /// The folder and all that are inside it, without missing ones.
    public let folderIDs: Set<Int64>
    /// The folder that is renamed for each of these: the one that this is about, or for the root folder the one
    /// directly in it.
    private let renamedIDs: [Int64: Int64]
    /// How many labeled folders are in each of those that has any, as long as no file with content was found there.
    private var labeledWithoutContent: [Int64: Int]
    /// The folders in which a file with content would show that a labeled one is the same after a rename. None that
    /// was never completely indexed, because that isn't compared.
    public let foldersToFindContentIn: [Int64]
    private let failures: ReadFailures
    private var readiness = MoveReadiness()

    /// - Parameters:
    ///   - folders: All of the library, each after the one it is in.
    ///   - waitingIDs: Those that the active index job still has to do, unless they are `indexing`.
    public init(
        of folderID: Int64, among folders: [FolderFacts], waiting waitingIDs: Set<Int64>, at now: Int64,
        failures: ReadFailures
    ) {
        self.failures = failures
        rootID = folders.first { $0.parentID == nil }?.id
        var inside: Set<Int64> = []
        var missing: Set<Int64> = []
        var unread: Set<Int64> = []
        var times: [Int64?] = []
        var renamed: [Int64: Int64] = [:]
        var labeled: [Int64: Int] = [:]
        var indexedInside: [Int64] = []
        for folder in folders {
            if folder.isMissing || folder.parentID.map(missing.contains) == true {
                missing.insert(folder.id)
                continue
            }
            let wasIndexed = folder.lastCheckedAt != nil
            // Only an index job writes a failure down. A check just leaves the folder `stale`.
            let hasFailed = folder.hasFailed
                || folder.indexState == .stale && failures.folderIDs.contains(folder.id)
            let isLeftToJob = !hasFailed && (folder.indexState == .indexing || waitingIDs.contains(folder.id)
                || folder.isChosen && !wasIndexed)
            if isLeftToJob || hasFailed && !wasIndexed { unread.insert(folder.id) }
            if !wasIndexed { readiness.isLibraryIndexed = false }
            func wasSeen(_ time: Int64?, inDays days: Int64) -> Bool {
                folder.subfoldersKnown && time.map { RescanSchedule.isWithin(days: days, since: $0, at: now) } ?? false
            }
            let wasSeenLately = wasSeen(folder.lastCheckedAt, inDays: Self.daysElsewhere)
                || wasSeen(folder.unchangedAt, inDays: Self.daysElsewhere)
            guard folder.id == folderID || folder.parentID.map(inside.contains) == true else {
                if isLeftToJob {
                    readiness.folders[.otherIndexing, default: 0] += 1
                } else if !wasIndexed {
                    // One that the user never chose, or that never could be read: nothing in it turns up
                    // by itself.
                } else if hasFailed {
                    // One failure doesn't make old what a check saw yesterday.
                    if !wasSeenLately { readiness.folders[.otherUnreadable, default: 0] += 1 }
                } else if folder.indexState != .indexed || !wasSeenLately {
                    readiness.folders[.otherUnchecked, default: 0] += 1
                    readiness.otherFolderIDsToCheck.insert(folder.id)
                    readiness.canCheckHelp = true
                }
                continue
            }
            inside.insert(folder.id)
            times.append(folder.lastCheckedAt)
            if let parentID = folder.parentID {
                let renamedID = renamed[parentID] ?? folder.id
                renamed[folder.id] = renamedID
                if wasIndexed { indexedInside.append(folder.id) }
                if folder.hasLabel { labeled[renamedID, default: 0] += 1 }
            }
            if folder.hasOtherName { readiness.folders[.twoSpellings, default: 0] += 1 }
            let obstacle: MoveReadiness.FolderObstacle? =
                if hasFailed { .unreadable }
                else if isLeftToJob { .indexing }
                else if !wasIndexed { .neverIndexed }
                else if folder.indexState != .indexed || !wasSeen(folder.lastCheckedAt, inDays: Self.daysInside) { .unchecked }
                else { nil }
            if let obstacle { readiness.folders[obstacle, default: 0] += 1 }
            // A check looks into no folder that was never completely indexed.
            if obstacle == .unchecked || obstacle == .unreadable && wasIndexed { readiness.canCheckHelp = true }
        }
        folderIDs = inside
        unreadFolderIDs = unread
        renamedIDs = renamed
        labeledWithoutContent = labeled
        foldersToFindContentIn = indexedInside.filter { id in renamed[id].map { labeled[$0] != nil } ?? false }
        readiness.labeledFolderCount = labeled.values.reduce(0, +)
        readiness.unrecognizedFolderCount = readiness.labeledFolderCount
        readiness.lastCheckedAt = times.contains(nil) ? nil : times.compactMap(\.self).min()
    }

    /// Notes which of `foldersToFindContentIn` have a file with content that isn't missing.
    public mutating func addFoldersWithContent(_ ids: [Int64]) {
        for id in ids {
            guard let renamedID = renamedIDs[id], let count = labeledWithoutContent.removeValue(forKey: renamedID)
            else { continue }
            readiness.unrecognizedFolderCount -= count
        }
    }

    /// Notes how many files in the folder have a name in two spellings.
    public mutating func addFilesInTwoSpellings(_ count: Int) {
        if count > 0 { readiness.folders[.twoSpellings, default: 0] += count }
    }

    /// Adds a smart collection if it has a rule about a place that a move changes. Call it for each.
    ///
    /// - Parameter path: The canonical path of the folder that is moved, without that of the root
    ///   folder and with a slash before each name. Empty for the root folder, whose name nobody changes.
    public mutating func add(_ collection: SmartCollection, movingFolderAt path: String) {
        let isAbout = collection.rules.targets.contains { target in
            if case .folder(let id) = target { id != rootID && folderIDs.contains(id) } else { false }
        } || collection.rules.pathTexts.contains { $0.isAbout(folderAt: path) }
        if isAbout { readiness.collectionNames.append(collection.name) }
    }

    /// Adds a labeled photo in the folder whose size no other photo has, also no missing one.
    public mutating func add<Fingerprint>(alone photo: Photo<Fingerprint>) {
        var group = SameSize<Fingerprint>()
        add(photo, to: &group)
        end(&group)
    }

    /// Photos of one size, while they are added.
    public struct SameSize<Fingerprint: Equatable & Sendable> {
        fileprivate var fileSize: Int64?
        fileprivate var hasUnread = false
        fileprivate var hasUnreadable = false
        /// When missing photos were changed that were never read, in seconds.
        fileprivate var missingUnreadSeconds: Set<Int64> = []
        /// Those with the same fingerprint.
        fileprivate var fingerprint: Fingerprint?
        fileprivate var labeledCount = 0
        fileprivate var labeledSecond: Int64 = 0
        fileprivate var insideCount = 0
        fileprivate var hasNewOutside = false
        fileprivate var hasMissing = false

        public init() {}
    }

    /// Adds a photo, whether it is in the folder or not. They have to come by size, and those of a size
    /// by fingerprint, those without one first. Call `end` after the last one.
    public mutating func add<Fingerprint>(_ photo: Photo<Fingerprint>, to group: inout SameSize<Fingerprint>) {
        if group.fileSize != photo.fileSize {
            end(&group)
            group = SameSize()
            group.fileSize = photo.fileSize
        } else if group.fingerprint != photo.fingerprint {
            end(&group)
        }
        group.fingerprint = photo.fingerprint
        let isInside = !photo.isMissing && folderIDs.contains(photo.folderID)
        let isLabeled = isInside && photo.isAnnotated
        if isLabeled { readiness.photoCount += 1 }
        guard photo.fileSize > 0 else {
            if isLabeled { note(.empty) }
            return
        }
        guard photo.fingerprint != nil else {
            if photo.isMissing {
                group.missingUnreadSeconds.insert(KnownFile.second(of: photo.modifiedAt))
                return
            }
            let failure = failures.photos[photo.id]
            let isRead = !unreadFolderIDs.contains(photo.folderID)
            if isLabeled {
                note(failure.map { .unreadable($0) } ?? .unread)
                if isRead { readiness.canCheckHelp = true }
            }
            if failure == nil, isRead {
                group.hasUnread = true
            } else {
                group.hasUnreadable = true
            }
            return
        }
        if isLabeled {
            group.labeledCount += 1
            group.labeledSecond = KnownFile.second(of: photo.modifiedAt)
        }
        if isInside {
            group.insideCount += 1
        } else if photo.isMissing {
            // As in `MediaItem.canBeMatched`.
            if !photo.isProvisional || photo.isAnnotated { group.hasMissing = true }
        } else if photo.isProvisional {
            group.hasNewOutside = true
        }
    }

    /// Decides about the photos with the same fingerprint that were added last.
    public mutating func end<Fingerprint>(_ group: inout SameSize<Fingerprint>) {
        if group.labeledCount > 0 {
            let obstacle: MoveReadiness.PhotoObstacle? =
                if group.insideCount > 1 { .copyInside }
                // One without a fingerprint takes a file with its name, size and time for its own.
                else if group.hasMissing || group.missingUnreadSeconds.contains(group.labeledSecond) { .missingCopy }
                else if group.hasUnread { .possibleCopy }
                else if group.hasUnreadable { .unreadablePossibleCopy }
                else if group.hasNewOutside { .newCopy }
                else { nil }
            if let obstacle { note(obstacle, group.labeledCount) }
            if obstacle == .possibleCopy || obstacle == .newCopy { readiness.canCheckHelp = true }
        }
        group.labeledCount = 0
        group.insideCount = 0
        group.hasNewOutside = false
        group.hasMissing = false
    }

    public var result: MoveReadiness { readiness }

    private mutating func note(_ obstacle: MoveReadiness.PhotoObstacle, _ count: Int = 1) {
        readiness.photos[obstacle, default: 0] += count
    }
}
