// Covers "Labels, ratings and keywords never move to a photo I didn't give them to" in
// features/indexing/folder-rescan.feature, twins and folders that couldn't be read in
// features/labeling/labels-and-moves.feature, features/labeling/undo.feature, features/labeling/edit-keywords.feature
// "A rating stays with its photo" in features/labeling/ratings.feature, and "A folder's time never costs a label"
// in features/app/changed-folders.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// Does random things to a library and keeps track of which content the user gave
/// which label, rating and keywords. After every step, and between the writes of a check, it compares
/// that with the catalog. Quitting at any of these moments leaves what it saw.
///
/// There is one rule without exceptions (decision 0017, section 8): each label, rating and
/// keyword is on exactly the content it was given to, and none is lost.
///
/// Every version of a file has its own time, and the test remembers what it wrote
/// with it (`versions`). So it knows which content an item stands for without asking
/// the catalog about identity. Only twins share a time. For them, it remembers which file it served
/// when their places were read (`photos`), and a fingerprint of any other one is a mistake.
///
/// Nothing in a listing shows that twins changed places. So their labels may be in the wrong
/// place until a check of all folders ends, and after that they mustn't be (`expectInPlace`).
/// A check can be interrupted at any point, and goes on later, also after quitting. Whatever
/// happens, once the catalog stops looking for a missing photo, that isn't in the place of a
/// twin (`expectFollowed`).
///
/// A label, rating or keyword moves only if its photo isn't in the old place anymore, also if nothing
/// has looked there since the photo went missing, and not in the place of a twin (`expectGone`). And a
/// missing photo with any of them comes back only if it is really the one in its place (`expectReturned`).
///
/// In most libraries, the NAS says when folders changed, so checks list only some of them. In some,
/// those times and listings come late from the Mac's cache. Some times stay old although something changed, and some are in the
/// future. After a week of checks, one that lists every folder must find nothing new (`expectNothingLeft`).
///
/// Sometimes the Mac still says what was in a place right before a photo or folder was back: nothing, or the size
/// and time of another photo (`rememberLookup`). And sometimes what is back can't be opened yet.
///
/// Sometimes the NAS refuses to list a folder, and a photo with a label, rating or keywords is moved there while a
/// copy of it appears elsewhere (`moveToUnreadFolder`).
///
/// What the user gives to a twin is for the photo that they see in its place, whatever the
/// catalog has there. Until its file was read, nobody knows which one that is (`Pending`). Then the
/// test compares both, and decision 0017 says which differences are allowed: only those in
/// `AcceptedTwinCase` and `Limit`. Each is counted.
private final class RandomLibrary: @unchecked Sendable {
    /// An item, and all that decides what it is decoded to.
    private struct DecodedItem {
        /// The values of its row as one text.
        let row: String
        let folder: Folder?
        let item: MediaItem
    }

    /// What the user gives to photos.
    private enum Mark: Hashable {
        case label(Label)
        /// Stars or rejected, never unrated.
        case rating(Rating)
        case keyword(Int64)

        var kind: MarkKind {
            switch self {
            case .label: .label
            case .rating: .rating
            case .keyword: .keyword
            }
        }
    }

    /// Accepted cases are counted and limited for each of these alone.
    enum MarkKind {
        case label, rating, keyword
    }

    /// What the user wants: this content has this mark. A number below 0 stands for the photo of
    /// a `Pending` item.
    private struct Wish: Hashable {
        let content: Int64
        let mark: Mark
    }

    private struct File {
        /// Stands for the bytes. Sixteen different ones share each size.
        var content: Int64
        /// Only the time tells two versions with the same bytes apart.
        var time: Int64
        var captureDate: Int64?
        var isReadable = true
        /// Whether its time is half a second away from that of its twins.
        var isShifted = false
    }

    /// What one change did to one photo, as far as the user knows.
    private struct ChangedPhoto {
        enum Change: Equatable {
            case label(from: Label?, to: Label?)
            case rating(from: Rating, to: Rating)
            /// By the keyword's ID, which must stay the same for good.
            case keyword(Int64, isAdded: Bool)

            /// What the photo got, or nil if it only lost something.
            var gift: Mark? {
                switch self {
                case .label(_, let label): label.map { .label($0) }
                case .rating(_, let rating): rating == .unrated ? nil : .rating(rating)
                case .keyword(let id, let isAdded): isAdded ? .keyword(id) : nil
                }
            }
        }

        let itemID: Int64
        /// The time of its file.
        let time: Int64
        /// The photo that the user saw in the item's place, if they could.
        let seen: Int64?
        let change: Change
    }

    /// One change that the user can undo. The test keeps its own list of them.
    private struct Step {
        let number: Int
        /// One for each keyword that a photo got or lost, those of one photo together.
        let photos: [ChangedPhoto]
        /// The keywords that the change created or deleted, each after its parent.
        var created: [Keyword] = []
        var deleted: [Keyword] = []

        var isEmpty: Bool { photos.isEmpty && created.isEmpty && deleted.isEmpty }
    }

    /// The label, the rating and the keywords of one item.
    private struct Marks: Equatable {
        var label: Label?
        var rating = Rating.unrated
        var keywords: Set<Int64> = []

        var all: [Mark] {
            keywords.map { .keyword($0) } + (label.map { [.label($0)] } ?? [])
                + (rating == .unrated ? [] : [.rating(rating)])
        }
    }

    /// Something that gave marks to an item or took them away. The marks of an item follow
    /// from all of its events in their order, without those that are undone. So the test
    /// never asks what the catalog has, or what undo should do about it.
    private struct Event {
        enum Kind {
            /// A change with the number of its step.
            case change(ChangedPhoto.Change, step: Int)
            /// The item is the same photo as another one, which had these marks.
            case match(Marks)
        }

        let kind: Kind
        /// The photo that the item stood for then, like `Wish.content`, and the one that the
        /// user saw there.
        var photo: Int64 = 0
        var seen: Int64?
        var isUndone = false
    }

    /// The user gave something to a twin that had nothing, and its file wasn't read since. Or
    /// they gave something to one that was never read.
    private struct Pending {
        /// Stands for its photo in `Wish.content`.
        let key: Int64
        /// The photo that the catalog has there, or nil if it was never read.
        var known: Int64?
        /// Whether a read was due, and the item took another photo since.
        var isDue: Bool
        var isTaken = false
        /// The number of the first change to it. What is older comes back only by undo.
        let firstStep: Int
        /// The number of the change since which the read is due. It can be older than the first
        /// one here, if the user took everything away again in between.
        let dueSince: Int
    }

    /// Why nobody waits for the read of an item anymore.
    private enum PendingEnd {
        /// chidori quit, the file couldn't be read, or it left its place.
        case notRead
        /// The photo that the catalog had is there.
        case samePhoto
        /// The item has something from before, too.
        case hasOlderMarks
        case catalogKnowsNoTwin
    }

    /// Other cases in which decision 0017 says that another photo gets a label than the user saw.
    /// These are as before #513.
    enum Limit: CaseIterable {
        /// Twins changed places between the label and the read. The photo that is read gets it.
        case swappedBeforeTheRead
        /// The other photo was never in the catalog, so nobody notices it.
        case neverInTheCatalog
        /// The same, but chidori has read the other photo before. Unlabeled twins changed places unnoticed
        /// since, and now it knows the same photo in all of their places. It takes them for copies, which it never
        /// reads again. Decision 0017 lists this as not decided yet, so it is only counted.
        case forgotten
    }

    /// How a rescan or index job ends too early.
    private enum Ending: CaseIterable {
        case stop, disconnect, failedWrite
    }

    // The indexer calls back on other threads, while this one waits for it.
    private let lock = NSRecursiveLock()
    private var library: MoveLibrary
    /// Also decides how much a check looks up before it saves, so that some end between two steps.
    private let batchSize: Int
    private var random: SplitMix64
    /// Decides which photos are replaced while they are checked. With numbers of
    /// its own, this leaves the other steps of a seed as they are.
    private var replacementRandom: SplitMix64
    /// The same for what the user does with keywords.
    private var keywordRandom: SplitMix64
    /// The same for undoing and redoing.
    private var undoRandom: SplitMix64
    /// The same for deleting keywords.
    private var deletionRandom: SplitMix64
    /// The same for `markMovedPhoto`.
    private var moveRandom: SplitMix64
    /// The same for twins.
    private var twinRandom: SplitMix64
    /// The same for ratings.
    private var ratingRandom: SplitMix64
    /// The same for checks that are interrupted.
    private var checkRandom: SplitMix64
    /// The same for folders that go and come back.
    private var returnRandom: SplitMix64
    /// The item that gets something right before the next match (`goAndComeBack`).
    private var idToMarkAtMatch: Int64?
    /// The same for checks of chosen folders.
    private var folderRandom: SplitMix64
    /// The same for folders that are renamed or moved.
    private var levelRandom: SplitMix64
    /// The same for the times of folders.
    private var timeRandom: SplitMix64
    /// The same for copies that wait to be compared, and a change that comes once this many more folders were
    /// asked for their times or listed. The count begins after `folder` was asked, or at once without one.
    private var copyRandom: SplitMix64
    private var changeAfterAsking: (folder: String?, count: Int, action: () -> Void)?
    /// The same for a folder that alone is still in the Mac's cache then.
    private var cacheRandom: SplitMix64
    /// The same for a place about which the Mac still gives the answer from before a change.
    private var lookupRandom: SplitMix64
    /// The same for a place that the NAS refuses to look up right then.
    private var refusalRandom: SplitMix64
    /// The same for originals that have a label, rating or keywords themselves.
    private var originalRandom: SplitMix64
    /// The same for the read right after a label whose first save the catalog refuses.
    private var saveRandom: SplitMix64
    /// The same for what happens while a deleted folder goes missing in steps.
    private var missingRandom: SplitMix64
    /// How often something ended between two of these steps.
    private(set) var endingsWhileMissing = 0
    /// The same for folders that can't be read.
    private var unreadRandom: SplitMix64
    /// The same for a folder that is renamed while another one can't be read.
    private var renameRandom: SplitMix64
    /// The same for a folder that the user expands in the tree while folders in it are compared, and whether one is
    /// being listed for that right now.
    private var treeRandom: SplitMix64
    private var isExpanding = false
    /// The folder or photo that the Mac still takes for gone.
    private var placeTakenForGone: String?
    /// For how long the Mac gives the old answer about a place, in milliseconds.
    private var oldLookupLength: Int64 = 0
    /// What is back, but can't be opened yet.
    private var placeNotOpened: String?
    /// The folder that the NAS refuses to list.
    private var folderNotListed: String?
    /// Whether the NAS says them.
    private let tellsFolderTimes: Bool
    /// Whether their times and listings come late from the Mac's cache.
    private let cachesFolders: Bool
    /// The places of the folders whose times were ever wrong.
    private var foldersWithWrongTimes: Set<String> = []
    /// The item that got a label, rating or keyword last.
    private var markedID: Int64?
    /// How many photos got a fingerprint right after they got a label, rating or keyword.
    private(set) var earlyFingerprints = 0
    /// Items that took the photo in their place right after a label, although the catalog refused that at first.
    private(set) var takenAfterRefusal = 0
    // The share ignores case, so all paths here are lowercase. `spellings` has the
    // last part of each folder and file as the NAS spells it.
    private var files: [String: File] = [:]
    /// The folders that get photos, at first one at each of three levels. An index job reads those inside
    /// another one before the next one.
    private var folders = ["library/a/x/day", "library/a/x", "library/b"]
    /// Those that only have other folders inside.
    private var outerFolders = ["library/a"]
    private var spellings: [String: String] = [:]
    // Smaller numbers would give a file the size of another one in the library.
    private var nextContent: Int64 = 17
    private var nextTime: Int64 = 100
    /// Every version of a file that was ever written, by its time.
    private var versions: [Int64: [File]] = [:]
    /// The file that was at each path before the current one.
    private var previousFile: [String: File] = [:]
    /// Files that are still being copied, and what they will be.
    private var copying: [String: File] = [:]

    /// Whether the test expects something else than at the last look. Setting any of the
    /// properties below that says what it expects sets this too, so none can be forgotten.
    private var expectsChange = true
    /// How many rows had been written to the catalog at the last look.
    private var writesSeen = 0
    /// The items at the last look.
    private var known: [Int64: MediaItem] = [:] { didSet { expectsChange = true } }
    /// The same with what they were decoded from (`readItems`).
    private var decodedItems: [Int64: DecodedItem] = [:]
    /// The photo of each item with a fingerprint, as this test served it when the item's file was read
    /// (`followReads`), and the same at the look before.
    private var photos: [Int64: Int64] = [:]
    private var photosBefore: [Int64: Int64] = [:]
    /// Every photo that chidori has read, and the photos that were counted in the places of items (`countUnnoticed`).
    private var everKnown: Set<Int64> = []
    private var countedPhotos: [Int64: Int64] = [:]
    /// The IDs of each item's keywords at the last look.
    private var knownKeywords: [Int64: Set<Int64>] = [:] { didSet { expectsChange = true } }
    /// The keywords that there must be, by ID, and the newest ID.
    private var keywords: [Int64: Keyword] = [:] { didSet { expectsChange = true } }
    private var newestKeywordID: Int64 = 0
    /// The items as the window shows them, which may be out of date.
    private var window: [Int64: MediaItem] = [:]
    /// What the user wants, and how many items may have it: one for each time the
    /// user set it, fewer once two items turned out to be the same photo.
    private var wishes: [Wish: Int] = [:] { didSet { expectsChange = true } }

    /// What the app remembers for undo, and what it has to remember. All steps are kept,
    /// because the limit has a test of its own.
    private var history = UndoHistory(maxSteps: .max, maxPhotos: .max)
    private var events: [Int64: [Event]] = [:] { didSet { expectsChange = true } }
    private var stepCount = 0
    private var undoSteps: [Step] = []
    private var redoSteps: [Step] = []
    private var pending: [Int64: Pending] = [:] { didSet { expectsChange = true } }
    /// The items that got something when their photos had no twin and that weren't read since,
    /// with the number of the first change (`followUnread`).
    private var unread: [Int64: Int] = [:]
    /// The photos that `Pending.key` turned out to stand for.
    private var settled: [Int64: Int64] = [:]
    private var pendingCount: Int64 = 0
    /// The step of the last change of each item.
    private var lastSteps: [Int64: Int] = [:]
    /// The photos that were read for a fingerprint since the running action began, by path.
    private var reads: [String: [Int64]] = [:]
    /// The same since the file came to its place, also by earlier parts of an interrupted check (`followNewNames`).
    /// What was read there before says nothing about it.
    private var allReads: [String: Set<Int64>] = [:]
    /// How many times a file was put in a place or removed from it.
    private var fileChanges: [String: Int] = [:]
    /// `fileChanges` and the user's last step when the running action began.
    private var changesAtActionStart: [String: Int] = [:]
    private var stepAtActionStart = 0

    /// The check of all folders, or what is left of it.
    private var check: ScheduledRescan?
    /// The newest check of chosen folders.
    private var folderCheck: ScheduledRescan?
    /// When the check of all folders began that hasn't finished yet. chidori knows that also
    /// after quitting. Nil if the last one has finished, and no other one is due.
    private var checkStart: Int64?
    /// What is known about the check that the last outage ended.
    private var lostCheck: ScheduledRescan?
    /// Whether the check that goes on leaves out no folder because of `checkStart`.
    private var looksEverywhere = true
    /// `fileChanges` when that check began, or when chidori was opened since.
    private var changesAtCheckStart: [String: Int] = [:]
    /// The files that couldn't be looked up since then.
    private var unknownPaths: Set<String> = []
    /// The time of the last check that had read everything, and the items missing then. Nobody
    /// looks for them anymore.
    private var lastCompleteCheck: Int64?
    private var givenUpItems: Set<Int64> = []
    /// What ended the last action before it was done.
    private var lastEnding: Ending?
    /// Whether the last action ended by itself, also if a file couldn't be looked up.
    private var isOver = false
    /// The action that runs, for ending it.
    private var runningAction: Task<Void, any Error>?
    /// How many times the running action calls back before it is interrupted.
    private var callsUntilEnding = 0
    private var listingsUntilEnding = 0

