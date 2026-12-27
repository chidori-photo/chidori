import AppKit
import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Main-actor startup, onboarding and indexing state for the app shell.
@MainActor
@Observable
public final class AppModel {
    enum Phase {
        case opening
        case ready(AppEnvironment)
        case failed(AppStartupError)
    }

    enum LibraryState {
        case loading
        case noRootFolder
        case ready(LibrarySnapshot)
        case failed(AppStartupError)
    }

    /// Opens the catalog. If that one has to be upgraded, it calls the function it is given
    /// right before.
    typealias Opener = @Sendable (_ willUpgradeCatalog: @escaping @Sendable () -> Void) throws -> AppEnvironment

    var phase: Phase = .opening
    /// What the window says while chidori opens, or nil in the first second.
    var openingText: OpeningText?
    @ObservationIgnored var isUpgradingCatalog = false
    var libraryState: LibraryState = .loading
    var isAddingRootFolder = false
    var rootFolderError: RootFolderActionError?
    var isIndexing = false {
        didSet {
            updateWorkActivity()
            updateDockProgress()
        }
    }
    /// How far the running job is, or nil before its first update.
    var indexProgress: IndexProgress?
    /// The job that just finished. It stays until the user dismisses it or
    /// starts another one.
    var finishedIndexing: IndexingReport?
    var isChoosingIndexFolders = false
    /// Whether a folder that the user opened is being checked for changes.
    var isRescanning = false {
        didSet { updateWorkActivity() }
    }
    /// What the check of all indexed folders was doing when it last said something. Only
    /// for showing it: `ChangeChecks` decides what may run.
    var checkStatus = ChangeChecks.Status.idle {
        didSet { updateWorkActivity() }
    }
    /// Whether there is such a check, also while it has made way for something else and
    /// waits to go on.
    var isCheckingFolders: Bool { checkStatus != .idle }
    /// Whether the last check started by itself.
    var isCheckAutomatic = false
    /// Whether it looks at folders, and doesn't only read photos without a fingerprint.
    var isCheckLookingForChanges = true
    /// The check that is going on, or nil.
    var folderCheck: FolderCheck? {
        guard isCheckingFolders else { return nil }
        guard isCheckLookingForChanges else { return .onlyReadingPhotos }
        return isCheckAutomatic ? .automatic : .user
    }
    /// Whether it is running now.
    var isScheduledRescanning: Bool { checkStatus == .running }
    /// Why indexing stopped or couldn't start. It stays until the user dismisses
    /// it or starts or resumes indexing. Only `.volumeUnavailable` also goes
    /// away once the volume is back, because it says no more than that.
    var indexingError: IndexingActionError? {
        didSet {
            // Only one of the two messages is shown, and both close with Escape.
            if indexingError != nil {
                finishedIndexing = nil
                indexingErrorSequence += 1
            }
        }
    }
    /// Goes up with every error, so that the same one is announced again when trying
    /// again fails too.
    private(set) var indexingErrorSequence = 0
    var rescanError: RescanActionError?
    /// Whether the volume was there when that was last known, or nil before that. Unlike
    /// `currentSnapshot`, it outlasts a failed read, so the next one repeats nothing.
    @ObservationIgnored var volumeAvailability: VolumeAvailability?
    /// Tells when macOS mounted or unmounted a volume (`watchVolume`). Works for as long as
    /// the model holds it.
    @ObservationIgnored var volumeObserver: (any Sendable)?
    /// What `lookAtVolume` found, until the library shows it.
    @ObservationIgnored var foundVolume: VolumeAvailability?
    /// Goes up whenever VoiceOver should say `volumeAvailability`.
    var volumeNewsSequence = 0
    /// An action that waits for the user's confirmation, because it may read the
    /// whole library.
    var actionToConfirm: LibraryIndexAction?
    var isConfirmingAbandon = false
    /// The popover with the details, or nil when it is closed. The toolbar and the
    /// Library menu open it with `showDetails`.
    var detailsRequest: DetailsRequest?
    /// All known folders. Kept as built, because SwiftUI can update the sidebar
    /// at any time, for example on every folder click.
    var folderList = FolderList() {
        // Folders that are gone can't stay selected. If the open one is gone,
        // none does until `loadLibrary` opens another.
        didSet {
            if selectedFolderIDs.count > 1 {
                let known = folderList.known(selectedFolderIDs).map(\.id)
                selectedFolderIDs = known.contains { $0 == selectedFolderID } ? known : []
            }
        }
    }
    /// All known folders, parent first.
    var folderRows: [LibraryFolderRow] { folderList.rows }
    /// The folder tree shown in the sidebar.
    var folderNodes: [OutlineNodeSnapshot<Int64>] { folderList.nodes }
    /// The folder marked as Indexing because it is being read, and then those above it. It
    /// follows `folderList` and not `indexProgress`: a folder that is done would
    /// otherwise look as if it still waited, until the list is read again.
    var readingFolderIDs: [Int64] = []
    /// How many photos and videos each folder has with all its subfolders, by its ID. A folder
    /// about which nothing is known isn't in it, and before the first count none is.
    var photoCounts: [Int64: Int] = [:]
    /// The folder or smart collection that the user chose last. It is the open one once its
    /// photos are there (`folderContents`, `openContents`). Nil if neither is, so that a library
    /// load opens a folder.
    var selectedSource: PhotoSource? {
        didSet {
            collections.requested = selectedSource?.collectionID
            if let selectedFolderID, selectedFolderIDs.contains(selectedFolderID) {
                return
            }
            selectedFolderIDs = selectedFolderID.map { [$0] } ?? []
        }
    }
    /// The folder among them, or nil also if it is a smart collection.
    var selectedFolderID: Int64? { selectedSource?.folderID }
    /// The folders selected in the tree, from top to bottom. The open one is
    /// always among them (`selectFolders`). Without an open folder, there are none.
    var selectedFolderIDs: [Int64] = []
    /// Why the folder expanded last couldn't be listed. It stays until the user
    /// dismisses it or expands another one.
    var folderListingError: FolderListingError?
    /// The folder or smart collection whose photos are there. While another one opens, still the
    /// one from before.
    var folderContents: OpenFolderContents?
    var browserError: BrowserError?
    /// The folder that `browserError` is about when it is `.loadFailed`. Another one
    /// may be shown, or none. Nil if chidori didn't know yet which one to open.
    @ObservationIgnored var failedFolderID: Int64?
    /// Goes up with every error, so that the same one is announced again when trying
    /// again fails too.
    var browserErrorSequence = 0
    /// Thumbnails that are loaded, loading or unavailable. Only items whose
    /// details are loaded have one.
    var thumbnailStates: [Int64: ThumbnailState] = [:] {
        didSet {
            thumbnailChangeCount += 1
        }
    }
    /// Why thumbnails couldn't be loaded, for their tooltips. Has only those that are `.unavailable`,
    /// because `forgetThumbnailState(of:)` removes both together.
    @ObservationIgnored var thumbnailFailures: [Int64: any Error] = [:]
    /// Goes up with every change to `thumbnailStates`. SwiftUI compares this
    /// number instead of all thumbnails to see whether the grid needs an update.
    private(set) var thumbnailChangeCount = 0
    /// The selected photos and videos, and which of them is active.
    var selection = MediaSelection() {
        didSet {
            // Without `oldValue`, which would copy up to a million IDs for each change.
            selectionRevision += 1
            if !keepsSelectedItems {
                readUnseenSelectedItems()
            }
            endKeywordQuestionsForOtherPhotos()
            updateShownRecentKeywords()
            updateKeywordMarks()
        }
    }
    /// Set while only another one of the selected items becomes active. Going through all of
    /// them for that would hold up each right-click.
    @ObservationIgnored var keepsSelectedItems = false
    /// Reads the labels and ratings of the selected photos for the menu opened last
    /// (`PhotosInMenu`). Tests wait for it.
    @ObservationIgnored var menuLabelRead: Task<Void, Never>?
    /// The photos that the menu bar was about when it opened last. `photosInMenuBar` says
    /// whether it still is.
    var photosInOpenedMenuBar: PhotosInMenu?
    /// Goes up whenever `selection` may have changed. Comparing this number takes no time,
    /// however many items are selected.
    @ObservationIgnored private(set) var selectionRevision = 0
    /// The active one of the selected items. Everything that is about a single photo
    /// uses it, such as Loupe view, the details and the color label.
    var selectedItemID: Int64? { selection.activeID }
    /// Why the photos and the active one changed. The grid and the filmstrip ask it where to
    /// go (`PlaceAfterChange`).
    @ObservationIgnored var placeChanges = PlaceChanges()
    /// The items that took the place of selected ones, because a check of all
    /// folders recognized their photos. The next refresh of the open folder selects
    /// them, unless the selected ones are still there.
    @ObservationIgnored var selectionReplacements: [Int64: Int64] = [:]
    /// The size that the user chose for the grid's thumbnails. The grid draws them a
    /// little larger, so that they fill the rows (`gridRow`).
    var thumbnailSize: Double = ThumbnailGridMetrics.defaultSide
    /// The width that the grid's rows have, or 0 before there was a grid.
    var gridWidth: Double = 0
    var unavailableItemIDs: Set<Int64> = []
    /// Goes up when the grid and the filmstrip have to show their photos again.
    var folderSnapshotRevision: Int = 0 {
        didSet {
            if placeChanges.nextCause != .refresh {
                forgetNewPhotos()
            }
            placeChanges.notePhotos()
        }
    }
    var thumbnailCacheSettings: ThumbnailCacheSettings
    /// Read when the settings open and after a change there. It isn't kept up to date otherwise.
    var thumbnailSpace = ThumbnailSpace.notRead
    /// What the last reading found, for when the next one fails.
    @ObservationIgnored var lastReadThumbnailSpace = ThumbnailSpace.notRead
    var isEmptyingThumbnailCache = false
    var thumbnailCacheSettingsError: ThumbnailCacheSettingsError? {
        didSet {
            if thumbnailCacheSettingsError != nil {
                thumbnailCacheSettingsErrorSequence += 1
            }
        }
    }
    /// Goes up with every error, so that the same one is announced again.
    private(set) var thumbnailCacheSettingsErrorSequence = 0
    /// Nil until it is known, and always in a development build.
    var catalogBackupStatus: CatalogBackupStatus?
    /// Finds the backups if the catalog couldn't be opened. Nil otherwise, and always in a
    /// development build.
    @ObservationIgnored var backupsWithoutCatalog: CatalogBackups?
    /// Whether there was somewhere to back up when the catalog opened. The Library menu
    /// needs that before `catalogBackupStatus` is known, a minute later. Setting that one
    /// earlier would also show its message while the first photos appear. Only a damaged
    /// catalog is worth that.
    var hadBackupPlaceAtLaunch = false
    var isBackingUpCatalog = false {
        didSet { updateWorkActivity() }
    }
    /// Tells macOS that chidori is at work, for as long as it is here (`updateWorkActivity`).
    @ObservationIgnored var workActivity: (any Sendable)?
    /// Shows index jobs in the Dock (`updateDockProgress`). Nil in tests and previews.
    @ObservationIgnored let dockProgress: DockProgress?
    /// The backup that is running, or else the last one that ran.
    @ObservationIgnored var newestCatalogBackup: Task<Bool, Never>?
    /// The check of the catalog after the launch. Tests wait for its end.
    @ObservationIgnored var catalogCheck: Task<Void, Never>?
    /// Why the user didn't see the newest backup in Finder, after asking for it.
    var backupsNotShown: String?
    /// Looking for it can take a while on a slow volume.
    var isLookingForBackups = false
    /// Shows a file in Finder. A variable, so that a test can take its place.
    @ObservationIgnored var showFileInFinder: @MainActor (_ path: String) -> Void = { path in
        // Without `isDirectory`, `URL` would look at the disk, which can be the NAS.
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path, isDirectory: false)])
    }
    /// Why the folder that was just chosen can't be the backup folder.
    var backupFolderError: BackupFolderActionError?
    var labelError: LabelActionError? {
        didSet { if let labelError, labelError.isFailure { quitting?.labelError = labelError } }
    }
    var labelErrorSequence = 0
    /// Apart from `labelError`, so that neither takes the other away.
    var folderLabelError: FolderLabelError?
    var folderLabelErrorSequence = 0
    /// Whether a label for folders is being saved.
    var isUpdatingLabel = false
    /// How many refused changes the window is reading the photos again for (`readRefusedItems`).
    var refusedReadCount = 0
    /// The label for many photos that the user is asked about.
    var labelToConfirm: LabelToConfirm?
    var ratingError: RatingActionError? {
        didSet { if let ratingError, ratingError.isFailure { quitting?.ratingError = ratingError } }
    }
    /// The rating for many photos that the user is asked about.
    var ratingToConfirm: RatingToConfirm?
    /// What `UndoableChanges` can undo and redo now.
    var undoState = UndoHistory.State()
    /// How many changes to the labels and keywords of photos run or wait.
    var runningChangeCount = 0
    /// How many of them failed or were refused since chidori was opened.
    @ObservationIgnored var failedChangeCount = 0
    /// The same without the change that runs now, whose message may still be missing.
    @ObservationIgnored var toldFailureCount = 0
    /// How many of them changed nothing, because the photos already were as the user wanted.
    @ObservationIgnored var emptyChangeCount = 0
    /// The last of them. The next one waits for it.
    @ObservationIgnored var newestChange: Task<Void, Never>?
    /// Set while folders get a label, which doesn't wait for the changes above.
    @ObservationIgnored var folderLabeling: Task<Void, Never>?
    /// Set while the user has chosen to quit and changes are still being saved.
    @ObservationIgnored var quitting: Quitting?
    /// Set while the next change waits for the window (`unlessQuitting`).
    @ObservationIgnored var windowUpdate: CheckedContinuation<Void, Never>?
    /// How many labels the user has chosen for folders. Each change to photos remembers how many
    /// there were (`UndoHistory`), so that the menu knows what came later.
    @ObservationIgnored var folderLabelCount = 0
    /// The same when the user asked for the change to photos that runs now.
    @ObservationIgnored var folderLabelsBeforeChange = 0
    /// Which of them a folder got last.
    var newestFolderLabel = 0
    /// What the last undo or redo did, or that a change did nothing and so can't be undone.
    /// Until the user dismisses it or goes on.
    var undoReport: UndoReport? {
        didSet { if let undoReport, undoReport.kind == .problem { quitting?.undoProblem = undoReport } }
    }
    var undoReportSequence = 0
    var folderSortOrder: FolderSortOrder = .filename
    var sortError: SortActionError? {
        didSet {
            if sortError != nil {
                sortErrorSequence += 1
            }
        }
    }
    /// As `indexingErrorSequence`.
    private(set) var sortErrorSequence = 0
    /// While the user has chosen to sort a folder on its own and it is being read. That is
    /// quick, so nothing else can be chosen meanwhile.
    var isUpdatingSort = false
    /// Whether every folder also shows the photos of the folders below it. Changes once
    /// they are shown.
    var showsSubfolders: Bool
    /// How photos are shuffled. Changes once an order with new settings is shown.
    var shuffleSettings: ShuffleSettings
    var shufflePresets: ShufflePresets
    /// Set while the shuffle settings are open. The grid's toolbar and the View
    /// menu open them.
    var shuffleSettingsSheet: ShuffleSettingsSheet?
    /// Set while a folder has been opening, or an order been worked out, for longer than a
    /// moment.
    var orderProgress: OrderProgress?
    var mediaActionError: MediaItemActionError?
    /// The name of the photo, video or folder that `mediaActionError` is about. Another
    /// one can be selected by now.
    var mediaActionErrorItemName: String?
    var mediaActionErrorSequence = 0
    var isPerformingMediaItemAction = false
    var gridScrollRestore: BrowserScrollRestore?
    /// Set while the active photo is shown large in place of the grid.
    var loupe: LoupeState? {
        didSet {
            endKeywordQuestionsForOtherPhotos()
            updateShownRecentKeywords()
            updateKeywordMarks()
        }
    }
    /// The filter of the open folder and its bar.
    let filtering = FilterState()
    /// The user's names for the color labels.
    let labelNaming = LabelNaming()
    /// The smart collections in the sidebar.
    let collections = CollectionListState()
    /// Whether the sidebar shows more of them than the heading.
    var expandsCollections: Bool {
        didSet {
            loupeDefaults?.set(expandsCollections, forKey: Self.expandsCollectionsKey)
        }
    }
    private static let expandsCollectionsKey = "expandsCollections"
    /// Whether Loupe view enlarges photos that are smaller than the view. It does unless
    /// the user turns that off, as Fit does in Lightroom Classic and Apple Photos.
    var enlargesSmallPhotos: Bool {
        didSet {
            loupeDefaults?.set(enlargesSmallPhotos, forKey: Self.enlargesSmallPhotosKey)
        }
    }
    private static let enlargesSmallPhotosKey = "enlargesSmallPhotos"
    /// Whether the user wants the filmstrip. In a low window it still has no room.
    var showsFilmstrip: Bool {
        didSet {
            loupeDefaults?.set(showsFilmstrip, forKey: Self.showsFilmstripKey)
        }
    }
    private static let showsFilmstripKey = "showsFilmstrip"
    /// How tall the user wants it.
    let filmstripSize: FilmstripSize
    /// The panel on the right, and which of its sections are open.
    var showsRightPanel: Bool {
        didSet {
            loupeDefaults?.set(showsRightPanel, forKey: Self.showsRightPanelKey)
            keywordNotice = nil
            keywordListMayHaveOpenedOrClosed()
        }
    }
    private static let showsRightPanelKey = "showsRightPanel"
    var expandsKeywording: Bool {
        didSet {
            // A message about a keyword stays. Without it, the photos below it would move.
            loupeDefaults?.set(expandsKeywording, forKey: Self.expandsKeywordingKey)
        }
    }
    private static let expandsKeywordingKey = "expandsKeywording"
    var expandsRecentKeywords: Bool {
        didSet {
            loupeDefaults?.set(expandsRecentKeywords, forKey: Self.expandsRecentKeywordsKey)
        }
    }
    private static let expandsRecentKeywordsKey = "expandsRecentKeywords"
    var expandsKeywordList: Bool {
        didSet {
            loupeDefaults?.set(expandsKeywordList, forKey: Self.expandsKeywordListKey)
            keywordListMayHaveOpenedOrClosed()
        }
    }
    private static let expandsKeywordListKey = "expandsKeywordList"
    /// The section with all keywords.
    let keywordList = KeywordListState()
    /// The keywords that were read last. `shownKeywords` says whether they still fit.
    var selectionKeywords: SelectionKeywords? {
        didSet {
            updateKeywordMarks()
        }
    }
    /// How often the user asked to read them again after an error.
    var keywordRetries = 0
    @ObservationIgnored var keywordRead: Task<KeywordRead, Never>?
    /// All keywords, as they were read last. Suggestions come from here, so typing never
    /// waits for the catalog.
    var keywordTree: KeywordTree? {
        didSet {
            keywordList.show(keywordTree)
            // Which keywords are inside which can have changed.
            updateKeywordMarks()
        }
    }
    /// The `keywordRevision` from which `selectionKeywords` were read.
    var selectionKeywordsRevision = 0
    /// The `keywordRevision` from which `keywordTree` was read, or nil before that.
    @ObservationIgnored var keywordTreeRevision: Int?
    /// The keywords that were added last, the newest first. More than have a number, because
    /// some can be gone, such as after undoing what created them.
    var recentKeywordIDs: [Int64] {
        didSet {
            loupeDefaults?.set(recentKeywordIDs, forKey: Self.recentKeywordsKey)
        }
    }
    private static let recentKeywordsKey = "recentKeywords"
    /// What the last change of keywords did, if the panel that shows it was hidden, or files
    /// were left out, which the panel doesn't say. It stays
    /// until the next change. Selecting a photo doesn't end it, because the photos would
    /// move while the user clicks on one.
    var keywordNotice: KeywordNotice?
    /// The keyword that ⇧K adds or removes. A new one is created when it is added first.
    var chosenKeywordSetting: ChosenKeyword? {
        didSet {
            // Until a new one exists, there is nothing to find it by after quitting.
            loupeDefaults?.set(chosenKeywordSetting?.id, forKey: Self.chosenKeywordKey)
        }
    }
    private static let chosenKeywordKey = "chosenKeyword"
    /// Those that the user sees since adding one. The numbers stay in their place until
    /// other photos are selected.
    var heldRecentKeywords: HeldRecentKeywords?
    /// Goes up with every change of keywords, so that the panel reads them again.
    var keywordRevision = 0 {
        didSet {
            updateKeywordCounts()
        }
    }
    /// The text in the field for adding keywords, and what goes with it.
    var keywordEntry = KeywordEntry()
    /// Goes up when the user asks for that field, so that the panel scrolls to it.
    var keywordFieldRequest = 0
    @ObservationIgnored let keywordField = KeywordFieldFocus()
    /// Keywords for many photos that the user is asked about.
    var keywordsToConfirm: KeywordsToConfirm?
    var keywordError: KeywordActionError? {
        didSet { if let keywordError, keywordError.isFailure { quitting?.keywordError = keywordError } }
    }
    /// What `say` was called with last, also by `sayProblem`.
    var spokenText: SpokenText?
    /// What `sayProblem` was called with last about each topic.
    var spokenProblems: [ProblemTopic: SpokenText] = [:]
    /// What the photos were that the user selected without seeing them.
    @ObservationIgnored var unseenSelection = UnseenSelection()
    /// What the filmstrip showed when it was hidden.
    @ObservationIgnored var hiddenFilmstrip: HiddenFilmstrip?
    /// Whether the sidebar is hidden, or nil while the window has none.
    var isSidebarHidden: Bool?
    /// Reaches the panels of the window. The window owns it.
    @ObservationIgnored weak var panels: LibraryPanelsView?
    var filmstripScrollRestore: BrowserScrollRestore?

    /// Whether the user has closed the window. False also while chidori opens it.
    var isWindowClosed = false
    /// What the window showed when it was closed, by who wants to know (`onNews`), and what was
    /// said since then (`sayAboutBackups`).
    @ObservationIgnored var valuesInClosedWindow: [String: Any] = [:]

    // Observable state and dependencies are internal so the focused AppModel
    // extension files can share them; private(set) is file-scoped in Swift,
    // and @MainActor still serializes every mutation on the main actor.
    /// A variable, so that a test can say that the catalog is being upgraded.
    @ObservationIgnored var openEnvironment: Opener
    /// Waits for a second. A start that is faster says nothing.
    let pauseBeforeOpeningText: @Sendable () async -> Void
    let folderPicker: any FolderPicker
    let pollInterval: Duration
    /// How long the folder list may lag behind the progress counts while a job
    /// runs. Reading all folders takes much longer than counting them.
    let folderListInterval: Duration
    let scheduledRescansEnabled: Bool
    let makeBackupsWithoutCatalog: @Sendable (_ isCatalogDamaged: Bool) -> CatalogBackups?
    /// Puts a new catalog in the place of one that is missing or empty.
    let makeNewCatalog: @Sendable () throws -> Void
    let catalogBackupLaunchDelay: Duration
    let catalogBackupCheckInterval: Duration
    @ObservationIgnored let thumbnailCacheSettingsStore: ThumbnailCacheSettingsStore
    @ObservationIgnored let sortPreferenceStore: FolderSortPreferenceStore
    @ObservationIgnored let shuffleSettingsStore: ShuffleSettingsStore
    /// How long an order may take before its progress is shown. A variable, so that a test
    /// can choose which of its orders are slow.
    @ObservationIgnored var orderProgressDelay: Duration
    /// Where `enlargesSmallPhotos` and which panels are shown is saved, or nil to keep
    /// it in memory.
    @ObservationIgnored let loupeDefaults: UserDefaults?
    @ObservationIgnored let browserStateStore: BrowserStateStore
    @ObservationIgnored let browserStateWriter: BrowserStateWriter
    @ObservationIgnored let browserStateSaveDelay: Duration
    @ObservationIgnored var savedBrowserState: PersistedBrowserState?
    /// Set until the place from the last session is restored, or can't be anymore.
    @ObservationIgnored var unfinishedLaunch: UnfinishedLaunch?
    /// Checks the folder shown at launch for changes. Nil until the launch is finished.
    @ObservationIgnored var launchCheck: Task<Void, Never>?
    /// The `selectionGeneration` whose folder was checked for changes last, or is about to
    /// be. If the user chooses another sort order while the first folder loads, that choice
    /// and the launch both show the folder, in any order. The first one checks it.
    @ObservationIgnored var checkedSelectionGeneration: Int?
    @ObservationIgnored var isBrowserStateReady = false
    @ObservationIgnored var browserStateSaveTask: Task<Void, Never>?
    @ObservationIgnored var browserStateSaveGeneration = 0
    @ObservationIgnored var browserStateItemKeys: [Int64: String] = [:]
    @ObservationIgnored var browserStatePendingKeyFetches: Set<Int64> = []
    @ObservationIgnored var browserScrollAnchors: [ThumbnailGridViewLayout: BrowserScrollAnchor] = [:]
    /// What the messages and the filter row did to the grid when the user scrolled to its noted
    /// place. That place counts from there, and until the user scrolls again, the photos may
    /// stay in it (`ScrollLimits`). It isn't saved: the next time, the photos begin below what
    /// there is then.
    @ObservationIgnored var barsAtGridAnchor = BarsOverGrid()
    @ObservationIgnored var scrollRestoreToken = 0
    /// The grid keeps it up to date. It can do so while SwiftUI updates its views, when nothing
    /// that they show may change, so `newPhotosAbove` follows right after that.
    @ObservationIgnored var newPhotos = NewPhotosAbove() {
        didSet {
            if newPhotos.count != newPhotosAbove {
                Task { newPhotosAbove = newPhotos.count }
            }
        }
    }
    /// How many new photos the button over the grid says are above, or 0 without it.
    var newPhotosAbove = 0
    @ObservationIgnored var environment: AppEnvironment? {
        didSet {
            freeThumbnailsWhenMemoryIsShort()
            showFoundPhotos()
            watchVolume()
            changeChecks = environment.map {
                ChangeChecks(
                    store: $0.catalogStore, indexer: $0.indexer, clock: $0.clock,
                    pauseBeforeContinuing: pauseBeforeContinuing
                ) { [weak self] event in
                    await self?.showCheck(event)
                }
            }
        }
    }
    /// Listens to what reading labeled photos finds out (`showFoundPhotos`).
    @ObservationIgnored var foundPhotosTask: Task<Void, Never>?
    /// Runs the checks for changes, also those that are due. There is one as soon as there
    /// is an environment.
    @ObservationIgnored private(set) var changeChecks: ChangeChecks?
    @ObservationIgnored var activeIndexTask: Task<IndexingReport?, Error>?
    @ObservationIgnored var cancelRequested = false
    @ObservationIgnored var loadGeneration = 0
    /// The newest load that has ended. Until it is `loadGeneration`, one is running.
    @ObservationIgnored var endedLoadGeneration = 0
    /// Counts for the folder tree (`updatePhotoCounts`).
    @ObservationIgnored let folderCounting: PacedCount
    /// Counts for the Keyword List. Apart from the other, so that a change of keywords doesn't
    /// wait until the folders are counted.
    @ObservationIgnored let keywordCounting: PacedCount
    /// What library loads were asked to refresh and haven't shown yet. If a newer
    /// load replaces one, it takes this over, so that no change is lost.
    @ObservationIgnored var pendingRefresh: BrowserRefresh = []
    /// The labels and ratings of items, and the folders, that got or lost one since the newest
    /// library load started, by ID. The load may have read them before that, so
    /// it takes their labels from here. A nil inside means that the label was removed.
    @ObservationIgnored var labelsSetDuringLoad: [Int64: Label?] = [:]
    @ObservationIgnored var ratingsSetDuringLoad: [Int64: Rating] = [:]
    /// The same for keywords.
    @ObservationIgnored var keywordsChangedDuringLoad = KeywordsChangedDuringLoad()
    @ObservationIgnored var foldersLabeledDuringLoad: [Int64: Folder] = [:]
    @ObservationIgnored var selectionGeneration = 0
    @ObservationIgnored var currentSnapshot: LibrarySnapshot? {
        didSet { updateDockProgress() }
    }
    /// The snapshot that was read together with `folderList`. While a job runs,
    /// it can be older than `currentSnapshot`.
    @ObservationIgnored var folderListSnapshot: LibrarySnapshot?
    @ObservationIgnored var folderListReadAt = ContinuousClock.now
    /// The newest check of an opened folder that waits for the one that runs.
    @ObservationIgnored var pendingOpenedFolderCheck: OpenedFolderCheck?
    /// Waits a moment before a check that made way looks whether it can go on.
    @ObservationIgnored let pauseBeforeContinuing: @Sendable () async throws -> Void
    /// Waits before `ChangeChecks` looks whether a check is due.
    @ObservationIgnored let pauseBeforeDueCheck: @Sendable (Duration) async throws -> Void
    /// Waits between two connection checks while the NAS is away (`recoverOnce`).
    @ObservationIgnored let pauseBetweenConnectionChecks: @Sendable () async throws -> Void
    /// Makes up for what an outage kept from loading. Nil while there is nothing to make up for.
    @ObservationIgnored var recovery: Task<Void, Never>?
    @ObservationIgnored var outage = OutageLosses()
    /// Whether the user dismissed the message about an outage that isn't over yet.
    @ObservationIgnored var hasDismissedOutage = false
    @ObservationIgnored var thumbnailTasks: [Int64: Task<Void, Never>] = [:]
    @ObservationIgnored var thumbnailRetiredTasks: [Int64: [Task<Void, Never>]] = [:]
    @ObservationIgnored var thumbnailRequests: [Int64: ThumbnailRequest] = [:]
    @ObservationIgnored var thumbnailOwners: [Int64: [UUID: ThumbnailPriority]] = [:]
    @ObservationIgnored var thumbnailPriorities: [Int64: ThumbnailPriority] = [:]
    /// How urgent the thumbnails are that are loaded and wait to be decoded, or are being decoded.
    @ObservationIgnored var thumbnailDecodePriorities: [Int64: CurrentThumbnailPriority] = [:]
    @ObservationIgnored var thumbnailGenerations: [Int64: Int] = [:]
    /// The items with a loaded thumbnail, by when it was last shown.
    @ObservationIgnored var thumbnailRecency = RecencyList()
    /// What their decoded pictures take in memory.
    @ObservationIgnored var thumbnailLoadedBytes: Int64 = 0
    /// Works for as long as the model holds it.
    @ObservationIgnored var thumbnailMemoryObserver: (any Sendable)?
    @ObservationIgnored var nextThumbnailGeneration = 0
    @ObservationIgnored var pendingItemLoads: Set<Int64> = []
    @ObservationIgnored var queuedItemLoadIDs: Set<Int64> = []
    @ObservationIgnored var itemLoadFlushTask: Task<Void, Never>?
    @ObservationIgnored var itemLoadGeneration = 0
    @ObservationIgnored var isDrainingThumbnailCacheCapUpdates = false
    @ObservationIgnored var pendingThumbnailCacheCapBytes: Int64?
    /// Goes up with every other order and every change of `showsSubfolders`.
    @ObservationIgnored var sortRevision = 0 {
        // `use` says so if it is another order too.
        didSet { placeChanges.expectPhotos(because: .subfolders) }
    }
    /// The order the user asked for last, until it is shown.
    @ObservationIgnored var pendingOrder: PendingOrder?
    @ObservationIgnored var lastOrderRequest = 0
    /// The order of the session that `folderContents` shows, or nil for a sorted folder
    /// on its own.
    @ObservationIgnored var shownOrder: OrderingUpdate?
    /// The seed of the random order that was shown last. It is still there after its
    /// session was closed for one of another folder.
    @ObservationIgnored var shownSeed: ShuffleSeed?
    /// Only a result with a higher revision is shown.
    @ObservationIgnored var shownOrderRevision = 0
    /// The result with the highest revision so far. It may still have to wait.
    @ObservationIgnored var newestOrder: OrderingUpdate?
    @ObservationIgnored var queuedOrderRefreshes: [OrderingRefresh] = []
    @ObservationIgnored var orderRefreshTask: Task<Void, Never>?
    /// How many changes of the order are reading a page now. They need the labels
    /// in `labelsSetDuringLoad` too, so a library load must not clear them.
    @ObservationIgnored var runningPageReads = 0
    /// Asks each grid and filmstrip which items it shows now. Asking when it
    /// matters is safer than keeping a list that every scroll has to update.
    @ObservationIgnored var visibleItemIDsByView: [UUID: @MainActor () -> [Int64]] = [:]
    /// Changes when the user makes another photo active, a folder is opened, or the library is
    /// refreshed or cleared, but not when only the other selected photos change. That ends a Reveal in Finder or Open
    /// in External Player that still waits for the NAS, so that the next photo or folder can have
    /// one at once. It also ends when its photo is gone (`endMediaItemActionIfPhotoIsGone`).
    @ObservationIgnored var mediaActionRevision = 0 {
        didSet {
            mediaActionLookup?.cancel()
            isPerformingMediaItemAction = false
        }
    }
    /// Finds the file or folder for the newest of these commands.
    @ObservationIgnored var mediaActionLookup: Task<MediaActionTarget, any Error>?
    /// The photo or video that the newest of these commands is about, as the user saw it. Nil
    /// for a folder.
    @ObservationIgnored var mediaActionItem: MediaItem?
    var hasStarted = false
    /// How many bytes of decoded thumbnails to keep, for the grid, the filmstrip and Loupe
    /// view together.
    ///
    /// A 6K display shows about 330 of the smallest ones in a full-screen window. With
    /// 512 by 384 pixels of 4 bytes each, that is 260 MB. The default is twice that, so one
    /// can scroll a whole screen away and back without loading any again.
    let thumbnailMemoryByteLimit: Int64
    let thumbnailMemoryCountLimit: Int
    /// How many photos and videos keep their details in memory, about 2 KB each.
    /// It must be well above what is on screen, and above the number of
    /// thumbnails in memory, because releasing the details releases those too.
    let loadedItemLimit: Int

    /// Creates the production app model backed by the default local catalog.
    public convenience init() {
        self.init(
            // No test covers this line, because that would change the Dock.
            dockProgress: DockProgress(icon: SystemDockIcon()),
            thumbnailCacheSettingsStore: ThumbnailCacheSettingsStore(),
            sortPreferenceStore: FolderSortPreferenceStore(),
            shuffleSettingsStore: ShuffleSettingsStore(defaults: .standard),
            loupeDefaults: .standard,
            browserStateStore: BrowserStateStore(),
            catalogBackupSettings: UserDefaultsCatalogBackupSettingsStore()
        )
    }

    /// Without `openEnvironment`, the model opens the default local catalog with
    /// the cache limit saved in `thumbnailCacheSettingsStore`, in the folders that
    /// the file manager names. That one comes from a closure, because the catalog is opened
    /// off the main thread and Swift doesn't let a `FileManager` go there.
    ///
    /// Settings are kept in memory unless a store is passed. All test runs on
    /// this Mac share one `UserDefaults.standard`, so a test that saved a
    /// setting there would change the outcome of others.
    init(
        openEnvironment: (@Sendable () throws -> AppEnvironment)? = nil,
        pauseBeforeOpeningText: @escaping @Sendable () async -> Void = {
            try? await Task.sleep(for: .seconds(1))
        },
        folderPicker: any FolderPicker = OpenPanelFolderPicker(),
        dockProgress: DockProgress? = nil,
        pollInterval: Duration = .milliseconds(400),
        folderListInterval: Duration = .seconds(5),
        scheduledRescansEnabled: Bool = true,
        pauseBeforeDueCheck: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        },
        pauseBeforeContinuing: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: ChangeChecks.pauseLength)
        },
        pauseBetweenPhotoCounts: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: .seconds(5))
        },
        pauseBetweenConnectionChecks: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: .seconds(30))
        },
        thumbnailMemoryByteLimit: Int64 = 512 << 20,
        thumbnailMemoryCountLimit: Int = 4096,
        loadedItemLimit: Int = 5_000,
        thumbnailCacheSettingsStore: ThumbnailCacheSettingsStore = .ephemeral(),
        sortPreferenceStore: FolderSortPreferenceStore = .ephemeral(),
        shuffleSettingsStore: ShuffleSettingsStore = .ephemeral(),
        orderProgressDelay: Duration = .milliseconds(500),
        loupeDefaults: UserDefaults? = nil,
        browserStateStore: BrowserStateStore? = nil,
        browserStateSaveDelay: Duration = .milliseconds(350),
        catalogBackupSettings: any CatalogBackupSettingsStore = EphemeralCatalogBackupSettingsStore(),
        makeBackupsWithoutCatalog: (@Sendable (_ isCatalogDamaged: Bool) -> CatalogBackups?)? = nil,
        makeNewCatalog: (@Sendable () throws -> Void)? = nil,
        catalogBackupLaunchDelay: Duration = .seconds(60),
        catalogBackupCheckInterval: Duration = .seconds(5 * 60),
        makeFileManager: @escaping @Sendable () -> FileManager = { .default }
    ) {
        self.pauseBeforeOpeningText = pauseBeforeOpeningText
        if let openEnvironment {
            self.openEnvironment = { _ in try openEnvironment() }
        } else {
            self.openEnvironment = { willUpgradeCatalog in
                try AppEnvironment.openDefault(
                    thumbnailCacheSettingsStore: thumbnailCacheSettingsStore,
                    shuffleSettingsStore: shuffleSettingsStore,
                    catalogBackupSettings: catalogBackupSettings,
                    fileManager: makeFileManager(),
                    willUpgradeCatalog: willUpgradeCatalog
                )
            }
        }
        self.folderPicker = folderPicker
        self.dockProgress = dockProgress
        self.pollInterval = pollInterval
        self.folderListInterval = folderListInterval
        self.scheduledRescansEnabled = scheduledRescansEnabled
        self.pauseBeforeDueCheck = pauseBeforeDueCheck
        self.pauseBeforeContinuing = pauseBeforeContinuing
        self.folderCounting = PacedCount(pause: pauseBetweenPhotoCounts)
        self.keywordCounting = PacedCount(pause: pauseBetweenPhotoCounts)
        self.pauseBetweenConnectionChecks = pauseBetweenConnectionChecks
        self.makeBackupsWithoutCatalog = makeBackupsWithoutCatalog ?? { isDamaged in
            AppBuild.current.backsUpCatalog
                ? AppEnvironment.makeCatalogBackups(of: nil, isDamaged: isDamaged, settings: catalogBackupSettings)
                : nil
        }
        self.makeNewCatalog = makeNewCatalog ?? {
            try AppEnvironment.startAnew(
                at: AppCatalogLocation.defaultDatabaseURL(build: .current, fileManager: makeFileManager()))
        }
        self.catalogBackupLaunchDelay = catalogBackupLaunchDelay
        self.catalogBackupCheckInterval = catalogBackupCheckInterval
        self.thumbnailCacheSettingsStore = thumbnailCacheSettingsStore
        self.sortPreferenceStore = sortPreferenceStore
        self.shuffleSettingsStore = shuffleSettingsStore
        self.orderProgressDelay = orderProgressDelay
        self.shuffleSettings = shuffleSettingsStore.loadSettings()
        self.shufflePresets = shuffleSettingsStore.loadPresets()
        self.loupeDefaults = loupeDefaults
        // Not `bool(forKey:)`, which is false for a setting that was never saved.
        self.enlargesSmallPhotos = loupeDefaults?.object(forKey: Self.enlargesSmallPhotosKey) as? Bool ?? true
        self.showsFilmstrip = loupeDefaults?.object(forKey: Self.showsFilmstripKey) as? Bool ?? true
        self.filmstripSize = FilmstripSize(defaults: loupeDefaults)
        self.showsRightPanel = loupeDefaults?.bool(forKey: Self.showsRightPanelKey) ?? false
        self.expandsKeywording = loupeDefaults?.object(forKey: Self.expandsKeywordingKey) as? Bool ?? true
        self.expandsRecentKeywords = loupeDefaults?.object(forKey: Self.expandsRecentKeywordsKey) as? Bool ?? true
        self.expandsKeywordList = loupeDefaults?.object(forKey: Self.expandsKeywordListKey) as? Bool ?? true
        self.expandsCollections = loupeDefaults?.object(forKey: Self.expandsCollectionsKey) as? Bool ?? true
        self.recentKeywordIDs = loupeDefaults?.array(forKey: Self.recentKeywordsKey) as? [Int64] ?? []
        self.chosenKeywordSetting = (loupeDefaults?.object(forKey: Self.chosenKeywordKey) as? Int64)
            .map { ChosenKeyword(.existing($0)) }
        let resolvedBrowserStateStore = browserStateStore ?? BrowserStateStore.ephemeral()
        self.browserStateStore = resolvedBrowserStateStore
        self.browserStateWriter = BrowserStateWriter(store: resolvedBrowserStateStore)
        self.browserStateSaveDelay = browserStateSaveDelay
        self.savedBrowserState = resolvedBrowserStateStore.load()
        self.thumbnailCacheSettings = thumbnailCacheSettingsStore.load()
        let sortOrder = sortPreferenceStore.load()
        self.folderSortOrder = sortOrder
        // Until version 0.1.3, only a random order could show them.
        self.showsSubfolders = sortPreferenceStore.showsSubfolders {
            sortOrder == .random && shuffleSettingsStore.savedSettingsIncludeSubfolders
        }
        self.thumbnailMemoryByteLimit = thumbnailMemoryByteLimit
        self.thumbnailMemoryCountLimit = thumbnailMemoryCountLimit
        self.loadedItemLimit = loadedItemLimit
    }
}