    private(set) var steps: [String] = []
    private(set) var problem: String?
    /// How many labels, ratings and keywords followed a photo in checks of chosen folders.
    private(set) var folderCheckMoves = 0
    /// How many labels followed a moved photo, and how many went missing with one
    /// that another file replaced.
    private(set) var moves = 0
    private(set) var departures = 0
    /// How many labels were refused because the window was out of date.
    private(set) var refusals = 0
    /// The same for keywords.
    private(set) var keywordMoves = 0
    private(set) var keywordDepartures = 0
    private(set) var keywordRefusals = 0
    /// The same for ratings, and how many files got none because they couldn't be decoded.
    private(set) var ratingMoves = 0
    private(set) var ratingDepartures = 0
    private(set) var ratingRefusals = 0
    private(set) var filesNotRated = 0
    /// How many of these moves and departures were of photos with nothing but a rating. Only
    /// they show that a rating is protected by itself.
    private(set) var onlyRatedMoves = 0
    private(set) var onlyRatedDepartures = 0
    /// How many of all these were rejected.
    private(set) var rejectedMoves = 0
    private(set) var rejectedDepartures = 0
    /// How many matches were refused only because of two ratings.
    private(set) var ratingConflicts = 0
    /// Files that got no keyword because they couldn't be decoded.
    private(set) var filesLeftOut = 0
    /// How many items got keywords from a new item that a match removed, although
    /// they had some already.
    private(set) var combinations = 0
    /// How many matches the catalog refused, nearly always because of two labels or ratings.
    var refusedMatches: Int { refusedMatchesBefore + library.catalog.writer.refusedMatches }
    /// Those before chidori was opened last.
    private var refusedMatchesBefore = 0
    /// How many photos were replaced by one of the same size while a rescan was
    /// about to read them, or was reading them.
    private(set) var replacements = 0
    /// How many photos got back what they had, by undo and by redo, how many of them
    /// were missing or in another place by then, and how many were left out.
    private(set) var undonePhotos = 0
    private(set) var redonePhotos = 0
    private(set) var undoneElsewhere = 0
    private(set) var leftOutPhotos = 0
    /// The same for undone, redone and kept ratings alone.
    private(set) var undoneRatings = 0
    private(set) var redoneRatings = 0
    /// How many of these kept something that the user gave to another item, which a
    /// match has removed since.
    private(set) var keptFromMatches = 0
    private(set) var keptRatings = 0
    /// How many new keywords an undo deleted, and how many it kept for other photos.
    private(set) var undoneKeywords = 0
    private(set) var keptKeywords = 0
    /// How many photos lost a keyword because it was deleted, how many got it back, and
    /// how many deleted keywords came back with a number, because their name was taken.
    private(set) var deletedLinks = 0
    private(set) var restoredLinks = 0
    private(set) var numberedKeywords = 0
    /// How many times a folder was renamed or moved, and the same for each level that it was on.
    private(set) var folderChanges = 0
    private(set) var folderChangesByLevel: [String: Int] = [:]
    /// How many of them had other folders inside, and how many photos with a label, rating or keywords
    /// were in those.
    private(set) var outerFolderChanges = 0
    private(set) var markedInInnerFolders = 0
    /// How many folders chidori gave their new names, and how many of them had photos with a label, rating or
    /// keywords.
    private(set) var recognizedRenames = 0
    private(set) var renamesBesideUnreadFolders = 0
    private(set) var recognizedRenamesWithMarks = 0
    /// How many folders the tree listed while folders in them were compared.
    private(set) var expansionsWhileComparing = 0
    /// How many photos moved into or out of a folder right before that was renamed or moved.
    private(set) var movesWithFolders = 0
    /// How many files a twin replaced, and how many of them had a label, rating or keywords.
    private(set) var twinChanges = 0
    private(set) var markedTwinChanges = 0
    /// How many photos with a label, rating or keywords and with twins were compared with the
    /// files in their places after a check.
    private(set) var twinsInPlace = 0
    /// How many checks went on after making way, after an outage and after quitting.
    private(set) var checksGoneOn: [String: Int] = [:]
    /// How many photos in places of twins were compared with what the catalog says, because a
    /// photo with a label, rating or keywords was missing.
    private(set) var twinsOfMissingPhotos = 0
    /// How many photos with a label, rating or keywords had a copy when they came back with their
    /// folder or alone, before anything looked there.
    private(set) var copiedAfterReturn = 0
    /// How many of these were in their old place with what the user gave them after the next check.
    private(set) var keptAfterReturn = 0
    /// How many of them were in the place of a twin by then.
    private(set) var swappedWhileAway = 0
    /// How many photos got their first label, rating or keyword right before a match, while they
    /// were back and nothing had looked there.
    private(set) var markedAtMatch = 0
    /// How many missing photos with a label, rating or keywords came back to their old places, where one
    /// with the same size and time could have been.
    private(set) var returned = 0
    /// How many folders a check asked for their times and didn't list, and how many changes happened right
    /// before or after a folder was asked or listed.
    private(set) var foldersLeftOut = 0
    private(set) var changesWhileListing = 0
    /// How many folders a check asked once more before a label, rating or keyword moved, because it hadn't
    /// looked up photos in them.
    private(set) var foldersAskedAgain = 0
    /// How many of those said another time than before, so that photos in them were looked up after all, before
    /// anything moved.
    private(set) var foldersLookedUpAfterAll = 0
    /// How many folders were asked again while the Mac's cache still had their old time, as after a question
    /// right before the change, or would have been without a wait. Other folders said their new times already.
    private(set) var cachedFoldersAskedAgain = 0
    /// How many photos with a label, rating or keywords, or their folders, were back while the Mac still said
    /// that they were gone.
    private(set) var oldLookups = 0
    /// How many photos with a label, rating or keywords were in a folder that was away without any check noticing
    /// it, and that the Mac still took for gone when a copy of the photo appeared.
    private(set) var unnoticedReturns = 0
    /// How many photos with a label, rating or keywords were back while the Mac still said the size of another
    /// photo that had been in their place.
    private(set) var oldSizes = 0
    /// How many of those couldn't be opened, so that looking them up was all that a check could do.
    private(set) var oldSizesNotOpened = 0
    /// How many labeled photos took the place of another one while a copy of them appeared elsewhere, and were
    /// in neither place after the check.
    private(set) var undecidedMoves = 0
    /// How many of them took the place of a photo that had a label, rating or keywords itself.
    private(set) var undecidedMovesOverMarkedPhotos = 0
    /// How many of the undecided ones the check couldn't find in the place of the other one, because the NAS
    /// refused to look that up.
    private(set) var undecidedMovesToUnknownPlaces = 0
    /// For how many of those the next check found the photo there, and the label still stayed.
    private(set) var undecidedMovesFoundLater = 0
    /// How many labeled photos were moved to a folder that couldn't be read while a copy of them appeared elsewhere,
    /// and were in neither place after a check.
    private(set) var undecidedMovesToUnreadFolders = 0
    /// For how many of those that was still so after another check that didn't try the folder either.
    private(set) var undecidedAfterSecondLook = 0
    /// How many were in the place of the copy after a check of all folders that couldn't read the folder either.
    private(set) var movesDespiteUnreadFolders = 0
    /// How many photos with a label, rating or keywords were deleted or overwritten after their folder was asked,
    /// and followed to a copy that no check had compared yet.
    private(set) var followedToCopies = 0
    /// How many lookups there had been at each match and after each listing.
    private var lookupCounts: [Int] = []
    /// How many folders kept their old time after a change, or got one in the future.
    private(set) var wrongFolderTimes = 0
    /// How many items took the photo that was in their place, when that was read.
    private(set) var takenPhotos = 0
    /// How many labels, ratings and keywords ended on another photo than the user saw.
    private(set) var accepted: [AcceptedTwinCase: [MarkKind: Int]] = [:]
    private(set) var limits: [Limit: [MarkKind: Int]] = [:]

    init(seed: UInt64) throws {
        random = SplitMix64(seed: seed)
        replacementRandom = SplitMix64(seed: ~seed)
        keywordRandom = SplitMix64(seed: seed &+ 1_000_000)
        undoRandom = SplitMix64(seed: seed &+ 2_000_000)
        deletionRandom = SplitMix64(seed: seed &+ 3_000_000)
        moveRandom = SplitMix64(seed: seed &+ 4_000_000)
        twinRandom = SplitMix64(seed: seed &+ 5_000_000)
        ratingRandom = SplitMix64(seed: seed &+ 6_000_000)
        checkRandom = SplitMix64(seed: seed &+ 7_000_000)
        returnRandom = SplitMix64(seed: seed &+ 8_000_000)
        folderRandom = SplitMix64(seed: seed &+ 9_000_000)
        levelRandom = SplitMix64(seed: seed &+ 11_000_000)
        // One read at a time, or chance decides what happens during which read. Then a failure couldn't be
        // repeated, and `reads` could note a photo that was put there right after the read.
        // `readingSeveralPhotosAtOnceHasTheResultOfOneAfterTheOther` compares 8 at once with this.
        batchSize = [200, 1, 2, 3][Int(seed % 4)]
        timeRandom = SplitMix64(seed: seed &+ 12_000_000)
        copyRandom = SplitMix64(seed: seed &+ 13_000_000)
        cacheRandom = SplitMix64(seed: seed &+ 14_000_000)
        lookupRandom = SplitMix64(seed: seed &+ 15_000_000)
        refusalRandom = SplitMix64(seed: seed &+ 16_000_000)
        originalRandom = SplitMix64(seed: seed &+ 18_000_000)
        saveRandom = SplitMix64(seed: seed &+ 17_000_000)
        missingRandom = SplitMix64(seed: seed &+ 19_000_000)
        unreadRandom = SplitMix64(seed: seed &+ 20_000_000)
        renameRandom = SplitMix64(seed: seed &+ 21_000_000)
        treeRandom = SplitMix64(seed: seed &+ 22_000_000)
        tellsFolderTimes = seed / 4 % 4 != 0
        // Not in all of them, because a folder that goes and comes back meanwhile is never noticed. Then
        // many of the cases that this test is about wouldn't happen.
        cachesFolders = seed / 4 % 8 == 1
        // Long after the times of all photos, so that none looks as if it was still being written.
        let clock = tellsFolderTimes ? FakeClock(1_800_000_000_000) : FakeClock()
        library = try MoveLibrary(clock: clock, batchSize: batchSize, reader: NASReader(maxReads: 1))
        for folder in allFolders { library.nas.addFolders(spelled(folder)) }
        if tellsFolderTimes {
            library.nas.tellFolderTimes(by: clock)
            library.nas.cacheFolders(cachesFolders)
        }
    }

    func run(stepCount: Int) async throws {
        for _ in 0..<3 { addPhoto() }
        try await index(interrupted: false)
        try await rescan(limit: 50_000, interrupted: false)
        for _ in 0..<stepCount where problem == nil {
            // From now on, a check is due. What an index job looks at until it starts is done.
            if check == nil, checkStart == nil, Int.random(in: 0..<20, using: &checkRandom) == 0 {
                checkStart = library.clock.nowMilliseconds()
            }
            letTimePass()
            try await step()
            look()
            if Int.random(in: 0..<8, using: &checkRandom) == 0 { try await checkInParts() }
            if Int.random(in: 0..<6, using: &folderRandom) == 0 { try await checkFolders() }
            if Int.random(in: 0..<3, using: &keywordRandom) == 0 { changeKeyword() }
            if Int.random(in: 0..<3, using: &ratingRandom) == 0 { rate() }
            if Int.random(in: 0..<2, using: &keywordRandom) == 0 { markFoundPhoto() }
            if Int.random(in: 0..<25, using: &deletionRandom) == 0 { deleteKeyword() }
            if Int.random(in: 0..<30, using: &moveRandom) == 0 { try await markMovedPhoto() }
            if Int.random(in: 0..<20, using: &twinRandom) == 0 { try await addTwins() }
            if Int.random(in: 0..<4, using: &twinRandom) == 0 { changePlacesOfTwins() }
            if Int.random(in: 0..<4, using: &twinRandom) == 0 { try await markTwin() }
            if Int.random(in: 0..<20, using: &twinRandom) == 0 { try await undoAcrossASwap() }
            if Int.random(in: 0..<20, using: &returnRandom) == 0 { try await goAndComeBack() }
            if Int.random(in: 0..<25, using: &levelRandom) == 0 { changeFolder() }
            if Int.random(in: 0..<20, using: &copyRandom) == 0 { try await changeBesideWaitingCopies() }
            if Int.random(in: 0..<25, using: &originalRandom) == 0 { try await loseOriginalOfCopy() }
            if Int.random(in: 0..<20, using: &unreadRandom) == 0 { try await moveToUnreadFolder() }
            if Int.random(in: 0..<6, using: &undoRandom) == 0 { undoAndRedo() }
            if Int.random(in: 0..<25, using: &undoRandom) == 0 { try quit() }
            if Int.random(in: 0..<3, using: &random) == 0 { window = known }
        }
        look()
        // Before the rest is settled, because these checks still read what is due.
        if tellsFolderTimes, problem == nil { try await expectNothingLeft() }
        for id in pending.keys.sorted() where problem == nil { settle(id, .notRead) }
        look()
    }

    // MARK: - The times of folders

    /// Sometimes a moment, sometimes until the Mac's cache is up to date, a folder's time is old enough to be
    /// kept, or the next check is due.
    private func letTimePass() {
        library.clock.advance(by: 1)
        guard tellsFolderTimes else { return }
        let second: Int64 = 1_000
        library.clock.advance(by: [0, second, 20 * second, 60 * second, 400 * second, 20_000 * second]
            .randomElement(using: &timeRandom)!)
        let folder = spelled(allFolders.randomElement(using: &timeRandom)!)
        switch Int.random(in: 0..<24, using: &timeRandom) {
        case 0:
            // Another program copies the time of a folder, or a clock was wrong.
            library.nas.setFolderTime(library.clock.nowMilliseconds() + 100_000 * second, of: folder)
            foldersWithWrongTimes.insert(folder.lowercased())
            wrongFolderTimes += 1
        case 1...2:
            // It keeps its old time, whatever changes, until this step comes again.
            guard let time = library.nas.folderTime(folder) else { break }
            library.nas.forgetRememberedFolderTimes()
            library.nas.rememberFolderTime(time, of: folder)
            foldersWithWrongTimes.insert(folder.lowercased())
            wrongFolderTimes += 1
        case 3:
            library.nas.failFolderTime(of: folder, [.notFound, .permissionDenied].randomElement(using: &timeRandom)!)
        case 4...6:
            library.nas.failFolderTime(of: folder, nil)
        default:
            break
        }
    }

    /// Right after a folder was listed, or right before it says its time.
    private func changeWhileListed(asking name: String? = nil) {
        lock.withLock {
            // What was renamed until now was read before this change.
            look()
            if name == nil { lookupCounts.append(library.nas.lookups.count) }
            if let change = changeAfterAsking, let folder = change.folder {
                if name?.lowercased() == folder { changeAfterAsking?.folder = nil }
            } else if let change = changeAfterAsking {
                changeAfterAsking = change.count > 0 ? (nil, change.count - 1, change.action) : nil
                if change.count == 0 {
                    changesWhileListing += 1
                    change.action()
                }
            }
            guard tellsFolderTimes, Int.random(in: 0..<40, using: &timeRandom) == 0 else { return }
            changesWhileListing += 1
            if Bool.random(using: &timeRandom) { transfer(isCopy: false) } else { swapNames() }
        }
    }

    /// A photo and a copy of it wait to be compared, because nobody has read a third one of their size, as after
    /// a first index. Their folder is unchanged, so a check doesn't look them up. While it asks the folders for
    /// their times, or a bit later, one of these photos moves, or a labeled one takes its place. That overwrites
    /// it, which its folder's time doesn't show, or replaces it as Finder does, by deleting it first. Steps in
    /// random order rarely do that.
    ///
    /// Sometimes the photo has a label, rating or keywords itself, and sometimes there is no third one, so the copy
    /// can be compared.
    ///
    /// Sometimes the Mac's cache keeps the old time of only this folder, because it was asked before the change.
    private func changeBesideWaitingCopies() async throws {
        guard tellsFolderTimes, check == nil else { return }
        let time = newTime()
        // Only if the change comes between both questions does the folder say another time to the second one.
        // A check asks outer folders first, so one of those leaves others in which it then finds the new photo.
        let isBetween = Bool.random(using: &copyRandom)
        let mayBeMarked = Int.random(in: 0..<3, using: &originalRandom) > 0
        let waits = Int.random(in: 0..<3, using: &originalRandom) > 0
        look()
        let found = known.values.filter {
            !$0.isMissing && (mayBeMarked || !isMarked($0)) && !isTwin($0) && $0.contentFingerprint != nil
                && folders.contains(folder(of: place($0))) && isSame(files[place($0)], version(of: $0))
        }.sorted { $0.id < $1.id }.shuffled(using: &copyRandom)
        func depth(_ item: MediaItem) -> Int { place(item).count { $0 == "/" } }
        let chosen = isBetween ? found.min { depth($0) < depth($1) } : found.first
        guard problem == nil, let found = chosen, let file = files[place(found)] else { return }
        let original = place(found)
        let home = folder(of: original)
        let (copy, unread) = ("\(home)/copy\(time).jpg", "\(home)/unread\(time).jpg")
        steps.append("copies of \(original) \(waits ? "wait" : "are new")")
        if isBetween {
            // With a wrong time, or none, a folder can't say another one later.
            library.nas.forgetRememberedFolderTimes()
            for folder in allFolders { library.nas.failFolderTime(of: spelled(folder), nil) }
        }
        put(file, copy)
        if waits { put(File(content: file.content / 16 * 16 + (file.content + 1) % 16, time: time), unread) }
        // The first one finds them, and the second one stores the time of their folder.
        for _ in 0..<2 {
            try await rescan(limit: 50_000, interrupted: false)
            library.clock.advance(by: 400 * 1_000)
        }
        look()
        func id(_ path: String) -> Int64? {
            known.values.first { !$0.isMissing && !isMarked($0) && place($0) == path && $0.contentFingerprint != nil }?.id
        }
        // Another photo can have taken the place of one of them meanwhile (`replaceWhileChecked`).
        guard problem == nil, check == nil, isSame(files[original], file), isSame(files[copy], file),
              let copyID = id(copy) else { return }
        let unreadID = id(unread)
        guard !waits || unreadID != nil else { return }
        try await library.catalog.database.dbQueue.write { db in
            try db.execute(sql: "UPDATE media_items SET is_provisional = 1 WHERE id IN (?, ?)", arguments: [copyID, unreadID])
            try db.execute(sql: "UPDATE media_items SET quick_hash = NULL WHERE id = ?", arguments: [unreadID])
        }
        look()
        let isOriginalMarked = known.values.contains { !$0.isMissing && isMarked($0) && place($0) == original }
        let marked = someMarkedFile(notIn: home)
        let kind = isBetween ? 3 : Int.random(in: 0..<5, using: &copyRandom)
        let count = isBetween ? 0 : Int.random(in: 0...allFolders.count + 2, using: &copyRandom)
        let asked = library.nas.foldersAsked.count
        let isCached = isBetween && Bool.random(using: &cacheRandom)
        let markedItem = known.values.first { !$0.isMissing && place($0) == marked && isSame(files[place($0)], version(of: $0)) }
        let isRefused = isBetween && Int.random(in: 0..<3, using: &refusalRandom) == 0
        // Such a place holds up a label only in one check.
        let wasUnknown = unknownPaths.contains(original)
        var lookupsBefore = 0
        var newPlaces: [String] = []
        var isCopyFoundInTime = false
        changeAfterAsking = (isBetween ? home : nil, count, { [self] in
            guard let old = files[original] else { return }
            // Then the check finds the new photo right away, where it can.
            let done = isBetween ? Set(library.nas.foldersAsked[asked...].map { $0.lowercased() }) : []
            let others = folders.filter { $0 != home }.sorted()
            let elsewhere = (others.filter { !done.contains($0) }.randomElement(using: &copyRandom)
                ?? others.randomElement(using: &copyRandom)).map { "\($0)/moved\(time).jpg" }
            if let marked, let labeled = files[marked], kind < 4 {
                steps.append("  \(marked) takes the place of \(original), kind \(kind)\(isCached ? ", cached" : "")")
                if isCached { library.nas.cacheFolderTime(of: spelled(home)) }
                if isBetween, let elsewhere {
                    newPlaces = [original, elsewhere]
                    isCopyFoundInTime = !done.contains(folder(of: elsewhere))
                }
                delete(marked)
                if kind == 1 || kind == 3 { delete(original) }
                put(labeled, original)
                if kind == 0 { put(old, marked) }
                if kind > 1, let elsewhere { put(labeled, elsewhere) }
                if isRefused {
                    steps.append("  no lookup of \(original)")
                    unknownPaths.insert(original)
                    library.nas.failLookup(of: spelled(original), .permissionDenied)
                    lookupsBefore = library.nas.lookups.count
                }
            } else if let elsewhere {
                steps.append("  \(original) moves to \(elsewhere)")
                delete(original)
                put(old, elsewhere)
            }
        })
        defer { changeAfterAsking = nil }
        try await rescan(limit: 50_000, interrupted: !isBetween && Int.random(in: 0..<4, using: &copyRandom) == 0)
        library.nas.failLookup(of: spelled(original), nil)
        guard !newPlaces.isEmpty else { return }
        let isAskedAgain = library.nas.foldersAsked[asked...].count { $0.lowercased() == home } > 1
        // If the copy could be compared, the check had to look up a marked original without that. The other copy must
        // be in a folder that wasn't asked before, or the label can move before it is found (decision 0017).
        if isAskedAgain || (!waits && isOriginalMarked && isCopyFoundInTime) {
            if isAskedAgain, isCached { cachedFoldersAskedAgain += 1 }
            // So a label was about to move, and the check had to find the photo in the place of the original
            // before. If the NAS refused to look that up, the label waits for the next check.
            // One that ended with an error may have compared nothing, so it shows nothing.
            if !wasUnknown, expectUndecided(markedItem, among: newPlaces), check == nil {
                undecidedMoves += 1
                if isOriginalMarked { undecidedMovesOverMarkedPhotos += 1 }
                if isRefused, library.nas.lookups[lookupsBefore...].contains(where: { $0.lowercased() == original }) {
                    undecidedMovesToUnknownPlaces += 1
                    library.clock.advance(by: 10_000)
                    try await rescan(limit: 50_000, interrupted: false)
                    // A second refusal, by chance, would let the label go to the copy.
                    if check == nil, !unknownPaths.contains(original),
                       expectUndecided(markedItem, among: newPlaces) {
                        undecidedMovesFoundLater += 1
                    }
                }
            }
        }
        // Or the next steps would find other folders in the cache than those of `cachesFolders`.
        if isCached { library.clock.advance(by: 10_000) }
    }

    /// A photo with a label, rating or keywords has a copy that no check has compared yet, and both folders are
    /// unchanged. Right after its folder was asked, it is deleted, or another photo with the same size and time
    /// is saved in its place, which the folder doesn't show. Nothing with this content is about to move. The
    /// check has to find that out before it takes the copy for an ordinary photo, or no later one would let the
    /// label follow.
    private func loseOriginalOfCopy() async throws {
        guard tellsFolderTimes, check == nil else { return }
        look()
        let marked = known.values.filter { item in
            // One whose file is still to be read after its first label takes whatever photo is there then.
            isMarked(item) && !item.isMissing && !isTwin(item) && item.contentFingerprint != nil
                && unread[item.id] == nil && pending[item.id] == nil
                && isSame(files[place(item)], version(of: item))
                && files.values.count { $0.time == item.modifiedAt / 1_000 } == 1
        }.sorted { $0.id < $1.id }.randomElement(using: &originalRandom)
        guard problem == nil, let marked, let file = files[place(marked)] else { return }
        let (original, home) = (place(marked), folder(of: place(marked)))
        let copy = "\(folders.sorted().randomElement(using: &originalRandom)!)/copy\(newTime()).jpg"
        let mayOverwrite = Bool.random(using: &originalRandom)
        steps.append("\(copy) is a new copy of \(original)")
        library.nas.forgetRememberedFolderTimes()
        for folder in allFolders { library.nas.failFolderTime(of: spelled(folder), nil) }
        put(file, copy)
        // The first one finds it, and the second one stores the time of its folder.
        for _ in 0..<2 {
            try await rescan(limit: 50_000, interrupted: false)
            library.clock.advance(by: 400 * 1_000)
        }
        look()
        /// The copy, if it is still an ordinary photo that nobody gave anything to.
        func foundCopy() -> MediaItem? {
            known.values.first {
                !$0.isMissing && !isMarked($0) && place($0) == copy
                    && $0.contentFingerprint == marked.contentFingerprint
            }
        }
        guard problem == nil, check == nil, isSame(files[original], file), isSame(files[copy], file),
              known[marked.id].map({ !$0.isMissing && place($0) == original }) == true,
              let copyID = foundCopy()?.id else { return }
        try await library.catalog.database.dbQueue.write { db in
            try db.execute(sql: "UPDATE media_items SET is_provisional = 1 WHERE id = ?", arguments: [copyID])
        }
        // While the size waits, nothing is read, and nobody has to notice another photo in the same place.
        let sizeWaits = known.values.contains {
            $0.isProvisional && !$0.isMissing && $0.contentFingerprint == nil && $0.fileSize == marked.fileSize
        }
        let isOverwritten = mayOverwrite && !sizeWaits
        let lookupsBefore = library.nas.lookups.count
        var isInTime = false
        changeAfterAsking = (home, 0, { [self] in
            guard isSame(files[original], file) else { return }
            // Otherwise it happens too late: a check looks only once.
            isInTime = !library.nas.lookups[lookupsBefore...].contains { $0.lowercased() == original }
            // The other photo is a new one, or the test would count twice what the user gave to that number.
            if isOverwritten, nextContent / 16 == file.content / 16 {
                steps.append("  twin \(nextContent) of \(original) is saved in its place")
                put(File(content: nextContent, time: file.time), original)
                nextContent += 1
            } else {
                steps.append("  \(original) is deleted")
                delete(original)
            }
        })
        defer { changeAfterAsking = nil }
        let stepBefore = stepCount
        try await rescan(limit: 50_000, interrupted: false)
        look()
        // If the user gives the copy something meanwhile, the catalog can refuse the match. Then it counts as
        // compared, also once that is undone.
        guard lastSteps[copyID, default: 0] <= stepBefore else { return }
        guard isInTime, problem == nil, check == nil, !unknownPaths.contains(original), isSame(files[copy], file),
              let item = known[marked.id], isMarked(item), version(of: item)?.content == file.content,
              // Otherwise nobody can tell which of several is which.
              known.values.count(where: { $0.contentFingerprint == marked.contentFingerprint }) <= 2 else { return }
        if place(item) == copy, !item.isMissing {
            followedToCopies += 1
        } else if let ordinary = foundCopy(), !ordinary.isProvisional {
            problem = "item \(item.id) is still at \(original), but its photo is only at \(copy), an ordinary one now"
        }
    }

    /// The NAS refuses to list a folder, and chidori finds that out. Then a photo with a label, rating or keywords is
    /// moved there, and a copy of it appears elsewhere. Whatever looks at the copy first, and however often, the photo
    /// can be in that folder, until a check of all folders has tried it again. If that can read it, it can be either.
    /// Steps in random order rarely do that.
    private func moveToUnreadFolder() async throws {
        // An index job that isn't done would have to read the folder, and no check may.
        guard check == nil, try library.catalog.database.activeIndexJob() == nil else { return }
        look()
        let unread = folders.sorted().randomElement(using: &unreadRandom)!
        let marked = known.values.filter { item in
            isMarked(item) && !item.isMissing && !isTwin(item) && item.contentFingerprint != nil
                && folder(of: place(item)) != unread && isSame(files[place(item)], version(of: item))
        }.sorted { $0.id < $1.id }.randomElement(using: &unreadRandom)
        // Not one that has held up a label before and wasn't read since. That doesn't do it again.
        guard problem == nil, let marked, let file = files[place(marked)], file.isReadable,
              try library.catalog.database.folders().contains(where: {
                  $0.path.displayPath.lowercased() == unread && $0.indexState == .indexed
              }) else { return }
        let name = spelled(unread)
        steps.append("\(unread) can't be read")
        library.nas.failListing(of: name, .permissionDenied)
        folderNotListed = unread
        func canBeRead() {
            steps.append("  \(unread) can be read again")
            library.nas.failListing(of: name, nil)
            folderNotListed = nil
        }
        defer { canBeRead() }
        try await rescanFolder(.folderOpen, unread)
        let present = try library.catalog.database.folders().filter { !$0.isMissing }
        guard let other = folders.filter({ $0 != unread }).sorted().randomElement(using: &unreadRandom),
              let copyFolder = present.first(where: { $0.path.displayPath.lowercased() == other }),
              present.contains(where: { $0.path.displayPath.lowercased() == unread && $0.indexState == .stale }),
              problem == nil else { return }
        let time = newTime()
        let newPlaces = ["\(unread)/moved\(time).jpg", "\(other)/copy\(time).jpg"]
        // Otherwise it would still be in its old place. And one of the two names can be that of an earlier copy, which
        // chidori already knows. Then only one new photo appears, which is the moved one.
        guard newPlaces.allSatisfy({ new in files[new] == nil && !known.values.contains { place($0) == new } })
        else { return }
        steps.append("  \(place(marked)) moves to \(newPlaces[0]), and a copy of it appears at \(newPlaces[1])")
        delete(place(marked))
        for place in newPlaces { put(file, place) }
        // Sometimes a folder gets its new name meanwhile, without waiting for the one that can't be read.
        let others = allFolders.filter { folder in !([unread] + newPlaces).contains { isInside($0, folder) } }.sorted()
        if Int.random(in: 0..<3, using: &renameRandom) > 0, let renamed = others.randomElement(using: &renameRandom) {
            renamesBesideUnreadFolders += 1
            // A number of its own leaves the names and times of later steps as they are.
            relocate(renamed, to: "\(folder(of: renamed))/n\(renamesBesideUnreadFolders)")
        }
        // Or the Mac could still have the old listing of a folder.
        library.clock.advance(by: 60_000)
        /// A check of all folders can't read the folder either. Then the label can go to the copy, or it would wait
        /// for good. It doesn't always, such as if there are more copies.
        func expectDecided() async throws {
            try await rescan(limit: 50_000, interrupted: false)
            look()
            guard problem == nil, let item = known[marked.id], !item.isMissing, place(item) == newPlaces[1] else { return }
            movesDespiteUnreadFolders += 1
        }
        let way = Int.random(in: 0..<3, using: &unreadRandom)
        if Bool.random(using: &unreadRandom) {
            canBeRead()
        } else if way == 2 {
            return try await expectDecided()
        }
        /// Neither of the first two ways tries the folder that couldn't be read.
        func lookAtCopy(_ way: Int) async throws -> Bool {
            switch way {
            case 0:
                steps.append("  check \(other)")
                await watch(interrupted: false) { [library] in
                    var check = ScheduledRescan(ofFolders: [copyFolder.id])
                    try await library.indexer.rescanScheduledFolders(&check)
                }
            case 1:
                try await rescanFolder(.folderOpen, other)
                steps.append("  read what is left")
                await watch(interrupted: false) { [library] in try await library.indexer.fingerprintWhatIsLeft() }
            default:
                try await rescan(limit: 50_000, interrupted: false)
            }
            look()
            library.clock.advance(by: 60_000)
            return isOver && check == nil && expectUndecided(marked, among: newPlaces)
        }
        guard try await lookAtCopy(way) else { return }
        undecidedMovesToUnreadFolders += 1
        if way < 2, Bool.random(using: &unreadRandom) {
            guard try await lookAtCopy(Int.random(in: 0..<2, using: &unreadRandom)) else { return }
            undecidedAfterSecondLook += 1
        }
        if Int.random(in: 0..<3, using: &unreadRandom) == 0 { return try await expectDecided() }
        canBeRead()
        try await rescan(limit: 50_000, interrupted: false)
        look()
        guard check == nil else { return }
        _ = expectUndecided(marked, among: newPlaces)
    }

    /// A labeled photo is in both of these places now. If a check has found the last one, nobody can tell which of
    /// them is the one that was moved, so its label must be in neither. It hasn't if that folder still said its
    /// old time (`cachesFolders`). Returns whether the label had to stay with the missing photo, and did.
    private func expectUndecided(_ marked: MediaItem?, among newPlaces: [String]) -> Bool {
        let time = marked.map { $0.modifiedAt / 1_000 }
        guard problem == nil, let marked, let item = known[marked.id], isMarked(item),
              newPlaces.allSatisfy({ files[$0]?.time == time }),
              known.values.contains(where: {
                  !$0.isMissing && place($0) == newPlaces.last && $0.modifiedAt / 1_000 == time
              }) else { return false }
        if !item.isMissing, newPlaces.contains(place(item)) {
            problem = "item \(item.id) moved to \(place(item)), although it can be any of \(newPlaces)"
        }
        return item.isMissing
    }

    private func someMarkedFile(notIn folder: String) -> String? {
        known.values.filter { isMarked($0) && files[place($0)] != nil && self.folder(of: place($0)) != folder }
            .map(place).sorted().randomElement(using: &copyRandom)
    }

    /// A week later, checks have noticed everything, so one that lists all folders changes nothing. Nobody
    /// does anything meanwhile.
    private func expectNothingLeft() async throws {
        let nas = library.nas
        nas.forgetRememberedFolderTimes()
        for folder in allFolders { nas.failFolderTime(of: spelled(folder), nil) }
        nas.setAfterReading { [self] name in
            lock.withLock {
                if let file = files[name.lowercased()] { noteRead(file, at: name.lowercased()) }
            }
        }
        // As in `watch`: a match can remove an item that this very check has just changed.
        library.catalog.writer.setBeforeMatch { [self] in look() }
        nas.setBeforeMetadata { [self] _ in look() }
        nas.setBeforeHash { [self] _ in look() }
        defer {
            nas.setAfterReading(nil)
            library.catalog.writer.setBeforeMatch(nil)
            nas.setBeforeMetadata(nil)
            nas.setBeforeHash(nil)
        }
        /// Returns whether it got through.
        func check(isDaily: Bool) async throws -> Bool {
            reads = [:]
            for attempt in 1...100 {
                do {
                    var check = ScheduledRescan(isDaily: isDaily)
                    try await library.indexer.rescanScheduledFolders(&check)
                    var reading = ScheduledRescan(readingWhatIsLeftAfter: check)
                    try await library.indexer.rescanScheduledFolders(&reading)
                    break
                } catch IndexingError.volumeDisconnected {
                    // With so few files, some that were moved can look like an outage, because it tries only three
                    // of those that it knows. chidori tries again soon. But without any that is still there, that
                    // is all it can say.
                    look()
                    let isAnyThere = try library.allItems().contains {
                        !$0.isMissing && library.nas.content($0.path.displayPath) != nil
                    }
                    guard isAnyThere else { return false }
                    if attempt == 100 {
                        problem = "a hundred checks in a row took something for an outage"
                        return false
                    }
                }
            }
            look()
            return true
        }
        /// Everything but what the user added, which `look` compares.
        func places() -> [String] {
            known.values.sorted { $0.id < $1.id }.map {
                "\($0.id) \(place($0)) \($0.fileSize) \($0.modifiedAt) \($0.isMissing)"
            }
        }
        steps.append("a week of checks")
        // They stay, so that a check always finds a file that shows that the NAS answers.
        for size: Int64 in 100_001...100_020 { nas.addFile("Library/Other/\(size).jpg", size: size) }
        library.clock.advance(by: 60_000)
        let other = try #require(try library.catalog.database.folders().first { $0.path.displayPath == "Library/Other" })
        // It isn't opened if it waits for an index job. Then the checks find these files.
        _ = try? await library.indexer.rescanFolder(other.id, policy: .folderOpen)
        for day in 0..<7 {
            library.clock.advance(by: 24 * 60 * 60 * 1_000)
            guard try await check(isDaily: day == 6) else { return }
        }
        guard problem == nil else { return }
        let before = places()
        let marked = known.values.filter { isMarked($0) && $0.contentFingerprint != nil && hasTwin($0) }.map(\.id)
        // Without times, it lists every folder.
        nas.tellFolderTimes(by: nil)
        steps.append("a check that lists every folder")
        guard try await check(isDaily: true), problem == nil else { return }
        let after = places()
        if before != after {
            problem = "a week of checks left something: \(after.filter { !before.contains($0) }), "
                + "before \(before.filter { !after.contains($0) })"
        }
        // No check looks at a folder that waits for an index job, which nobody goes on with here.
        guard try library.catalog.database.activeIndexJob() == nil else { return }
        expectInPlace(Set(marked), stepBefore: stepCount)
    }

    private func step() async throws {
        switch Int.random(in: 0..<42, using: &random) {
        case 0: addPhoto()
        case 1...4: transfer(isCopy: false)
        case 5...8: transfer(isCopy: false, refill: true)
        case 9: transfer(isCopy: true)
        case 10: edit()
        case 11: startCopying()
        case 12: finishCopying()
        case 13: remove()
        case 14: changeFolder()
        case 15...17:
            label()
            if Int.random(in: 0..<4, using: &random) > 0 { try await readFingerprintOfMarkedItem() }
        case 18: try await rescanFolder(.folderOpen)
        case 19: try await rescanFolder(.scheduled)
        case 20...24: try await rescan(limit: 50_000, interrupted: false)
        case 25: try await rescan(limit: Int.random(in: 1...3, using: &random), interrupted: false)
        case 26, 39: try await rescan(limit: 50_000, interrupted: true)
        case 27...28: try await index(interrupted: false)
        case 29...31: try await bringBack()
        case 32...34: transfer(isCopy: false, refill: true)
        case 35: try await index(interrupted: true)
        case 36...38: respell()
        case 40: touch()
        default: swapNames()
        }
    }

    // MARK: - Files

    private func newPhoto() -> File {
        defer { nextContent += 1 }
        // Cameras repeat dates after a reset, and copies made by an app have none.
        let date = [nextContent, 1, nil].randomElement(using: &random)!
        return File(content: nextContent, time: newTime(), captureDate: date)
    }

    private func newTime() -> Int64 {
        defer { nextTime += 1 }
        return nextTime
    }

    private func somePath() -> String {
        let name = ["img_0001.jpg", "img_0002.jpg"].randomElement(using: &random)!
        return folders.randomElement(using: &random)! + "/" + name
    }

    private func someFile() -> String? {
        files.keys.sorted().randomElement(using: &random)
    }

    /// A path as the NAS spells it. Names are uppercase until `respell` changes them.
    private func spelled(_ path: String) -> String {
        let parts = path.split(separator: "/")
        let places = parts.indices.dropFirst().map { parts[...$0].joined(separator: "/") }
        return (["Library"] + places.map { spellings[$0] ?? lastPart(of: $0).uppercased() })
            .joined(separator: "/")
    }

    private func folder(of path: String) -> String {
        String(path.dropLast(lastPart(of: path).count + 1))
    }

    private func lastPart(of path: String) -> String {
        String(path.split(separator: "/").last!)
    }

    /// Where an item is, for the dictionaries of this class.
    private func place(_ item: MediaItem) -> String {
        item.path.displayPath.lowercased()
    }

    /// Changes only the case of a file's or a folder's name.
    private func respell() {
        let path = Bool.random(using: &random) ? someFile() : allFolders.randomElement(using: &random)
        guard let path else { return }
        let old = spelled(path)
        let name = lastPart(of: old)
        spellings[path] = name == name.uppercased() ? name.lowercased() : name.uppercased()
        steps.append("rename \(old) to \(spelled(path))")
        library.nas.move(old, to: spelled(path))
    }

    /// The place of a photo with a label, rating or keywords.
    private func someMarkedFile() -> String? {
        known.values
            .filter { isMarked($0) && files[place($0)] != nil }
            .map(place).sorted().randomElement(using: &random)
    }

    private func put(_ file: File, _ path: String) {
        if !folders.contains(folder(of: path)) { problem = "this test put a photo where no folder is: \(path)" }
        if let old = files[path], !isSame(old, file) { previousFile[path] = old }
        files[path] = file
        fileChanges[path, default: 0] += 1
        allReads[path] = nil
        copying[path] = nil
        if !versions[file.time, default: []].contains(where: { $0.content == file.content }) {
            versions[file.time, default: []].append(file)
        }
        let name = spelled(path)
        library.nas.addFile(
            name,
            size: size(file),
            modified: file.time * 1_000 + (file.time * 37 + (file.isShifted ? 500 : 0)) % 1_000,
            content: digit(file)
        )
        library.nas.setCaptureDate(file.captureDate, of: name)
        library.nas.setUnreadable(name, !file.isReadable)
    }

    /// Whether two files are the same version with the same bytes.
    private func isSame(_ file: File?, _ other: File?) -> Bool {
        file?.time == other?.time && file?.content == other?.content
    }

    private func size(_ file: File) -> Int64 { 100 + file.content / 16 }

    private func digit(_ file: File) -> Character {
        Array("0123456789abcdef")[Int(file.content % 16)]
    }

    private func delete(_ path: String) {
        if let old = files[path] { previousFile[path] = old }
        files[path] = nil
        fileChanges[path, default: 0] += 1
        allReads[path] = nil
        copying[path] = nil
        library.nas.remove(spelled(path))
    }

    private func addPhoto(at path: String? = nil) {
        let path = path ?? somePath()
        let new = newPhoto()
        steps.append("new photo \(new.content) at \(path), date \(new.captureDate ?? 0)")
        put(new, path)
    }

    // MARK: - Twins

    /// Adds two or three new photos with the same size and time, and usually has them read.
    private func addTwins() async throws {
        let count = Int64(Int.random(in: 2...3, using: &twinRandom))
        // Photos have the same size if their numbers have the same sixteenth part.
        if nextContent % 16 > 16 - count { nextContent += 16 - nextContent % 16 }
        let time = newTime()
        let isShifted = Int.random(in: 0..<4, using: &twinRandom) == 0
        // None of them may be in the catalog before all are here. Then the test would take
        // it for the only one with this time.
        var twins: [(path: String, file: File)] = []
        for number in 0..<count {
            let folder = folders.randomElement(using: &twinRandom)!
            let file = File(content: nextContent, time: time, isShifted: isShifted && number == 0)
            nextContent += 1
            versions[time, default: []].append(file)
            twins.append(("\(folder)/twin\(time)_\(number).jpg", file))
        }
        for (path, file) in twins {
            steps.append("new twin \(file.content) at \(path)")
            put(file, path)
        }
        if Int.random(in: 0..<4, using: &twinRandom) > 0 {
            try await index(interrupted: false)
            try await rescan(limit: 50_000, interrupted: false)
        }
    }

    /// Lets twins swap their places, or one of them take the place of another one, or all of
    /// them the next one's.
    private func changePlacesOfTwins() {
        let places = Dictionary(grouping: files.keys.sorted(), by: { files[$0]!.time })
            .filter { versions[$0.key, default: []].count > 1 && $0.value.count > 1 }
        guard let time = places.keys.sorted().randomElement(using: &twinRandom), let all = places[time] else { return }
        let paths = Array(all.shuffled(using: &twinRandom).prefix(Int.random(in: 2...3, using: &twinRandom)))
        // Nobody can notice a photo that was never in the catalog (decision 0017).
        guard paths.allSatisfy({ path in
            known.values.contains { !$0.isMissing && place($0) == path && $0.modifiedAt / 1_000 == time }
        }) else { return }
        let moved = paths.map { files[$0]! }
        twinChanges += paths.count
        markedTwinChanges += known.values.count { isMarked($0) && !$0.isMissing && paths.contains(place($0)) }
        if Int.random(in: 0..<4, using: &twinRandom) == 0 {
            steps.append("twin \(paths[0]) takes the place of \(paths[1])")
            delete(paths[0])
            put(moved[0], paths[1])
        } else {
            steps.append("twins \(paths) each take the place of the next one")
            for (index, file) in moved.enumerated() { put(file, paths[(index + 1) % paths.count]) }
        }
    }

    /// Labels or rates a twin or changes its keywords, as the catalog has it now. Often one in
    /// whose place another one is, unnoticed. Usually its file is read then, sometimes after an undo.
    private func markTwin() async throws {
        lock.withLock {
            look()
            let twins = known.values.filter { !$0.isMissing && isTwin($0) }
            let moved = twins.filter { item in version(of: item).map { $0.content != seen(item.id) } ?? false }
            let some = !moved.isEmpty && Int.random(in: 0..<4, using: &twinRandom) > 0 ? moved : twins
            guard problem == nil, let id = some.map(\.id).sorted().randomElement(using: &twinRandom) else { return }
            for _ in 0..<Int.random(in: 1...2, using: &twinRandom) {
                window[id] = known[id]
                markSomehow(id, Int.random(in: 0..<3, using: &twinRandom))
            }
        }
        if Int.random(in: 0..<4, using: &twinRandom) == 0 { undoAndRedo() }
        if Int.random(in: 0..<3, using: &twinRandom) > 0 { try await readFingerprintOfMarkedItem() }
    }

    /// Gives something to a twin and takes it back, lets it change places, does the same with
    /// the photo that is there by now, and undoes some of that. Steps in random order rarely do.
    private func undoAcrossASwap() async throws {
        look()
        let twins = known.values.filter { !$0.isMissing && !isMarked($0) && isTwin($0) && files[place($0)] != nil }
        guard problem == nil, let item = twins.min(by: { $0.id < $1.id }), let file = files[place(item)],
              let other = files.filter({ $0.key != place(item) && $0.value.time == file.time }).keys.min(),
              let otherFile = files[other] else { return }
        let isRating = Bool.random(using: &twinRandom)
        func markAndRead(_ label: Label?, _ rating: Rating) async throws {
            window[item.id] = known[item.id]
            if isRating { rate(item.id, rating) } else { self.label(item.id, label) }
            try await readFingerprintOfMarkedItem()
        }
        try await markAndRead(.red, .rejected)
        try await markAndRead(nil, .unrated)
        // Their folders can have been renamed while the photo was read.
        guard files[place(item)] != nil, files[other] != nil else { return }
        steps.append("swap \(place(item)) and \(other)")
        put(otherFile, place(item))
        put(file, other)
        if Bool.random(using: &twinRandom) { try await markAndRead(.yellow, .stars(.five)) }
        for _ in 0..<Int.random(in: 1...3, using: &twinRandom) { takeBack(isRedo: false) }
        if Bool.random(using: &twinRandom) { takeBack(isRedo: true) }
    }

    /// Whether the user gave an item something, as the catalog says. This doesn't ask
    /// `MediaItem.isAnnotated`, which is one of the rules that this test is for.
    private func isMarked(_ item: MediaItem) -> Bool {
        item.colorLabel != nil || item.rating != .unrated || item.hasKeywords
    }

    private func isTwin(_ item: MediaItem) -> Bool { versions[item.modifiedAt / 1_000, default: []].count > 1 }

    /// The photo that the user means who gives an item something: the one in its file, as the
    /// large photo shows it. If that isn't there, it is the one that chidori knows, or nil if it
    /// knows none.
    private func seen(_ id: Int64) -> Int64? {
        guard let item = known[id] else { return nil }
        if !item.isMissing, let file = files[place(item)], file.time == item.modifiedAt / 1_000 { return file.content }
        return photo(ofItem: id).flatMap { $0 < 0 ? nil : $0 }
    }

    /// The photo of an item, as in `Wish.content`. Nil for a twin that was never read.
    private func photo(ofItem id: Int64) -> Int64? {
        pending[id]?.key ?? known[id].flatMap(version)?.content
    }

    private func startPending(_ id: Int64, isDue: Bool, firstStep: Int, dueSince: Int? = nil) {
        pendingCount += 1
        pending[id] = Pending(
            key: -pendingCount, known: known[id].flatMap(version)?.content, isDue: isDue, firstStep: firstStep,
            dueSince: dueSince ?? firstStep
        )
    }

    /// The events that gave an item what it has now.
    private func sources(ofItem id: Int64) -> [Event] {
        let now = marks(ofItem: id)
        let events = (events[id] ?? []).filter { !$0.isUndone }
        let label = now.label.flatMap { label in
            events.last {
                switch $0.kind {
                case .change(.label(_, to: label), _): true
                case .match(let marks): marks.label == label
                default: false
                }
            }
        }
        let rating = now.rating == .unrated ? nil : events.last {
            switch $0.kind {
            case .change(.rating(_, to: now.rating), _): true
            case .match(let marks): marks.rating == now.rating
            default: false
            }
        }
        return [label, rating].compactMap(\.self) + now.keywords.sorted().compactMap { keyword in
            events.last {
                switch $0.kind {
                case .change(.keyword(keyword, isAdded: true), _): true
                case .match(let marks): marks.keywords.contains(keyword)
                default: false
                }
            }
        }
    }

    /// From now on, the item stands for the photo that the catalog has there. What the user gave
    /// it belongs to that one, also if they saw another. Then this counts why that is so.
    private func settle(_ id: Int64, _ end: PendingEnd) {
        guard let item = pending[id], let content = item.known else {
            // It still has to be read for the first time.
            pending[id]?.isDue = false
            return
        }
        for wish in wishes(ofItem: id) { change(wish, by: -1) }
        settled[item.key] = content
        pending[id] = nil
        for wish in wishes(content, marks(ofItem: id)) { change(wish, by: 1) }
        for event in sources(ofItem: id) {
            guard case .change(let change, let step) = event.kind, let kind = change.gift?.kind,
                  let seen = event.seen, seen != content else { continue }
            steps.append("  item \(id) is photo \(content), but the user saw \(seen): \(end), taken: \(item.isTaken)")
            if step < item.firstStep || event.photo != item.key {
                accepted[.undoneAcrossTheSwap, default: [:]][kind, default: 0] += 1
            } else if item.isTaken || end == .samePhoto {
                limits[.swappedBeforeTheRead, default: [:]][kind, default: 0] += 1
            } else {
                switch end {
                case .hasOlderMarks: accepted[.hadALabel, default: [:]][kind, default: 0] += 1
                case .catalogKnowsNoTwin: limits[.neverInTheCatalog, default: [:]][kind, default: 0] += 1
                case .notRead, .samePhoto: accepted[.notReadInTime, default: [:]][kind, default: 0] += 1
                }
            }
        }
    }

    /// The catalog waits for the read of every item that had nothing, also of one without a twin.
    /// If its file gets back an older time before that, the photo can have a twin by then, and
    /// the two can change places. From then on, this item is pending like any other twin.
    private func followUnread(from before: [Int64: MediaItem]) {
        for (id, firstStep) in unread.sorted(by: { $0.key < $1.key }) {
            guard let now = known[id], isTwin(now),
                  let content = before[id].flatMap(earlierVersion)?.content else { continue }
            unread[id] = nil
            guard pending[id] == nil else { continue }
            pendingCount += 1
            let item = Pending(
                key: -pendingCount, known: content, isDue: true, firstStep: firstStep, dueSince: firstStep)
            pending[id] = item
            for index in events[id, default: []].indices {
                if case .change(_, let step) = events[id]![index].kind, step >= firstStep { events[id]![index].photo = item.key }
            }
            for wish in wishes(content, marks(ofItem: id)) { change(wish, by: -1) }
            for wish in wishes(item.key, marks(ofItem: id)) { change(wish, by: 1) }
        }
    }

    /// Follows which photos the catalog has in the places of pending items. It may only have
    /// another one than before if that was really read there.
    private func followPending(from before: [Int64: MediaItem]) {
        for (id, item) in pending.sorted(by: { $0.key < $1.key }) {
            guard let old = before[id] else { continue }
            guard let now = known[id] else {
                // Matched with a missing item (`followMatches`), or it had nothing and is gone.
                pending[id]?.known = earlierVersion(of: old)?.content
                    ?? successor(of: old, from: before).flatMap(version)?.content ?? item.known
                settle(id, reads[place(old)]?.last == pending[id]?.known ? .samePhoto : .notRead)
                pending[id] = nil
                continue
            }
            let photo = version(of: now)?.content
            guard photo != item.known else { continue }
            guard let photo else {
                // It had nothing, and another item took its photo. So it has to be read again.
                pending[id]?.known = nil
                continue
            }
            if isMarked(now), now.modifiedAt / 1_000 == old.modifiedAt / 1_000 {
                if reads[place(now)]?.contains(photo) != true {
                    problem = "item \(id) took photo \(photo), which wasn't read there"
                }
                if item.known != nil {
                    pending[id]?.isTaken = true
                    takenPhotos += 1
                    // Only what it got since the read is due may go to another photo.
                    if hasOlderMarks(id, than: item) {
                        problem = "item \(id) took photo \(photo) with something that it got before"
                    }
                }
            }
            pending[id]?.known = photo
            if !item.isDue { settle(id, .samePhoto) }
        }
    }

    /// Whether a pending item has something that the user didn't give it since its read is due.
    /// What a match brought counts as older too, because the catalog doesn't note it.
    private func hasOlderMarks(_ id: Int64, than item: Pending) -> Bool {
        let given = events[id, default: []].compactMap { event -> Mark? in
            guard case .change(let change, let step) = event.kind, step >= item.dueSince else { return nil }
            return change.gift
        }
        return !Set(marks(ofItem: id).all).isSubset(of: given)
    }

    /// Whether another item may stand for another photo with the same size and time.
    private func hasTwin(_ item: MediaItem) -> Bool {
        known.values.contains { other in
            other.id != item.id && other.modifiedAt / 1_000 == item.modifiedAt / 1_000
                && photos[other.id] != photos[item.id]
        }
    }

    /// After a check of all folders, no label, rating or keyword is where a twin of its photo is.
    /// - Parameters:
    ///   - before: The items with a label, rating or keywords, a fingerprint and a twin when
    ///     the check began.
    ///   - stepBefore: The last step of the user's then.
    private func expectInPlace(_ before: Set<Int64>, stepBefore: Int) {
        look()
        for id in before {
            guard problem == nil, let item = known[id], isMarked(item), !item.isMissing else { continue }
            // What the user does while the check reads a photo is left to the read right after that.
            guard lastSteps[id, default: 0] <= stepBefore else { continue }
            // Another file than a twin is only noticed with its folder, which the Mac's cache can hide, or whose
            // time was wrong. `expectNothingLeft` is about those. In all other folders, this check has to notice it.
            if files[place(item)]?.time != item.modifiedAt / 1_000,
               cachesFolders || foldersWithWrongTimes.contains(where: { place(item).hasPrefix($0 + "/") }) { continue }
            // This check couldn't list its folder. The next one has to notice it (`goAndComeBack`).
            if let gone = placeTakenForGone, isInside(folder(of: place(item)), gone) { continue }
            if folder(of: place(item)) == folderNotListed { continue }
            // Nor could it read this one.
            if let placeNotOpened, place(item) == placeNotOpened { continue }
            twinsInPlace += 1
            if files[place(item)]?.content != version(of: item)?.content {
                problem = "item \(id) is still at \(place(item)), where another photo is"
            }
        }
    }

    /// Counts the labels, ratings and keywords that are where another photo is, and that no check moves, because
    /// all photos with that size and time are the same one as far as the catalog knows. Each is counted once.
    /// - Parameter stepBefore: The last step of the user's when the check began.
    private func countUnnoticed(stepBefore: Int) {
        for item in known.values where isMarked(item) && !item.isMissing && !hasTwin(item) {
            guard lastSteps[item.id, default: 0] <= stepBefore, let photo = photos[item.id],
                  let file = files[place(item)], file.time == item.modifiedAt / 1_000, file.content != photo,
                  countedPhotos.updateValue(file.content, forKey: item.id) != file.content else { continue }
            steps.append("  item \(item.id) is photo \(photo), but \(file.content) is there, and nothing shows that")
            let limit = everKnown.contains(file.content) ? Limit.forgotten : .neverInTheCatalog
            for mark in marks(ofItem: item.id).all { limits[limit, default: [:]][mark.kind, default: 0] += 1 }
        }
    }

    /// Once a check had read everything, no later one looks for the photos that are missing by
    /// now. So none of them may be in the place of a twin that the catalog takes for the old one.
    /// - Parameter stepBefore: The last step of the user's when the check began or went on.
    private func expectFollowed(stepBefore: Int) throws {
        let time = try library.catalog.database.read {
            try Int64.fetchOne($0, sql: "SELECT max(last_full_rescan_at) FROM volumes")
        }
        guard time != lastCompleteCheck else { return }
        lastCompleteCheck = time
        look()
        guard problem == nil else { return }
        let missing = known.values.filter(\.isMissing)
        for item in missing where isMarked(item) && item.contentFingerprint != nil && !givenUpItems.contains(item.id) {
            // Undo can give something to an item that was missing long before.
            guard lastSteps[item.id, default: 0] <= stepBefore else { continue }
            for twin in known.values where !twin.isMissing && twin.id != item.id
                && twin.fileSize == item.fileSize && twin.modifiedAt / 1_000 == item.modifiedAt / 1_000 {
                let place = place(twin)
                // Another file since then is left to the next check, and so is one that can't be read.
                guard let file = files[place], file.isReadable, file.time == twin.modifiedAt / 1_000,
                      fileChanges[place] == changesAtCheckStart[place], !unknownPaths.contains(place),
                      let photo = version(of: twin)?.content else { continue }
                twinsOfMissingPhotos += 1
                if photo != file.content, file.content == version(of: item)?.content {
                    problem = "nobody looks for item \(item.id) anymore, but its photo \(file.content) is at \(place), "
                        + "where item \(twin.id) is photo \(photo)"
                }
            }
        }
        givenUpItems = Set(missing.map(\.id))
    }

    // MARK: - More about files

    /// Sometimes the user expands a folder in the tree while a check compares folders in it. Only comparing reads in a
    /// folder that the catalog doesn't know, and nothing else happens meanwhile. At other times, the check can be saving
    /// one folder while it reads the next, and a seed wouldn't always have the same steps.
    ///
    /// Not within `lock`, because the tree lists the folder on another thread, which takes it too.
    private func expandMeanwhile(reading name: String) {
        let chosen: (id: Int64, library: MoveLibrary, renamed: (old: String, new: String)?)? = lock.withLock {
            let database = library.catalog.database
            guard problem == nil, !isExpanding, let all = try? database.folders() else { return nil }
            let name = name.lowercased()
            func path(_ folder: Folder) -> String { folder.path.displayPath.lowercased() }
            guard !all.contains(where: { [name, self.folder(of: name)].contains(path($0)) }),
                  let folder = all.filter({ !$0.isMissing && isInside(name, path($0)) })
                  .max(by: { path($0).count < path($1).count }),
                  Int.random(in: 0..<8, using: &treeRandom) == 0 else { return nil }
            // The tree lists no folder that is up to date. This one is as if it couldn't be read a moment ago.
            if !folder.isListedWhenExpanded { _ = try? database.markFolderStale(folderID: folder.id) }
            steps.append("  expand \(folder.path.displayPath)")
            isExpanding = true
            // Often the folder has its old name again right then, and the new one after that. What was read before
            // says nothing about what is there from then on.
            let parent = path(folder)
            let old = all.filter { $0.parentID == folder.id && !$0.isMissing }.map(path)
                .first { !allFolders.contains($0) }
            let new = allFolders.first { self.folder(of: $0) == parent && isInside(name, $0) }
            guard let old, let new, Bool.random(using: &treeRandom) else { return (folder.id, library, nil) }
            relocate(new, to: old)
            return (folder.id, library, (old, new))
        }
        guard let (id, library, renamed) = chosen else { return }
        let gate = TestGate()
        Task {
            let wasListed = (try? await library.expand(id)) ?? false
            lock.withLock {
                isExpanding = false
                if wasListed { expansionsWhileComparing += 1 }
            }
            gate.open()
        }
        gate.wait()
        if let renamed { lock.withLock { relocate(renamed.old, to: renamed.new) } }
    }

    /// Sometimes puts another photo in the place of one that a check reads. Only one
    /// of the same size, because any other size gives it away. The first one is
    /// deleted or moved to another folder.
    private func replaceWhileChecked(_ name: String) {
        lock.withLock {
            look()
            let path = name.lowercased()
            if Int.random(in: 0..<40, using: &twinRandom) == 0 { changePlacesOfTwins() }
            if Int.random(in: 0..<250, using: &levelRandom) == 0 { changeFolder() }
            guard let old = files[path], nextContent / 16 == old.content / 16,
                  Int.random(in: 0..<8, using: &replacementRandom) == 0 else { return }
            replacements += 1
            let target = folders.randomElement(using: &replacementRandom)! + "/moved\(nextTime).jpg"
            if Bool.random(using: &replacementRandom) {
                steps.append("  move \(path) to \(target)")
                put(old, target)
            }
            let new = File(content: nextContent, time: newTime(), captureDate: nextContent)
            nextContent += 1
            steps.append("  new photo \(new.content) at \(path)")
            put(new, path)
        }
    }

    /// Usually takes a photo with a label, rating or keywords and keeps its name. `refill` puts another
    /// photo in the old place, as when an inbox is emptied and filled again.
    private func transfer(isCopy: Bool, refill: Bool = false) {
        guard let source = Bool.random(using: &random) ? someMarkedFile() : someFile(),
              let file = files[source] else { return }
        let keepsName = Int.random(in: 0..<4, using: &random) > 0
        let target = keepsName
            ? folders.randomElement(using: &random)! + "/" + lastPart(of: source)
            : somePath()
        guard target != source, files[target] == nil || Int.random(in: 0..<4, using: &random) == 0 else { return }
        steps.append("\(isCopy ? "copy" : "move") \(source) to \(target)")
        if !isCopy { delete(source) }
        put(file, target)
        if refill { addPhoto(at: source) }
    }

    /// Two photos of a folder swap their names.
    private func swapNames() {
        guard let first = Bool.random(using: &random) ? someMarkedFile() : someFile(),
              let second = files.keys.sorted().filter({ $0 != first }).randomElement(using: &random),
              let file = files[first], let other = files[second] else { return }
        steps.append("swap \(first) and \(second)")
        put(other, first)
        put(file, second)
    }

    /// Other software writes the file again. The capture date stays.
    private func edit() {
        guard let path = Bool.random(using: &random) ? someMarkedFile() : someFile(),
              var file = files[path] else { return }
        steps.append("edit photo \(file.content) at \(path), now \(nextContent)")
        file.content = nextContent
        nextContent += 1
        file.time = newTime()
        put(file, path)
    }

    /// Changes only the time of a file.
    private func touch() {
        guard let path = Bool.random(using: &random) ? someMarkedFile() : someFile(),
              var file = files[path] else { return }
        file.time = newTime()
        steps.append("touch photo \(file.content) at \(path)")
        put(file, path)
    }

    /// A photo starts to be written somewhere, usually one that is moved there.
    private func startCopying() {
        let path = somePath()
        var final = newPhoto()
        if let source = someMarkedFile(), source != path, let file = files[source] {
            final = file
            if Bool.random(using: &random) { delete(source) }
        }
        var part = newPhoto()
        part.isReadable = false
        steps.append("photo \(final.content) is copied to \(path), as \(part.content) so far")
        put(part, path)
        copying[path] = final
    }

    private func finishCopying() {
        for (path, final) in copying.sorted(by: { $0.key < $1.key }) {
            steps.append("photo \(final.content) is complete at \(path)")
            put(final, path)
        }
    }

    /// The file that was at a path before is there again, while a copy of it
    /// appears in another folder, whose turn comes first.
    private func bringBack() async throws {
        guard let path = previousFile.keys.sorted().filter({ !isSame(previousFile[$0], files[$0]) })
            .randomElement(using: &random), let file = previousFile[path],
            folders.contains(folder(of: path)) else { return }
        let isRemembered = try rememberLookup(of: path)
        // Or the next steps would get old answers that they don't expect.
        defer { if isRemembered { forgetLookup() } }
        steps.append("photo \(file.content) is back at \(path)")
        put(file, path)
        if Bool.random(using: &random) { try await rescanFolder(.folderOpen, folder(of: path)) }
        let folder = folders.randomElement(using: &random)!
        let copy = folder + "/" + lastPart(of: path)
        guard copy != path, files[copy] == nil else { return }
        steps.append("copy \(path) to \(copy)")
        put(file, copy)
        if Bool.random(using: &random) { try await rescanFolder(.scheduled, folder) }
    }

    /// Sometimes something on the Mac, such as Finder, looks at the place of a photo or folder right before it is
    /// back. So the Mac goes on saying what was there: nothing, or the size and time of another photo. Returns
    /// whether it does.
    private func rememberLookup(of path: String, isFolder: Bool = false, always: Bool = false) throws -> Bool {
        guard tellsFolderTimes, always || Bool.random(using: &lookupRandom), !allFolders.contains(path)
        else { return false }
        // Sometimes another photo is there only for that moment, and no check notices it.
        let isPassing = !isFolder && files[path] == nil && folders.contains(folder(of: path))
            && Bool.random(using: &lookupRandom)
        if isPassing { put(newPhoto(), path) }
        look()
        let missing = known.values.filter { isMarked($0) && $0.isMissing && isInside(place($0), path) }
        try library.nas.cacheLookup(of: spelled(path))
        if let file = files[path] {
            steps.append("  the Mac remembers the size and time of photo \(file.content) at \(path)")
            let isOtherSize = missing.contains { $0.fileSize != size(file) }
            if isOtherSize { oldSizes += 1 }
            oldLookupLength = 31_300
            if isPassing { delete(path) }
            if Bool.random(using: &lookupRandom) {
                steps.append("  what is back there can't be opened yet")
                library.nas.failOpening(of: spelled(path), FileSystemError.permissionDenied)
                placeNotOpened = path
                if isOtherSize { oldSizesNotOpened += 1 }
            }
        } else {
            steps.append("  the Mac remembers that nothing is at \(path)")
            if !missing.isEmpty { oldLookups += 1 }
            oldLookupLength = 3_000
            placeTakenForGone = path
        }
        return true
    }

    private func forgetLookup() {
        placeTakenForGone = nil
        if let path = placeNotOpened { library.nas.failOpening(of: spelled(path), nil) }
        placeNotOpened = nil
        library.clock.advance(by: oldLookupLength)
    }

    /// A folder, or one photo, is gone while something looks, and is back before anything looks
    /// again. Meanwhile a copy of a photo in it appears in another folder, which is looked at first.
    ///
    /// Sometimes that photo changes places with a twin while the folder is away. And sometimes it has
    /// nothing until it is missing, or until right before the match. Then another photo can have been in its
    /// place unnoticed before it went away.
    private func goAndComeBack() async throws {
        look()
        let isMarkedLate = Int.random(in: 0..<3, using: &returnRandom) == 0
        let present = known.values.filter {
            !$0.isMissing && $0.contentFingerprint != nil && files[place($0)]?.time == $0.modifiedAt / 1_000
                && folders.contains(folder(of: place($0)))
        }.sorted { $0.id < $1.id }
        let inPlace = present.filter { isSame(files[place($0)], version(of: $0)) }
        /// The places of twins in the same folder.
        func twins(of item: MediaItem) -> [String] {
            inPlace.filter {
                $0.id != item.id && $0.folderID == item.folderID && $0.modifiedAt / 1_000 == item.modifiedAt / 1_000
            }.map(place)
        }
        let candidates = isMarkedLate ? present.filter { !isMarked($0) } : inPlace.filter(isMarked)
        let unnoticed = candidates.filter { !isSame(files[place($0)], version(of: $0)) }
        let withTwins = unnoticed.isEmpty ? candidates.filter { !twins(of: $0).isEmpty } : unnoticed
        let some = !withTwins.isEmpty && Bool.random(using: &returnRandom) ? withTwins : candidates
        guard problem == nil, let item = some.randomElement(using: &returnRandom) else { return }
        let original = place(item)
        let home = folder(of: original)
        // Its folder or one above it, as long as another one is left for the copy.
        let above = allFolders.filter { outer in
            isInside(home, outer) && folders.contains { !isInside($0, outer) }
        }
        let twin = above.isEmpty ? nil : twins(of: item).randomElement(using: &returnRandom)
        let goneFolder = twin != nil || Int.random(in: 0..<3, using: &returnRandom) > 0
            ? above.randomElement(using: &returnRandom) : nil
        let goneName = goneFolder ?? original
        var gone = files.filter { isInside($0.key, goneName) }
        steps.append("\(goneName) goes away")
        for path in gone.keys.sorted() { delete(path) }
        // No other step may put anything there meanwhile.
        let goneFolders = goneFolder == nil ? [home] : allFolders.filter { isInside($0, goneName) }.sorted()
        let withoutPhotos = Set(outerFolders)
        if goneFolder != nil {
            folders.removeAll { isInside($0, goneName) }
            outerFolders.removeAll { isInside($0, goneName) }
            library.nas.remove(spelled(goneName))
        }
        // Sometimes only something else on the Mac looks meanwhile. Then the photo's folder still counts as present,
        // and only opening one name after the other finds the photo.
        let isUnnoticed = goneFolder != nil && tellsFolderTimes && Bool.random(using: &lookupRandom)
        if isUnnoticed {
            steps.append("  no check looks")
        } else if Bool.random(using: &returnRandom) {
            try await rescan(limit: 50_000, interrupted: false)
        } else {
            try await rescanFolder(.folderOpen, folder(of: goneName))
        }
        if isMarkedLate, Int.random(in: 0..<3, using: &returnRandom) == 0 { markMissing(item.id) }
        if !isUnnoticed, Bool.random(using: &returnRandom) { try await step() }

        let isRemembered = try rememberLookup(of: goneName, isFolder: goneFolder != nil, always: isUnnoticed)
        defer { if isRemembered { forgetLookup() } }
        steps.append("\(goneName) is back")
        // Also for one photo, if the step in between gave a folder another name. A file can't be in a
        // folder that isn't there.
        for folder in goneFolders { makeFolder(folder, getsPhotos: !withoutPhotos.contains(folder)) }
        if let twin {
            steps.append("  \(original) and \(twin) have changed places")
            (gone[original], gone[twin]) = (gone[twin], gone[original])
        }
        for (path, file) in gone.sorted(by: { $0.key < $1.key }) where files[path] == nil { put(file, path) }
        look()
        let current = twin ?? original
        guard problem == nil, let file = gone[current], isSame(files[current], file),
              let target = folders.filter({ $0 != home }).randomElement(using: &returnRandom) else { return }
        let copy = "\(target)/copy\(nextTime).jpg"
        steps.append("copy \(current) to \(copy)")
        put(file, copy)
        let isAway = known[item.id].map { $0.isMissing && place($0) == original && isMarked($0) } ?? false
        if isAway { copiedAfterReturn += 1 }
        if isAway, twin != nil { swappedWhileAway += 1 }
        if isUnnoticed, let item = known[item.id], isMarked(item), !item.isMissing { unnoticedReturns += 1 }
        if isMarkedLate { idToMarkAtMatch = item.id }
        defer { idToMarkAtMatch = nil }
        let changes = fileChanges[original]
        switch Int.random(in: 0..<4, using: &returnRandom) {
        case 0: try await rescanFolder(.scheduled, target)
        case 1: try await rescan(limit: 50_000, interrupted: false)
        default:
            try await rescanFolder(.folderOpen, target)
            if Int.random(in: 0..<4, using: &returnRandom) == 0 {
                try await rescan(limit: 50_000, interrupted: true)
            }
            try await rescan(limit: 50_000, interrupted: false)
        }
        if isUnnoticed {
            // Now its folder can be listed again.
            forgetLookup()
            try await rescan(limit: 50_000, interrupted: false)
        }
        look()
        // `expectGone` finds a label that moved. This only counts, because a check can be unable to
        // look up a file, or the user can take away what the photo has.
        if isAway, fileChanges[original] == changes, let item = known[item.id], isMarked(item),
           !item.isMissing, place(item) == original {
            keptAfterReturn += 1
        }
    }

    /// Gives a missing item its first label, rating or keyword.
    private func markMissing(_ id: Int64) {
        lock.withLock {
            look()
            guard problem == nil, let item = known[id], item.isMissing, !isMarked(item) else { return }
            window[id] = item
            markSomehow(id, Int.random(in: 0..<3, using: &returnRandom))
        }
    }

    /// Gives an item its first label, rating or keyword at the last moment before a match.
    private func markAtMatch() {
        lock.withLock {
            guard let id = idToMarkAtMatch else { return }
            idToMarkAtMatch = nil
            look()
            guard problem == nil, let item = known[id], item.isMissing, !isMarked(item) else { return }
            window[id] = item
            rate(id, .stars(.one))
            markedAtMatch += 1
        }
    }

    /// A photo with a label, rating or keywords has just been recognized in another place. So it
    /// can't be in the old one, or in that of a twin, unless it was put there while the check was running.
    private func expectGone(from old: MediaItem) {
        let place = place(old)
        guard fileChanges[place] == changesAtActionStart[place],
              let content = earlierVersion(of: old)?.content else { return }
        if files[place]?.content == content {
            problem = "item \(old.id) moved away from \(place), where its photo \(content) still is"
        }
        for twin in known.values where twin.id != old.id && !twin.isMissing && twin.fileSize == old.fileSize
            && twin.modifiedAt / 1_000 == old.modifiedAt / 1_000 {
            let place = self.place(twin)
            // One that can't be read doesn't hold up a label.
            guard let file = files[place], file.isReadable, file.content == content,
                  file.time == twin.modifiedAt / 1_000, !unknownPaths.contains(place),
                  fileChanges[place] == changesAtActionStart[place] else { continue }
            if version(of: twin)?.content != content {
                problem = "item \(old.id) moved away, but its photo \(content) is at \(place), where item \(twin.id) seems to be"
            }
        }
    }

    /// A missing photo with a label, rating or keywords is back in its place. What it has is for the photo that
    /// it was, also if it got that while it was missing. So no other one may be there.
    ///
    /// Left out are files that came while the check was running, and photos that nobody can notice, because no
    /// other one in the catalog has their size and time (decision 0017). And if the user gives the missing item
    /// something after its folder was listed, it is back before anybody asks for its fingerprint. Then the next
    /// check has to find out, as if a twin had taken its place right after (`expectInPlace`).
    private func expectReturned(_ old: MediaItem, among before: [Int64: MediaItem]) {
        let place = place(old)
        guard isMarked(old), fileChanges[place] == changesAtActionStart[place],
              lastSteps[old.id, default: 0] <= stepAtActionStart,
              let file = files[place], file.time == old.modifiedAt / 1_000,
              let photo = earlierVersion(of: old)?.content,
              before.values.contains(where: { $0.id != old.id && $0.modifiedAt / 1_000 == file.time }) else { return }
        returned += 1
        if file.content != photo {
            problem = "item \(old.id) is photo \(photo) and came back at \(place), where photo \(file.content) is"
        }
    }

    private func remove() {
        guard let path = someFile() else { return }
        steps.append("delete \(path)")
        delete(path)
    }

    // MARK: - Folders

    private var allFolders: [String] { folders + outerFolders }

    /// Whether a file or folder is in a folder, at any depth, or is that folder itself.
    private func isInside(_ path: String, _ folder: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }

    /// 1 for a folder directly in the library.
    private func level(_ folder: String) -> Int { folder.split(separator: "/").count - 1 }

    /// Renames a folder or moves it to another level, with everything inside it, other folders too. Often a
    /// photo moves into it or out of it right before.
    private func changeFolder() {
        let old = allFolders.randomElement(using: &levelRandom)!
        if Bool.random(using: &levelRandom) { movePhoto(acrossTheEdgeOf: old) }
        let parent = folder(of: old)
        let innermost = allFolders.filter { isInside($0, old) }.map(level).max() ?? level(old)
        let otherParents = (["library"] + allFolders).filter {
            $0 != parent && !isInside($0, old) && level($0) + innermost - level(old) < 3
        }
        // A renamed folder is found last, but index jobs read every other one first and
        // the rest last. So the new place of a photo is read before and after its old one.
        let time = newTime()
        let newName = "\(time.isMultiple(of: 2) ? "0" : "f")\(time)"
        guard Bool.random(using: &levelRandom), let newParent = otherParents.randomElement(using: &levelRandom) else {
            return relocate(old, to: "\(parent)/\(newName)")
        }
        // With its old name, it can come back to where it was before.
        let target = "\(newParent)/\(lastPart(of: old))"
        relocate(old, to: allFolders.contains(target) ? "\(newParent)/\(newName)" : target)
    }

    private func relocate(_ old: String, to new: String) {
        let oldName = spelled(old)
        steps.append("rename \(old) to \(new)")
        folderChanges += 1
        folderChangesByLevel[
            "\(folder(of: old) == folder(of: new) ? "renamed" : "moved") at level \(level(old))", default: 0
        ] += 1
        if allFolders.contains(where: { $0 != old && isInside($0, old) }) {
            outerFolderChanges += 1
            markedInInnerFolders += known.values.count { item in
                let home = folder(of: place(item))
                return isMarked(item) && !item.isMissing && home != old && isInside(home, old)
                    && files[place(item)] != nil
            }
        }
        /// Where something is by now.
        func moved(_ path: String) -> String { isInside(path, old) ? new + path.dropFirst(old.count) : path }
        folders = folders.map(moved)
        outerFolders = outerFolders.map(moved)
        for folder in allFolders where isInside(folder, new) { library.nas.addFolders(spelled(folder)) }
        for (path, file) in files.sorted(by: { $0.key < $1.key }) where isInside(path, old) {
            let final = copying[path]
            delete(path)
            put(file, moved(path))
            copying[moved(path)] = final
        }
        library.nas.remove(oldName)
    }

    /// Moves a photo into a folder or out of it, rather one with a label, rating or keywords.
    private func movePhoto(acrossTheEdgeOf folder: String) {
        let isOut = Bool.random(using: &levelRandom)
        let sources = files.keys.filter { isInside($0, folder) == isOut }.sorted()
        let marked = Set(known.values.filter(isMarked).map(place))
        let some = sources.filter(marked.contains)
        guard let source = (some.isEmpty ? sources : some).randomElement(using: &levelRandom), let file = files[source],
              let home = folders.filter({ isInside($0, folder) != isOut }).randomElement(using: &levelRandom)
        else { return }
        let target = "\(home)/\(lastPart(of: source))"
        guard files[target] == nil else { return }
        steps.append("move \(source) to \(target)")
        movesWithFolders += 1
        delete(source)
        put(file, target)
    }

    /// Makes a folder and those above it, as far as they aren't there.
    private func makeFolder(_ path: String, getsPhotos: Bool) {
        let parent = folder(of: path)
        if parent != "library" { makeFolder(parent, getsPhotos: false) }
        guard !allFolders.contains(path) else { return }
        library.nas.addFolders(spelled(path))
        if getsPhotos { folders.append(path) } else { outerFolders.append(path) }
    }

    // MARK: - The user

    /// Labels a photo that the window shows. The label is for the photo that was
    /// in that file, whatever the catalog has there by now.
    /// - Parameters:
    ///   - chosen: The item to label from the window as it is, or nil for any.
    ///   - wanted: The label, or nil inside this optional for none. Any if it is nil itself.
    private func label(_ chosen: Int64? = nil, _ wanted: Label?? = nil) {
        lock.withLock {
            look()
            if chosen == nil, Int.random(in: 0..<4, using: &random) == 0 { window = known }
            guard problem == nil, let id = chosen ?? window.keys.sorted().randomElement(using: &random),
                  let shown = window[id] else {
                return
            }
            let label = wanted ?? ([nil] + Label.allCases.prefix(2).map(Optional.some)).randomElement(using: &random)!
            steps.append("label item \(id) at \(shown.path.displayPath), photo \(seen(id) ?? 0): \(label?.rawValue ?? "none")")
            do {
                let change = try library.catalog.database.setMediaItemColorLabels([shown], label: label).change
                history.record(label.map(UndoHistory.Action.setLabel) ?? .removeLabel, .colorLabels(change))
            } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
                steps.append("  refused")
                refusals += 1
                if let now = known[id], place(now) == place(shown), now.modifiedAt / 1_000 == shown.modifiedAt / 1_000 {
                    problem = "a label for an unchanged photo was refused"
                }
                look()
                if chosen == nil { window = known }
                return
            } catch {
                problem = "labeling failed: \(error)"
                return
            }
            let old = marks(ofItem: id).label
            if old != label {
                remember([changed(shown, .label(from: old, to: label))])
            }
            if label != nil { markedID = id }
            window[id] = shown.withColorLabel(label)
            look()
        }
    }

    /// Gives an item a label, a rating or a keyword, or takes one away.
    private func markSomehow(_ id: Int64, _ kind: Int) {
        switch kind {
        case 0: label(id)
        case 1: changeKeyword(id)
        default: rate(id)
        }
    }

    /// Rates or rejects up to three photos that the window shows, or takes their ratings away.
    /// If one of them isn't the same photo anymore, nothing may change. Like `changeKeyword`, it
    /// leaves the window as it is.
    /// - Parameters:
    ///   - chosen: One of the photos, or nil for any.
    ///   - wanted: The rating for the chosen photo alone, or nil for any.
    private func rate(_ chosen: Int64? = nil, _ wanted: Rating? = nil) {
        lock.withLock {
            look()
            guard problem == nil, !window.isEmpty else { return }
            let count = wanted == nil ? Int.random(in: 1...3, using: &ratingRandom) : 1
            let others = window.keys.sorted().filter { $0 != chosen }.shuffled(using: &ratingRandom)
            let shown = ((chosen.map { [$0] } ?? []) + others).prefix(count).compactMap { window[$0] }
            // Few different ones, so that two items often have the same or contradict each other.
            let rating = wanted
                ?? [.unrated, .rejected, .stars(.one), .stars(.five)].randomElement(using: &ratingRandom)!
            steps.append("rate \(rating) for items \(shown.map(\.id)), photos \(shown.map { seen($0.id) ?? 0 })")
            do {
                let change = try library.catalog.database.setMediaItemRatings(shown, rating: rating).change
                // What can't be decoded gets none, but can lose what it has.
                let reached = shown.filter { rating == .unrated || known[$0.id].map { $0.kind != .unsupported } == true }
                filesNotRated += change.leftOutCount
                if change.leftOutCount != shown.count - reached.count {
                    problem = "the rating left out other files: \(change)"
                }
                let photos = reached.compactMap { item in
                    let old = marks(ofItem: item.id).rating
                    return old == rating ? nil : changed(item, .rating(from: old, to: rating))
                }
                if change.photos.map(\.itemID) != photos.map(\.itemID) {
                    problem = "the rating says that it did something else: \(change)"
                }
                if rating != .unrated, let photo = photos.last { markedID = photo.itemID }
                remember(photos)
                history.record(.rate(rating), .ratings(change))
            } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
                steps.append("  refused")
                ratingRefusals += 1
                if shown.allSatisfy({ item in
                    known[item.id].map { place($0) == place(item) && $0.modifiedAt == item.modifiedAt } ?? false
                }) {
                    problem = "a rating for unchanged photos was refused"
                }
            } catch {
                problem = "rating failed: \(error)"
                return
            }
            look()
        }
    }

    private func changed(_ item: MediaItem, _ change: ChangedPhoto.Change) -> ChangedPhoto {
        ChangedPhoto(itemID: item.id, time: item.modifiedAt / 1_000, seen: seen(item.id), change: change)
    }

    private func wishes(_ content: Int64?, _ marks: Marks) -> [Wish] {
        guard let content else { return [] }
        return marks.all.map { Wish(content: content, mark: $0) }
    }

    private func wishes(ofItem id: Int64) -> [Wish] { wishes(photo(ofItem: id), marks(ofItem: id)) }

    private func change(_ wish: Wish, by difference: Int) {
        let count = (wishes[wish] ?? 0) + difference
        wishes[wish] = count > 0 ? count : nil
    }

    /// Works out what an item has from what happened to it.
    private func marks(ofItem id: Int64) -> Marks {
        var marks = Marks()
        for event in events[id] ?? [] where !event.isUndone {
            switch event.kind {
            case .change(.label(_, let label), _): marks.label = label
            case .change(.rating(_, let rating), _): marks.rating = rating
            case .change(.keyword(let id, true), _): marks.keywords.insert(id)
            case .change(.keyword(let id, false), _): marks.keywords.remove(id)
            case .match(let other):
                marks.label = other.label ?? marks.label
                if other.rating != .unrated { marks.rating = other.rating }
                marks.keywords.formUnion(other.keywords)
            }
        }
        return marks
    }

    /// Remembers a change of the user's. It ends redo.
    private func remember(_ photos: [ChangedPhoto], created: [Keyword] = [], deleted: [Keyword] = []) {
        stepCount += 1
        let step = Step(number: stepCount, photos: photos, created: created, deleted: deleted)
        guard !step.isEmpty else { return }
        undoSteps.append(step)
        redoSteps = []
        for photo in photos {
            let id = photo.itemID
            if let gift = photo.change.gift { give(gift.kind, to: id, seen: photo.seen) }
            _ = expect(photo) {
                events[id, default: []].append(Event(
                    kind: .change(photo.change, step: step.number), photo: self.photo(ofItem: id) ?? 0, seen: photo.seen
                ))
            }
        }
    }

    /// The user is about to give something to an item. Only twins can be other photos than the
    /// catalog thinks.
    private func give(_ kind: MarkKind, to id: Int64, seen: Int64?) {
        guard let item = known[id] else { return }
        let hadNone = marks(ofItem: id) == Marks()
        var dueSince: Int?
        if hadNone, let old = pending.removeValue(forKey: id) {
            settled[old.key] = old.known
            if old.isDue { dueSince = old.dueSince }
        }
        if item.isMissing {
            unread[id] = nil
        } else if hadNone, !isTwin(item), unread[id] == nil {
            unread[id] = stepCount
        }
        guard isTwin(item), pending[id] == nil else { return }
        if hadNone && !item.isMissing || version(of: item) == nil {
            startPending(id, isDue: hadNone && !item.isMissing, firstStep: stepCount, dueSince: dueSince)
        } else if let seen, version(of: item)?.content != seen {
            steps.append("  it had something, so this is for photo \(version(of: item)?.content ?? 0), not \(seen)")
            accepted[.hadALabel, default: [:]][kind, default: 0] += 1
        }
    }

    /// Changes the events of an item, and with them what the user wants and what the last
    /// look saw. Returns whether the item has other marks now.
    private func expect(_ photo: ChangedPhoto, _ changeEvents: () -> Void) -> Bool {
        let id = photo.itemID
        lastSteps[id] = stepCount
        let old = marks(ofItem: id)
        for wish in wishes(ofItem: id) { change(wish, by: -1) }
        changeEvents()
        let new = marks(ofItem: id)
        for wish in wishes(ofItem: id) { change(wish, by: 1) }
        known[id] = known[id]?.withColorLabel(new.label).withStoredRating(new.rating)
        knownKeywords[id] = new.keywords
        return old != new
    }

    /// Opens the catalog anew. chidori forgets what can be undone, which photos it has to read
    /// and how far a check was. What the user gave before stays for good.
    private func quit() throws {
        try lock.withLock {
            look()
            guard problem == nil else { return }
            steps.append("quit")
            for id in pending.keys.sorted() { settle(id, .notRead) }
            unread = [:]
            refusedMatchesBefore = refusedMatches
            library = try library.reopened(batchSize: batchSize, reader: NASReader(maxReads: 1))
            writesSeen = -1
            check = nil
            lostCheck = nil
            window = known
            history = UndoHistory(maxSteps: .max, maxPhotos: .max)
            undoSteps = []
            redoSteps = []
        }
    }

    /// Undoes up to three changes, and usually redoes some of them.
    private func undoAndRedo() {
        lock.withLock {
            for _ in 0..<Int.random(in: 1...3, using: &undoRandom) { takeBack(isRedo: false) }
            for _ in 0..<Int.random(in: 0...3, using: &undoRandom) { takeBack(isRedo: true) }
        }
    }

    /// Undoes or redoes one step. Afterwards, `look` compares every item with what all
    /// other events have given it. A photo with another file by now is left out, and so is
    /// one that has something else than the step wants, because a match brought it.
    private func takeBack(isRedo: Bool) {
        look()
        guard problem == nil else { return }
        let step = isRedo ? redoSteps.popLast() : undoSteps.popLast()
        steps.append("\(isRedo ? "redo" : "undo") for items \(step?.photos.map(\.itemID) ?? [])")
        let result: UndoHistory.Result?
        do {
            let database = library.catalog.database
            result = try isRedo ? history.redo(database.undo) : history.undo(database.undo)
        } catch {
            problem = "undoing failed: \(error)"
            return
        }
        guard let step, let result else {
            if step != nil || result != nil { problem = "there was another number of steps to undo" }
            return
        }
        // Each time belongs to one version of a file that the test wrote, or to twins.
        let unchanged = step.photos.filter { photo in
            known[photo.itemID].map { $0.modifiedAt / 1_000 == photo.time } ?? false
        }
        var kept: Set<Int64> = []
        let restored = unchanged.filter { photo in
            guard let index = events[photo.itemID]?.firstIndex(where: {
                if case .change(photo.change, step.number) = $0.kind { true } else { false }
            }) else {
                problem = "item \(photo.itemID) doesn't know step \(step.number)"
                return false
            }
            if self.photo(ofItem: photo.itemID) == nil { startPending(photo.itemID, isDue: false, firstStep: .max) }
            let before = marks(ofItem: photo.itemID)
            if expect(photo, { events[photo.itemID]?[index].isUndone = !isRedo }) {
                countOtherPhotos(photo.itemID, gettingBack: before)
                return true
            }
            // Something that isn't from this step decides what the item has.
            events[photo.itemID]?[index].isUndone = isRedo
            let now = marks(ofItem: photo.itemID)
            let isAsWanted = switch photo.change {
            case .label(let old, let new): now.label == (isRedo ? new : old)
            case .rating(let old, let new): now.rating == (isRedo ? new : old)
            case .keyword(let id, let isAdded): now.keywords.contains(id) == (isAdded == isRedo)
            }
            if !isAsWanted { kept.insert(photo.itemID) }
            return false
        }
        var inverse = Step(number: step.number, photos: restored)
        inverse.created = step.deleted.map(restore)
        if !step.deleted.isEmpty { restoredLinks += restored.count }
        for created in step.created.reversed() {
            if knownKeywords.values.contains(where: { $0.contains(created.id) })
                || keywords.values.contains(where: { $0.parentID == created.id }) {
                keptKeywords += 1
            } else if let keyword = keywords.removeValue(forKey: created.id) {
                inverse.deleted.insert(keyword, at: 0)
                undoneKeywords += 1
            }
        }
        if !inverse.isEmpty {
            if isRedo { undoSteps.append(inverse) } else { redoSteps.append(inverse) }
        }
        let leftOut = itemIDs(step.photos).count - itemIDs(unchanged).count + kept.count
        let restoredIDs = itemIDs(restored)
        let newNames = zip(step.deleted, inverse.created).filter { $0.name != $1.name }.map(\.1.name)
        if result.undone.leftOutCount != leftOut || result.undone.change.itemIDs != restoredIDs
            || result.undone.newNames.map(\.after) != newNames {
            problem = "undoing says that it did something else: \(result), \(leftOut) left out, \(restored), \(newNames)"
        }
        leftOutPhotos += leftOut
        keptFromMatches += kept.count
        numberedKeywords += newNames.count
        if isRedo { redonePhotos += restoredIDs.count } else { undonePhotos += restoredIDs.count }
        if case .ratings = result.undone.change {
            keptRatings += kept.count
            if isRedo { redoneRatings += restoredIDs.count } else { undoneRatings += restoredIDs.count }
        }
        undoneElsewhere += restoredIDs.count { id in
            known[id].map { $0.isMissing || files[place($0)]?.time != $0.modifiedAt / 1_000 } ?? false
        }
        look()
    }

    /// An item can stand for a twin of the photo that it was when the user gave it something.
    /// Undo doesn't notice that (#592), so one undo is enough: a label is taken away, twins change
    /// places, and the label comes back (`AcceptedTwinCase.undoneAcrossTheSwap`).
    private func countOtherPhotos(_ id: Int64, gettingBack before: Marks) {
        guard let photo = photo(ofItem: id), pending[id] == nil else { return }
        for event in sources(ofItem: id) {
            guard case .change(let change, _) = event.kind, let gift = change.gift else { continue }
            let kind = gift.kind
            if !before.all.contains(gift), settled[event.photo] ?? event.photo != photo {
                steps.append("  item \(id) is photo \(photo) now, but this was for \(settled[event.photo] ?? event.photo)")
                accepted[.undoneAcrossTheSwap, default: [:]][kind, default: 0] += 1
            }
        }
    }

    /// The items of these photos, each once.
    private func itemIDs(_ photos: [ChangedPhoto]) -> [Int64] {
        photos.reduce(into: []) { ids, photo in
            if ids.last != photo.itemID { ids.append(photo.itemID) }
        }
    }

    /// A deleted keyword is there again, with a number if another one has its name now.
    private func restore(_ deleted: Keyword) -> Keyword {
        let taken = Set(keywords.values.filter { $0.parentID == deleted.parentID }.map(\.name.text))
        var name = deleted.name.text
        var number = 2
        while taken.contains(name) {
            name = "\(deleted.name.text) \(number)"
            number += 1
        }
        let keyword = Keyword(id: deleted.id, parentID: deleted.parentID, name: (try? KeywordName(name)) ?? deleted.name)
        keywords[keyword.id] = keyword
        return keyword
    }

    /// Marks a photo that was found again but not yet matched with its missing item, if
    /// the window shows it already. Otherwise two items with labels, ratings or keywords would
    /// rarely be matched. Like `changeKeyword`, it leaves the window as it is: a fresh
    /// one would hide what the catalog does with labels for outdated photos.
    private func markFoundPhoto() {
        lock.withLock {
            look()
            let missing = Set(known.values.filter { $0.isMissing && isMarked($0) }.compactMap { version(of: $0)?.content })
            let found = known.values.filter { item in
                !item.isMissing && item.isProvisional && window[item.id] != nil
                    && version(of: item).map { missing.contains($0.content) } ?? false
            }
            guard problem == nil, let id = found.map(\.id).sorted().randomElement(using: &keywordRandom) else { return }
            markSomehow(id, Int.random(in: 0..<3, using: &keywordRandom))
        }
    }

    /// Moves a photo with a label, rating or keywords, and marks the new item before chidori
    /// recognizes the photo. Then it undoes all of that. Steps in random order rarely do
    /// this, but only so do two labels or ratings stop a match, or does a keyword stay that got the
    /// name of a deleted one.
    private func markMovedPhoto() async throws {
        let present = known.values.filter {
            isMarked($0) && $0.contentFingerprint != nil && isSame(files[place($0)], version(of: $0))
        }
        guard let old = present.sorted(by: { $0.id < $1.id }).randomElement(using: &moveRandom),
              let file = files[place(old)] else { return }
        let target = folders.randomElement(using: &moveRandom)! + "/found\(nextTime).jpg"
        steps.append("move \(place(old)) to \(target)")
        delete(place(old))
        put(file, target)
        try await rescanFolder(.folderOpen, folder(of: target))
        look()
        // Only one of them is present, or chance would decide which one of several it is.
        guard let new = known.values.first(where: { !$0.isMissing && place($0) == target }), new.id != old.id else { return }
        window[new.id] = new
        let countBefore = undoSteps.count
        if Bool.random(using: &moveRandom) { label(new.id) }
        if Bool.random(using: &moveRandom) { rate(new.id) }
        if Bool.random(using: &moveRandom), let path = deleteKeyword() { changeKeyword(new.id, adding: path) }
        try await rescan(limit: 50_000, interrupted: false)
        look()
        if let old = known[old.id], let new = known[new.id], old.isMissing,
           old.rating != .unrated, new.rating != .unrated, old.rating != new.rating,
           old.colorLabel == nil || new.colorLabel == nil || old.colorLabel == new.colorLabel {
            ratingConflicts += 1
        }
        while undoSteps.count > countBefore, problem == nil { takeBack(isRedo: false) }
        for _ in 0..<Int.random(in: 0...3, using: &moveRandom) { takeBack(isRedo: true) }
    }

    /// The keywords on a path, from the top, as far as they exist.
    private func existing(_ path: [String]) -> [Keyword] {
        var found: [Keyword] = []
        for name in path {
            guard let next = keywords.values.first(where: {
                $0.parentID == found.last?.id && $0.name.text == name
            }) else { break }
            found.append(next)
        }
        return found
    }

    /// Adds one of three keywords to up to three photos that the window shows, or
    /// removes it. If one of them isn't the same photo anymore, nothing may change.
    /// - Parameters:
    ///   - chosen: One of the photos, or nil for any.
    ///   - newPath: The keyword to add, or nil to add or remove any.
    private func changeKeyword(_ chosen: Int64? = nil, adding newPath: [String]? = nil) {
        lock.withLock {
            look()
            guard problem == nil, !window.isEmpty else { return }
            let count = Int.random(in: 1...3, using: &keywordRandom)
            let others = window.keys.sorted().filter { $0 != chosen }.shuffled(using: &keywordRandom)
            let shown = ((chosen.map { [$0] } ?? []) + others).prefix(count).compactMap { window[$0] }
            let path = newPath ?? [["Rome"], ["Italy"], ["Italy", "Rome"]].randomElement(using: &keywordRandom)!
            let isAdded = newPath != nil || Int.random(in: 0..<3, using: &keywordRandom) > 0
            steps.append("\(isAdded ? "add" : "remove") \(path) for items \(shown.map(\.id))")
            do {
                let found = existing(path)
                let change: KeywordChange
                if isAdded {
                    let names = try path.map { try KeywordName($0) }
                    let choice = KeywordChoice.new(KeywordPath(names[0], Array(names.dropFirst())), inside: nil)
                    change = try library.keywords.add([choice], to: shown)
                } else {
                    guard found.count == path.count, let keyword = found.last else { return }
                    change = try library.keywords.remove(keyword.id, from: shown)
                }
                if isAdded, let photo = change.photos.last { markedID = photo.itemID }
                // Each new one is inside the one before, with an ID that no other ever had.
                let onPath = found + change.newKeywords
                guard let id = onPath.last?.id, onPath.map(\.name.text) == path,
                      onPath.dropFirst().map(\.parentID) == onPath.dropLast().map(\.id),
                      change.newKeywords.allSatisfy({ $0.id > newestKeywordID }) else {
                    problem = "the new keywords are wrong: \(change)"
                    return
                }
                for keyword in change.newKeywords {
                    keywords[keyword.id] = keyword
                    newestKeywordID = keyword.id
                }
                // What can't be decoded gets none, but can lose what it has.
                let reached = shown.filter { !isAdded || canGetKeywords($0) }
                filesLeftOut += change.leftOutCount
                if change.leftOutCount != shown.count - reached.count {
                    problem = "the change left out other files: \(change)"
                }
                let expected = reached.filter { knownKeywords[$0.id, default: []].contains(id) != isAdded }
                if Set(change.photos.map(\.itemID)) != Set(expected.map(\.id)) {
                    problem = "the change says that it did something else: \(change)"
                }
                let photos = expected.map { changed($0, .keyword(id, isAdded: isAdded)) }
                remember(photos, created: change.newKeywords)
                history.record(isAdded ? .addKeywords(count: 1) : .removeKeyword, .keywords(change))
            } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
                steps.append("  refused")
                keywordRefusals += 1
                if shown.allSatisfy({ item in
                    known[item.id].map { place($0) == place(item) && $0.modifiedAt == item.modifiedAt } ?? false
                }) {
                    problem = "a keyword for unchanged photos was refused"
                }
                look()
                return
            } catch CatalogError.noItemCanGetKeywords {
                steps.append("  refused, because none can be decoded")
                filesLeftOut += shown.count
                if !isAdded || shown.contains(where: canGetKeywords) {
                    problem = "a keyword for a photo that can be decoded was refused"
                }
                look()
                return
            } catch {
                problem = "changing keywords failed: \(error)"
                return
            }
            look()
        }
    }

    /// As the catalog has it now. The window can still take it for a photo.
    private func canGetKeywords(_ shown: MediaItem) -> Bool { known[shown.id]?.canGetKeywords == true }

    /// Deletes a keyword with those inside it, which takes them away from all photos,
    /// whatever the window shows. Returns its name after the one that it was in.
    @discardableResult
    private func deleteKeyword() -> [String]? {
        lock.withLock {
            look()
            guard problem == nil, let id = keywords.keys.sorted().randomElement(using: &deletionRandom),
                  let keyword = keywords[id] else {
                return nil
            }
            let parent = keyword.parentID.flatMap { keywords[$0] }
            // There are only two levels.
            let branch = [keyword] + keywords.values.filter { $0.parentID == id }.sorted { $0.id < $1.id }
            steps.append("delete the keywords \(branch.map(\.name.text))")
            do {
                let photos = known.values.sorted { $0.id < $1.id }.flatMap { item in
                    branch.filter { knownKeywords[item.id, default: []].contains($0.id) }.map { keyword in
                        changed(item, .keyword(keyword.id, isAdded: false))
                    }
                }
                let size = try library.keywords.deletionSize(of: id)
                let change = try library.keywords.delete(id)
                if change.photos.map(\.itemID) != itemIDs(photos) || change.deletedKeywords != branch
                    || size != KeywordDeletionSize(keywordCount: branch.count, photoCount: itemIDs(photos).count) {
                    problem = "deleting says that it did something else: \(size), \(change)"
                }
                for keyword in branch { keywords[keyword.id] = nil }
                remember(photos, deleted: branch)
                deletedLinks += photos.count
                history.record(.deleteKeyword, .keywords(change))
            } catch {
                problem = "deleting a keyword failed: \(error)"
                return nil
            }
            look()
            return [parent, keyword].compactMap { $0?.name.text }
        }
    }

    /// The file that an item describes. Its time says which one the test wrote, or for twins its time and what
    /// the test served when the item was read. Nil for a twin that wasn't read yet.
    private func version(of item: MediaItem) -> File? { version(of: item, photos) }

    /// The same for an item from the look before.
    private func earlierVersion(of item: MediaItem) -> File? { version(of: item, photosBefore) }

    private func version(of item: MediaItem, _ photos: [Int64: Int64]) -> File? {
        let files = versions[item.modifiedAt / 1_000] ?? []
        return files.count < 2 ? files.first : files.first { $0.content == photos[item.id] }
    }

    /// Works out which photo each item stands for. The catalog learns that only by reading the file in the
    /// item's place, or from a new item there that a match has removed. So nothing else can be right,
    /// whatever fingerprint it has saved.
    private func followReads(from before: [Int64: MediaItem]) {
        photosBefore = photos
        photos = [:]
        var removed: [String: [Int64]] = [:]
        for (id, old) in before where known[id] == nil {
            if let photo = photosBefore[id] { removed[place(old), default: []].append(photo) }
        }
        for item in known.values {
            guard let fingerprint = item.contentFingerprint else { continue }
            let old = before[item.id]
            let photo = photosBefore[item.id]
            let place = place(item)
            let isInPlace = old.map { self.place($0) == place } ?? false
            if let old, let photo, isInRenamedFolder(item, since: old), old.contentFingerprint == fingerprint {
                photos[item.id] = photo
                continue
            }
            if let photo, isInPlace, old?.contentFingerprint == fingerprint {
                photos[item.id] = photo
                continue
            }
            let served = reads[place, default: []] + removed[place, default: []]
            guard let read = served.last(where: { isFingerprint(fingerprint, of: $0) }) else {
                problem = "item \(item.id) at \(place) has a fingerprint that wasn't read there, only \(served)"
                return
            }
            if let photo, old != nil, !isInPlace, photo != read {
                problem = "item \(item.id) is photo \(photo), but was matched with photo \(read) at \(place)"
            }
            photos[item.id] = read
            everKnown.insert(read)
        }
    }

    private func noteRead(_ file: File, at place: String) {
        reads[place, default: []].append(file.content)
        allReads[place, default: []].insert(file.content)
    }

    /// Whether chidori gave the item's folder another name, or one above it, and left the item in it.
    private func isInRenamedFolder(_ item: MediaItem, since old: MediaItem) -> Bool {
        item.folderID == old.folderID && place(item) != place(old) && lastPart(of: place(item)) == lastPart(of: place(old))
            && item.modifiedAt == old.modifiedAt && item.fileSize == old.fileSize
    }

    /// Counts the folders that got their new names. Everything in them is where it was, so nothing else would notice
    /// if a photo with a label, rating or keywords was never read in the new place.
    private func followNewNames(from before: [Int64: MediaItem]) {
        let renamed = known.values.filter { item in before[item.id].map { isInRenamedFolder(item, since: $0) } ?? false }
        guard !renamed.isEmpty else { return }
        recognizedRenames += 1
        let marked = renamed.filter { isMarked($0) && !$0.isMissing }
        if !marked.isEmpty { recognizedRenamesWithMarks += 1 }
        for item in marked {
            guard let old = before[item.id], let photo = photos[item.id],
                  allReads[place(item), default: []].contains(photo) else {
                problem = "item \(item.id) is at \(place(item)) because its folder was renamed, but nobody has read it there"
                return
            }
            if fileChanges[place(old)] == changesAtActionStart[place(old)], files[place(old)]?.content == photo {
                problem = "the folder of item \(item.id) was renamed, but its photo \(photo) still is at \(place(old))"
            }
        }
    }

    private func isFingerprint(_ fingerprint: ContentFingerprint, of content: Int64) -> Bool {
        let file = File(content: content, time: 0)
        return fingerprint.fileSize == size(file) && fingerprint.sha256.first == digit(file)
    }

    // MARK: - Rescans and index jobs

    private func rescanFolder(_ policy: RescanPolicy, _ path: String? = nil) async throws {
        let indexed = try library.catalog.database.folders().filter {
            $0.indexState == .indexed && !$0.isMissing && (path == nil || $0.path.displayPath.lowercased() == path)
        }
        guard let folder = indexed.randomElement(using: &random) else { return }
        steps.append("rescan \(folder.path.displayPath), \(policy)")
        await watch(interrupted: false) { [library] in
            _ = try await library.indexer.rescanFolder(folder.id, policy: policy)
        }
    }

    /// Checks one or two folders with everything inside them. Often it is interrupted, and goes on
    /// after a while or not at all.
    private func checkFolders() async throws {
        let all = try library.catalog.database.folders().filter { !$0.isRoot }
        let chosen = Array(all.shuffled(using: &folderRandom).prefix(Int.random(in: 1...2, using: &folderRandom)))
        guard !chosen.isEmpty else { return }
        steps.append("check \(chosen.map(\.path.displayPath))")
        folderCheck = ScheduledRescan(ofFolders: chosen.map(\.id))
        for _ in 0..<3 where problem == nil {
            look()
            let movesBefore = moves + keywordMoves + ratingMoves
            await watch(interrupted: Int.random(in: 0..<3, using: &folderRandom) == 0) { [self] in
                guard var check = lock.withLock({ folderCheck }) else { return }
                defer { lock.withLock { folderCheck = check } }
                try await library.indexer.rescanScheduledFolders(&check)
            }
            look()
            folderCheckMoves += moves + keywordMoves + ratingMoves - movesBefore
            // As in the app, one that failed for another reason doesn't go on.
            guard lastEnding == .stop || lastEnding == .disconnect, Bool.random(using: &folderRandom) else { return }
            // The user goes on meanwhile.
            transfer(isCopy: false, refill: true)
        }
    }

    /// What the app does after a label or a new keyword. The photo can be replaced meanwhile.
    private func readFingerprintOfMarkedItem() async throws {
        guard let id = markedID else { return }
        func hasFingerprint() throws -> Bool {
            try library.catalog.database.mediaItems(ids: [id]).first?.contentFingerprint != nil
        }
        let hadOne = try hasFingerprint()
        let isRefused = Int.random(in: 0..<3, using: &saveRandom) == 0
        steps.append("read the fingerprint of item \(id)\(isRefused ? ", refused once" : "")")
        look()
        let takenBefore = takenPhotos
        if isRefused { library.catalog.writer.setMediaFailure(.storageFailure, times: 1) }
        let place = known[id].map(place) ?? ""
        let changesBefore = fileChanges[place]
        let isDone = await watch(interrupted: false) { [library] in
            await library.indexer.readFingerprints(ofItems: [id])
            await library.indexer.waitForFingerprints()
        }
        if try !hadOne && hasFingerprint() { earlyFingerprints += 1 }
        look()
        if isRefused { takenAfterRefusal += takenPhotos - takenBefore }
        unread[id] = nil
        // Nothing is due anymore. If another photo was there, the item has to have taken it.
        guard problem == nil, let item = pending[id], let now = known[id] else { return }
        let others = known.values.contains { $0.id != id && $0.modifiedAt / 1_000 == now.modifiedAt / 1_000 }
        let read = reads[place]
        if !isDone || now.isMissing || changesBefore != fileChanges[place] || read == nil && others {
            settle(id, read?.last == item.known ? .samePhoto : .notRead)
        } else if files[place]?.content == item.known {
            settle(id, .samePhoto)
        } else if !others {
            settle(id, .catalogKnowsNoTwin)
        } else if hasOlderMarks(id, than: item) {
            settle(id, .hasOlderMarks)
        } else if item.known != nil {
            problem = "item \(id) didn't take the photo that was read in its place"
        }
    }

    /// What happened during checks so that a label may have to wait for the next one. After a folder was expanded while
    /// folders in it were compared, those wait.
    private var disturbances: Int {
        replacements + twinChanges + folderChanges + changesWhileListing + expansionsWhileComparing
    }

    private func rescan(limit: Int, interrupted: Bool, atListing listing: Int? = nil) async throws {
        steps.append("rescan everything, limit \(limit)")
        // An interrupted check goes on later, as in the app, also after changes.
        let isNew = check == nil
        if isNew || limit != 50_000 { startCheck(limit: limit) }
        look()
        // A folder that waits for an index job isn't checked.
        let isWhole = try isNew && looksEverywhere && limit == 50_000 && check?.isDaily == true
            && library.catalog.database.activeIndexJob() == nil
        let marked = !isWhole ? [] : known.values.filter { item in
            isMarked(item) && item.contentFingerprint != nil && hasTwin(item)
        }
        let disturbancesBefore = disturbances
        let stepBefore = stepCount
        let isDone = await goOnWithCheck(interrupted: interrupted, atListing: listing)
        // Matching decides nothing about a size while a new photo of it has no fingerprint. Such a
        // photo can be left to the reading, and then the twins of its size are too.
        look()
        let waitingSizes = Set(known.values.filter {
            $0.isProvisional && !$0.isMissing && $0.contentFingerprint == nil
        }.map(\.fileSize))
        let waiting = marked.filter { waitingSizes.contains($0.fileSize) }.map(\.id)
        if isDone, disturbancesBefore == disturbances {
            if isWhole { countUnnoticed(stepBefore: stepBefore) }
            expectInPlace(Set(marked.map(\.id)).subtracting(waiting), stepBefore: stepBefore)
        }
        try expectFollowed(stepBefore: stepBefore)
        guard isOver, let finished = check else { return }
        guard finished.looksForChanges else {
            check = nil
            return
        }
        // Minutes later, chidori reads what the check left. That can be interrupted too, and then
        // the next step of this kind goes on with it.
        steps.append("read what is left")
        check = ScheduledRescan(readingWhatIsLeftAfter: finished, hashingLimit: limit)
        look()
        let isRead = await goOnWithCheck(interrupted: interrupted)
        if isDone, isRead, disturbancesBefore == disturbances {
            expectInPlace(Set(waiting), stepBefore: stepBefore)
        }
        if isOver { check = nil }
    }

    /// Starts a check of all folders, or goes on with the one that hasn't finished, as chidori does
    /// after an outage or quitting.
    private func startCheck(limit: Int) {
        looksEverywhere = checkStart == nil
        if !looksEverywhere {
            steps.append("  since \(checkStart ?? 0)")
            checksGoneOn[lostCheck == nil ? "quitting" : "an outage", default: 0] += 1
        }
        let isDaily = !tellsFolderTimes || Int.random(in: 0..<3, using: &timeRandom) > 0
        check = ScheduledRescan(goingOnSince: checkStart, with: lostCheck, isDaily: isDaily, hashingLimit: limit)
        if lostCheck == nil {
            changesAtCheckStart = fileChanges
            unknownPaths = []
        }
        lostCheck = nil
        if checkStart == nil { checkStart = library.clock.nowMilliseconds() }
        library.clock.advance(by: 1)
    }

    /// How many folders said another time when a check asked them again, and then had a photo looked up that it
    /// hadn't looked up yet, before the next match or listing. After those, there are other reasons to look.
    private func countLookedUpAfterAll(
        _ questions: ArraySlice<FakeNAS.FolderQuestion>, lookups: ArraySlice<String>
    ) -> Int {
        var firstTimes: [String: Int64?] = [:]
        var found: Set<String> = []
        for question in questions {
            guard let first = firstTimes[question.folder] else {
                firstTimes[question.folder] = question.time
                continue
            }
            guard first != question.time else { continue }
            let before = Set(lookups[..<question.lookupCount])
            let end = lookupCounts.first { $0 >= question.lookupCount } ?? lookups.endIndex
            if lookups[question.lookupCount..<end].contains(where: {
                folder(of: $0) == question.folder && !before.contains($0)
            }) {
                found.insert(question.folder)
            }
        }
        return found.count
    }

    /// Returns whether it ended by itself.
    private func goOnWithCheck(interrupted: Bool, atListing listing: Int? = nil) async -> Bool {
        let isDone = await watch(interrupted: interrupted, atListing: listing) { [self] in
            var check = lock.withLock { self.check } ?? ScheduledRescan()
            defer { lock.withLock { self.check = check } }
            let (asked, listed) = (library.nas.foldersAsked.count, library.nas.listings.count)
            let lookedUp = library.nas.lookups.count
            lock.withLock { lookupCounts = [] }
            defer {
                let questions = library.nas.folderQuestions[asked...]
                let names = Set(questions.map(\.folder))
                let count = names.subtracting(library.nas.listings[listed...]).count
                lock.withLock {
                    foldersLeftOut += count
                    foldersAskedAgain += questions.count - names.count
                    foldersLookedUpAfterAll += countLookedUpAfterAll(
                        questions, lookups: library.nas.lookups[lookedUp...]
                    )
                }
            }
            // As in the app, which shows what this found before the rest.
            try await library.indexer.checkChangedFolders(&check)
            try await library.indexer.rescanScheduledFolders(&check)
        }
        guard let last = check else { return isDone }
        if isOver, last.looksForChanges { checkStart = nil }
        switch lastEnding {
        case nil:
            break
        case .stop:
            // It made way. The next step goes on with the same one.
            checksGoneOn["making way", default: 0] += 1
        case .disconnect:
            if last.looksForChanges { (check, lostCheck) = (nil, last) } else {
                check = ScheduledRescan(readingWhatIsLeftAfter: last)
            }
        case .failedWrite:
            // The next one starts a day later.
            check = nil
        }
        return isDone
    }

    /// Interrupts a check up to three times and goes on with it, while photos with twins move and I open
    /// folders. Steps in random order rarely do that.
    private func checkInParts() async throws {
        if Bool.random(using: &checkRandom) { moveToPlaceOfTwin() }
        for _ in 0..<Int.random(in: 1...3, using: &checkRandom) where problem == nil {
            try await rescan(limit: 50_000, interrupted: true, atListing: Int.random(in: 1...4, using: &checkRandom))
            if Int.random(in: 0..<3, using: &checkRandom) == 0 { moveToPlaceOfTwin() }
            look()
            let left = known.values.filter { isMarked($0) && !$0.isMissing && files[place($0)] == nil }
            if let item = left.sorted(by: { $0.id < $1.id }).randomElement(using: &checkRandom),
               Bool.random(using: &checkRandom) {
                try await rescanFolder(.folderOpen, folder(of: place(item)))
            }
            if Int.random(in: 0..<3, using: &checkRandom) == 0 { try quit() }
        }
        if problem == nil { try await rescan(limit: 50_000, interrupted: false) }
    }

    /// Moves a photo with a label, rating or keywords to the place of a twin without any.
    private func moveToPlaceOfTwin() {
        look()
        let present = known.values.filter { !$0.isMissing && isTwin($0) }.sorted { $0.id < $1.id }
        let marked = present.filter { isMarked($0) && files[place($0)]?.time == $0.modifiedAt / 1_000 }
        guard problem == nil, let item = marked.randomElement(using: &checkRandom), let file = files[place(item)],
              let twin = present.filter({ other in
                  !isMarked(other) && folder(of: place(other)) != folder(of: place(item))
                      && files[place(other)]?.time == file.time
              }).randomElement(using: &checkRandom) else { return }
        steps.append("twin \(place(item)) takes the place of \(place(twin))")
        twinChanges += 1
        markedTwinChanges += 1
        delete(place(item))
        put(file, place(twin))
    }

    private func index(interrupted: Bool) async throws {
        steps.append("index everything")
        await watch(interrupted: interrupted) { [library] in
            // An interrupted job is resumed instead.
            _ = try? queueEverything(library.catalog)
            _ = try await library.indexer.runNextJob()
        }
    }

    /// Runs `action`, and lets the user label photos and change keywords in between.
    /// Returns whether the action ended by itself, and every file could be looked up.
    /// - Parameter listing: The number of the listing during which it is interrupted, or nil if that
    ///   happens while it reads a file.
    @discardableResult
    private func watch(
        interrupted: Bool, atListing listing: Int? = nil, _ action: @escaping @Sendable () async throws -> Void
    ) async -> Bool {
        let ending = interrupted ? Ending.allCases.randomElement(using: &random) : nil
        callsUntilEnding = Int.random(in: 1...8, using: &random)
        look()
        reads = [:]
        changesAtActionStart = fileChanges
        stepAtActionStart = stepCount
        let labelChance = Int.random(in: 0...3, using: &random)
        // Sometimes one file can't be looked up.
        let unknownPath = Int.random(in: 0..<5, using: &random) == 0 ? somePath() : nil
        if let unknownPath {
            steps.append("  no lookup of \(unknownPath)")
            unknownPaths.insert(unknownPath)
            library.nas.failLookup(of: spelled(unknownPath), .permissionDenied)
        }
        /// Returns whether the action has to end here.
        let between: @Sendable () -> Bool = { [self] in
            lock.withLock {
                look()
                if Int.random(in: 0..<10, using: &random) < labelChance { label() }
                if Int.random(in: 0..<10, using: &keywordRandom) < labelChance { changeKeyword() }
                if Int.random(in: 0..<10, using: &ratingRandom) < labelChance { rate() }
                if Int.random(in: 0..<30, using: &undoRandom) < labelChance { undoAndRedo() }
                callsUntilEnding -= 1
                guard callsUntilEnding == 0, let ending else { return false }
                steps.append("  \(ending)")
                if ending == .failedWrite {
                    library.catalog.writer.setMediaFailure(.storageFailure)
                }
                return true
            }
        }
        library.catalog.writer.setBeforeMatch { [self] in
            lock.withLock { lookupCounts.append(library.nas.lookups.count) }
            markAtMatch()
            _ = between()
        }
        library.nas.setBeforeMetadata { [self] in
            replaceWhileChecked($0)
            _ = between()
        }
        library.catalog.writer.setMissingSteps(of: Int.random(in: 1...3, using: &missingRandom)) { [self] in
            try lock.withLock {
                // Whatever is saved by now has to be right, as if chidori quit here.
                look()
                guard let ending, callsUntilEnding > 0, Int.random(in: 0..<6, using: &missingRandom) == 0 else { return }
                steps.append("  \(ending) while a folder goes missing")
                endingsWhileMissing += 1
                // It ends only once.
                callsUntilEnding = 0
                switch ending {
                case .stop: runningAction?.cancel()
                case .disconnect: library.nas.setConnected(false)
                case .failedWrite: throw CatalogError.storageFailure
                }
            }
        }
        library.nas.setAfterReading { [self] name in
            defer { expandMeanwhile(reading: name) }
            lock.withLock {
                if let file = files[name.lowercased()] { noteRead(file, at: name.lowercased()) }
            }
            replaceWhileChecked(name)
        }
        library.nas.setBeforeHash { [self] in
            replaceWhileChecked($0)
            guard between() else { return }
            switch ending {
            case .stop: throw CancellationError()
            case .disconnect: throw ContentHashingError.unavailable
            case .failedWrite, nil: break
            }
        }
        library.nas.setBeforeFolderTime { [self] in changeWhileListed(asking: $0) }
        library.nas.setAfterListing { [self] name in
            changeWhileListed()
            expandMeanwhile(reading: name)
        }
        if let ending, let listing {
            listingsUntilEnding = listing
            library.nas.setAfterListing { [self] name in
                changeWhileListed()
                expandMeanwhile(reading: name)
                lock.withLock {
                    listingsUntilEnding -= 1
                    guard listingsUntilEnding == 0 else { return }
                    steps.append("  \(ending) after listing \(name)")
                    switch ending {
                    case .stop: runningAction?.cancel()
                    case .disconnect: library.nas.setConnected(false)
                    case .failedWrite: library.catalog.writer.setMediaFailure(.storageFailure)
                    }
                }
            }
        }
        var isDone = unknownPath == nil
        (lastEnding, isOver) = (nil, true)
        // The first listing waits for the lock, so it finds the action.
        let task = lock.withLock {
            let task = Task { try await action() }
            runningAction = task
            return task
        }
        do {
            try await task.value
        } catch {
            isDone = false
            (lastEnding, isOver) = (ending, false)
            if !interrupted { steps.append("  ended with \(error)") }
        }
        library.nas.setAfterListing(nil)
        library.nas.setBeforeFolderTime(nil)
        library.nas.setConnected(true)
        library.catalog.writer.setBeforeMatch(nil)
        library.catalog.writer.setMediaFailure(nil)
        library.catalog.writer.setMissingSteps(of: .max)
        library.nas.setBeforeMetadata(nil)
        library.nas.setBeforeHash(nil)
        library.nas.setAfterReading(nil)
        if let unknownPath { library.nas.failLookup(of: spelled(unknownPath), nil) }
        return isDone
    }

    // MARK: - Comparing

    /// Compares the catalog with what the user wants, unless both are as they were at the
    /// last look: that finds nothing new, and is so in two of three calls. SQLite counts
    /// every row that is written, in all tables and also in writes that are taken back.
    private func look() {
        lock.withLock {
            guard problem == nil else { return }
            do {
                let writes = try library.catalog.database.dbQueue.unsafeRead { $0.totalChangesCount }
                guard expectsChange || writes != writesSeen else { return }
                let before = known
                let keywordsBefore = knownKeywords
                // The photo in Other is only there for connection checks.
                known = Dictionary(uniqueKeysWithValues: try readItems()
                    .filter { !place($0).hasPrefix("library/other/") }.map { ($0.id, $0) })
                try readKeywords()
                followReads(from: before)
                followNewNames(from: before)
                guard problem == nil else { return }
                followUnread(from: before)
                followPending(from: before)
                followMatches(from: before)
                guard problem == nil else { return }
                var found: [Wish: Int] = [:]
                for item in known.values {
                    if item.contentFingerprint == nil, !isMarked(item), isTwin(item) {
                        continue
                    }
                    // Twins have the same size.
                    guard let file = version(of: item) ?? versions[item.modifiedAt / 1_000]?.first,
                          item.fileSize == size(file) else {
                        problem = "unknown file: \(item)"
                        return
                    }
                    if let hash = item.contentFingerprint,
                       hash != (try fingerprint(digit(file), size: size(file))) {
                        problem = "another photo's fingerprint: \(item)"
                    }
                    let keywords = knownKeywords[item.id] ?? []
                    if marks(ofItem: item.id) != Marks(label: item.colorLabel, rating: item.rating, keywords: keywords) {
                        problem = "item \(item.id) has \(item.colorLabel?.rawValue ?? "none") \(item.rating) \(keywords), "
                            + "but was given \(marks(ofItem: item.id))"
                        return
                    }
                    if isMarked(item), photo(ofItem: item.id) == nil {
                        problem = "nobody knows which photo item \(item.id) is"
                    }
                    for wish in wishes(ofItem: item.id) { found[wish, default: 0] += 1 }
                    if item.hasKeywords != !keywords.isEmpty {
                        problem = "item \(item.id) is wrong about whether it has keywords"
                    }
                    guard let old = before[item.id] else { continue }
                    if old.isMissing, !item.isMissing, place(old) == place(item) { expectReturned(old, among: before) }
                    // The user's own changes are already in `known`, so an item only
                    // ever gets more.
                    let hadKeywords = keywordsBefore[item.id] ?? []
                    if !hadKeywords.isSubset(of: keywords) || old.colorLabel != nil && old.colorLabel != item.colorLabel
                        || old.rating != .unrated && old.rating != item.rating {
                        problem = "item \(item.id) lost a label, rating or keyword"
                    }
                    if !hadKeywords.isEmpty, hadKeywords != keywords { combinations += 1 }
                    let isOnlyRated = item.colorLabel == nil && keywords.isEmpty
                    // One whose folder got another name is no match (`followNewNames`).
                    if place(old) != place(item), !isInRenamedFolder(item, since: old) {
                        if isMarked(item) { expectGone(from: old) }
                        if item.colorLabel != nil { moves += 1 }
                        if !keywords.isEmpty { keywordMoves += 1 }
                        if item.rating != .unrated {
                            ratingMoves += 1
                            if isOnlyRated { onlyRatedMoves += 1 }
                            if item.rating == .rejected { rejectedMoves += 1 }
                        }
                    }
                    if !old.isMissing, item.isMissing, files[place(item)] != nil {
                        if item.colorLabel != nil { departures += 1 }
                        if !keywords.isEmpty { keywordDepartures += 1 }
                        if item.rating != .unrated {
                            ratingDepartures += 1
                            if isOnlyRated { onlyRatedDepartures += 1 }
                            if item.rating == .rejected { rejectedDepartures += 1 }
                        }
                    }
                }
                for (wish, count) in found where count > wishes[wish] ?? 0 {
                    problem = "photo \(wish.content) got \(wish.mark), which nobody gave it"
                }
                for wish in wishes.keys where found[wish] == nil {
                    problem = "photo \(wish.content) lost \(wish.mark)"
                }
                wishes = found
                writesSeen = writes
                expectsChange = false
            } catch {
                problem = "\(error)"
            }
        }
    }

    /// The item that took the place of one that is gone, because both are the same photo. Missing
    /// ones can have been there before. The right one is there now, or it is missing again already.
    private func successor(of old: MediaItem, from before: [Int64: MediaItem]) -> MediaItem? {
        func rank(_ item: MediaItem) -> Int {
            !item.isMissing ? 0 : before[item.id].map(place) != place(old) ? 1 : 2
        }
        return known.values.filter {
            place($0) == place(old) && $0.modifiedAt / 1_000 == old.modifiedAt / 1_000
                && (earlierVersion(of: old) == nil || isSame(version(of: $0), earlierVersion(of: old)))
        }.min { rank($0) < rank($1) }
    }

    /// Gives the marks of items that are gone to the items that took their places. Only a
    /// match may remove an item with marks, and only for the same photo.
    private func followMatches(from before: [Int64: MediaItem]) {
        for (id, old) in before where known[id] == nil {
            let marks = marks(ofItem: id)
            events[id] = nil
            guard marks != Marks() else { continue }
            guard let item = successor(of: old, from: before) else {
                problem = "item \(id) is gone with \(marks)"
                return
            }
            if let other = pending[item.id] {
                for wish in wishes(version(of: item)?.content, marks) { change(wish, by: -1) }
                for wish in wishes(other.key, marks) { change(wish, by: 1) }
            }
            events[item.id, default: []].append(Event(kind: .match(marks), photo: photo(ofItem: item.id) ?? 0))
        }
    }

    /// Reads all items at once, and decodes only those whose row or folder is another one than at
    /// the last look. Decoding all of them took a third of the test's time.
    private func readItems() throws -> [MediaItem] {
        try library.catalog.database.read { db in
            let folders = Dictionary(uniqueKeysWithValues: try CatalogDatabase.fetchFolders(db).map { ($0.id, $0) })
            let items = "SELECT \(CatalogDatabase.mediaItemColumns) FROM media_items"
            // Whatever columns there are, so that a new one can't be forgotten here. `quote` tells
            // NULL from an empty text, and a text from a number.
            let row = try db.makeStatement(sql: items).columnNames.map { "quote(\($0))" }.joined(separator: " || ',' || ")
            let before = decodedItems
            decodedItems = [:]
            for stored in try Row.fetchAll(db, sql: "SELECT id, folder_id, \(row) FROM (\(items))") {
                let (id, folder, text): (Int64, Folder?, String) = (stored[0], folders[stored[1]], stored[2])
                if let same = before[id], same.row == text, same.folder == folder {
                    decodedItems[id] = same
                    continue
                }
                var known = folders
                let item = try Row.fetchOne(db, sql: "\(items) WHERE id = ?", arguments: [id])
                    .map { try CatalogDatabase.decodeMediaItem($0, db, folders: &known) }
                decodedItems[id] = DecodedItem(row: text, folder: folder, item: try #require(item))
            }
            return decodedItems.values.map(\.item)
        }
    }

    /// Reads all links from the table itself, also those of items that are gone.
    private func readKeywords() throws {
        let links = try library.catalog.database.read { db in
            try Row.fetchAll(db, sql: "SELECT item_id, keyword_id FROM media_item_keywords")
                .map { ($0[0] as Int64, $0[1] as Int64) }
        }
        knownKeywords = links.reduce(into: [:]) { $0[$1.0, default: []].insert($1.1) }
        if knownKeywords.keys.contains(where: { known[$0] == nil }) {
            problem = "an item that doesn't exist has keywords"
        }
        // Each has its ID, name and place, and a refused change mustn't leave a new one.
        if try Set(library.keywords.all().keywords) != Set(keywords.values) {
            problem = "there are other keywords than the user created"
        }
    }
}

/// `CHIDORI_RANDOM_SEEDS=3000 just test --filter randomChanges` tries more, and with
/// `CHIDORI_RANDOM_FIRST_SEED=17 CHIDORI_RANDOM_SEEDS=1` it repeats one of them.
private let seedCount = ProcessInfo.processInfo.environment["CHIDORI_RANDOM_SEEDS"].flatMap(UInt64.init) ?? 150
private let firstSeed = ProcessInfo.processInfo.environment["CHIDORI_RANDOM_FIRST_SEED"].flatMap(UInt64.init) ?? 1

// Every seed is one fixed series of steps, so a failure can be repeated.
@Test func randomChangesNeverMisplaceOrLoseALabelRatingOrKeyword() async throws {
    let results = try await withThrowingTaskGroup(of: RandomLibrary.self) { group in
        for seed in firstSeed..<firstSeed + seedCount {
            group.addTask {
                let library = try RandomLibrary(seed: seed)
                try await library.run(stepCount: 70)
                if let problem = library.problem {
                    Issue.record("Seed \(seed): \(problem)\n\(library.steps.joined(separator: "\n"))")
                }
                return library
            }
        }
        return try await group.reduce(into: []) { $0.append($1) }
    }
    func total(_ count: KeyPath<RandomLibrary, Int>) -> Int { results.reduce(0) { $0 + $1[keyPath: count] } }
    print("Followed \(total(\.moves)) moves, kept \(total(\.departures)) labels with replaced photos,",
          "refused \(total(\.refusals)) labels,",
          "replaced \(total(\.replacements)) photos of the same size,",
          "read \(total(\.earlyFingerprints)) photos right after the user marked them.",
          "Keywords: \(total(\.keywordMoves)) moves, \(total(\.keywordDepartures)) kept with replaced photos,",
          "\(total(\.keywordRefusals)) refused, \(total(\.filesLeftOut)) files left out, \(total(\.combinations)) combined.",
          "Ratings: \(total(\.ratingMoves)) moves (\(total(\.rejectedMoves)) rejected, \(total(\.onlyRatedMoves)) with nothing else),",
          "\(total(\.ratingDepartures)) kept with replaced photos (\(total(\.rejectedDepartures)) rejected,",
          "\(total(\.onlyRatedDepartures)) with nothing else), \(total(\.ratingRefusals)) refused,",
          "\(total(\.filesNotRated)) files left out, \(total(\.ratingConflicts)) matches stopped by two ratings,",
          "\(total(\.undoneRatings)) undone, \(total(\.redoneRatings)) redone, \(total(\.keptRatings)) kept from a match.",
          "\(total(\.refusedMatches)) matches refused.",
          "Undone for \(total(\.undonePhotos)) photos and redone for \(total(\.redonePhotos)),",
          "\(total(\.undoneElsewhere)) times for one that was missing or moved, left out \(total(\.leftOutPhotos)),",
          "\(total(\.keptFromMatches)) of them for what a match brought.",
          "Of the new keywords, \(total(\.undoneKeywords)) were deleted again and \(total(\.keptKeywords)) kept.",
          "Deleting keywords took \(total(\.deletedLinks)) from photos, and \(total(\.restoredLinks)) came back,",
          "\(total(\.numberedKeywords)) keywords with a number.",
          "Twins changed places \(total(\.twinChanges)) times, \(total(\.markedTwinChanges)) times with a label, rating",
          "or keywords, and \(total(\.twinsInPlace)) were in the right place after a check.",
          "\(total(\.takenPhotos)) items took the photo in their place, \(total(\.takenAfterRefusal)) after a refused save.",
          "\(total(\.twinsOfMissingPhotos)) twins of missing photos were right after a check.",
          "\(total(\.copiedAfterReturn)) photos were back when a copy was found, and \(total(\.keptAfterReturn))",
          "of them kept their place. \(total(\.swappedWhileAway)) had changed places with a twin.",
          "\(total(\.markedAtMatch)) photos got something right before a match, \(total(\.returned)) came back.",
          "\(total(\.recognizedRenames)) folders got their new names, \(total(\.recognizedRenamesWithMarks)) of them with",
          "labels, ratings or keywords. The tree listed \(total(\.expansionsWhileComparing)) folders while folders in",
          "them were compared.",
          "Folders were renamed or moved \(total(\.folderChanges)) times, \(total(\.outerFolderChanges)) of them with",
          "folders inside, in which \(total(\.markedInInnerFolders)) photos had a label, rating or keywords.",
          "\(total(\.movesWithFolders)) photos moved into or out of a folder right before.",
          "Checks left out \(total(\.foldersLeftOut)) folders, \(total(\.changesWhileListing)) changes happened while",
          "one was asked or listed, and \(total(\.wrongFolderTimes)) got a wrong time.",
          "\(total(\.foldersAskedAgain)) folders were asked once more before a label moved, and",
          "\(total(\.foldersLookedUpAfterAll)) of them said another time, so their photos were looked up.",
          "\(total(\.cachedFoldersAskedAgain)) were asked again although the Mac's cache had just kept their old time.",
          "\(total(\.oldLookups)) missing photos or their folders were back while the Mac still said that they were gone,",
          "\(total(\.oldSizes)) while it still said the size of another photo in their place,",
          "\(total(\.oldSizesNotOpened)) of which couldn't be opened,",
          "and \(total(\.unnoticedReturns)) photos in a folder that no check had missed.",
          "\(total(\.undecidedMoves)) moved photos had a copy, so their labels, ratings and keywords stayed,",
          "\(total(\.undecidedMovesOverMarkedPhotos)) of them in the place of a photo that had some itself,",
          "\(total(\.undecidedMovesToUnknownPlaces)) of them in a place that the NAS refused to look up,",
          "\(total(\.undecidedMovesFoundLater)) also after a second check that could.",
          "\(total(\.undecidedMovesToUnreadFolders)) photos that had a copy moved to a folder that couldn't be read,",
          "so their labels, ratings and keywords stayed, \(total(\.undecidedAfterSecondLook)) of them also after a second",
          "check that didn't try the folder, and \(total(\.movesDespiteUnreadFolders)) followed to the copy once a",
          "check of all folders couldn't read it either.",
          "\(total(\.followedToCopies)) photos were deleted or overwritten and followed to a new copy.",
          "\(total(\.endingsWhileMissing)) times something ended while only a part of a folder was missing.")
    let goneOn = results.reduce(into: [:]) { $0.merge($1.checksGoneOn, uniquingKeysWith: +) }
    print("Checks went on after:", goneOn)
    let byLevel = results.reduce(into: [:]) { $0.merge($1.folderChangesByLevel, uniquingKeysWith: +) }
    print("Folders:", byLevel)
    let accepted = results.reduce(into: [:]) { $0.merge($1.accepted) { $0.merging($1, uniquingKeysWith: +) } }
    let limits = results.reduce(into: [:]) { $0.merge($1.limits) { $0.merging($1, uniquingKeysWith: +) } }
    print("On another photo than the user saw:", accepted, limits)
    // Otherwise nothing was tested.
    #expect(total(\.moves) > 40)
    #expect(total(\.departures) > 40)
    // Without keywords it was 125. If their steps refreshed the window, far fewer
    // labels would come from an outdated one.
    #expect(total(\.refusals) > 100)
    #expect(total(\.replacements) > 20)
    #expect(total(\.folderCheckMoves) > 40)
    #expect(total(\.keywordMoves) > 40)
    #expect(total(\.keywordDepartures) > 40)
    #expect(total(\.keywordRefusals) > 20)
    #expect(total(\.filesLeftOut) > 20)
    #expect(total(\.ratingMoves) > 40)
    #expect(total(\.ratingDepartures) > 40)
    #expect(total(\.ratingRefusals) > 20)
    #expect(total(\.filesNotRated) > 20)
    #expect(total(\.onlyRatedMoves) > 40)
    #expect(total(\.onlyRatedDepartures) > 40)
    #expect(total(\.rejectedMoves) > 40)
    #expect(total(\.rejectedDepartures) > 40)
    #expect(total(\.ratingConflicts) > 3)
    #expect(total(\.undoneRatings) > 100)
    #expect(total(\.redoneRatings) > 50)
    #expect(total(\.keptRatings) > 3)
    #expect(total(\.combinations) > 10)
    #expect(total(\.refusedMatches) > 10)
    #expect(total(\.earlyFingerprints) > 10)
    #expect(total(\.undonePhotos) > 100)
    #expect(total(\.redonePhotos) > 50)
    #expect(total(\.undoneElsewhere) > 20)
    #expect(total(\.leftOutPhotos) > 20)
    #expect(total(\.keptFromMatches) > 3)
    #expect(total(\.undoneKeywords) > 10)
    #expect(total(\.keptKeywords) > 3)
    #expect(total(\.deletedLinks) > 100)
    #expect(total(\.restoredLinks) > 50)
    #expect(total(\.numberedKeywords) > 10)
    #expect(total(\.markedTwinChanges) > 200)
    #expect(total(\.twinsInPlace) > 200)
    #expect(total(\.takenPhotos) > 20)
    #expect(total(\.takenAfterRefusal) > 5)
    #expect(total(\.twinsOfMissingPhotos) > 100)
    #expect(total(\.copiedAfterReturn) > 50)
    #expect(total(\.keptAfterReturn) > 30)
    #expect(total(\.swappedWhileAway) > 10)
    #expect(total(\.markedAtMatch) > 10)
    #expect(total(\.returned) > 100)
    #expect(total(\.outerFolderChanges) > 100)
    #expect(total(\.recognizedRenames) > 10)
    #expect(total(\.renamesBesideUnreadFolders) > 20)
    #expect(total(\.recognizedRenamesWithMarks) >= 3)
    #expect(total(\.expansionsWhileComparing) > 10)
    #expect(total(\.markedInInnerFolders) > 200)
    #expect(total(\.movesWithFolders) > 50)
    #expect(total(\.foldersLeftOut) > 1_000)
    #expect(total(\.changesWhileListing) > 100)
    #expect(total(\.wrongFolderTimes) > 100)
    #expect(total(\.foldersAskedAgain) > 3)
    #expect(total(\.foldersLookedUpAfterAll) > 0)
    #expect(total(\.cachedFoldersAskedAgain) > 0)
    #expect(total(\.oldLookups) > 50)
    #expect(total(\.oldSizes) > 10)
    #expect(total(\.oldSizesNotOpened) > 5)
    #expect(total(\.unnoticedReturns) > 20)
    #expect(total(\.undecidedMoves) > 0)
    #expect(total(\.undecidedMovesOverMarkedPhotos) > 0)
    #expect(total(\.followedToCopies) > 10)
    #expect(total(\.undecidedMovesToUnknownPlaces) > 0)
    #expect(total(\.undecidedMovesFoundLater) > 0)
    #expect(total(\.undecidedMovesToUnreadFolders) > 50)
    #expect(total(\.undecidedAfterSecondLook) > 20)
    #expect(total(\.movesDespiteUnreadFolders) > 5)
    #expect(total(\.endingsWhileMissing) > 20)
    for level in 1...3 {
        #expect(byLevel["renamed at level \(level)", default: 0] > 30, "\(level)")
        #expect(byLevel["moved at level \(level)", default: 0] > 30, "\(level)")
    }
    for reason in ["making way", "an outage", "quitting"] { #expect(goneOn[reason, default: 0] > 100, "\(reason)") }
    for twinCase in AcceptedTwinCase.allCases {
        #expect(accepted[twinCase, default: [:]].values.reduce(0, +) > 5, "\(twinCase)")
    }
    // Each is limited too, and for each kind of mark alone, so that a new mistake can't hide in one:
    // to half more than 3,600 seeds showed, for every 100 seeds, unless it says otherwise below. The 3 are for
    // chance in a run with few seeds.
    func expectAtMost(
        _ counts: [RandomLibrary.MarkKind: Int]?, labels: Int, keywords: Int, ratings: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for (kind, limit) in [(RandomLibrary.MarkKind.label, labels), (.keyword, keywords), (.rating, ratings)] {
            #expect(
                counts?[kind] ?? 0 <= Int(seedCount) * limit / 100 + 3, "\(kind)", sourceLocation: sourceLocation
            )
        }
    }
    expectAtMost(accepted[.notReadInTime], labels: 37, keywords: 50, ratings: 51)
    expectAtMost(accepted[.hadALabel], labels: 44, keywords: 63, ratings: 78)
    // Undone changes (#592). The ratings are 5.7 for every 100 over 900 seeds, but each set of 150 has from 3 to 21 of
    // them, and the first 150 have the 21. So their limit is the smallest one with which those pass. The ones that
    // came with expanding folders during a comparison are from the step for #592, which has nothing to do with that.
    expectAtMost(accepted[.undoneAcrossTheSwap], labels: 9, keywords: 1, ratings: 12)
    expectAtMost(limits[.swappedBeforeTheRead], labels: 35, keywords: 79, ratings: 54)
    expectAtMost(limits[.neverInTheCatalog], labels: 1, keywords: 1, ratings: 1)
    expectAtMost(limits[.forgotten], labels: 1, keywords: 2, ratings: 2)
}
