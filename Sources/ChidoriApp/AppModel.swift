import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Main-actor startup, onboarding and indexing state for the app shell.
@MainActor
@Observable
final class AppModel {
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

    enum RootFolderActionError: Equatable, Sendable {
        case folderLocation(FolderLocationError)
        case rootAlreadyExists
        case failed

        var userMessage: String {
            switch self {
            case .folderLocation(.volumeRootSelected):
                return "Choose a folder inside the volume, not the volume itself."
            case .folderLocation(.volumeNotMounted):
                return "That volume isn't mounted. Mount it in Finder, then choose the folder again."
            case .folderLocation(.unsupportedVolume):
                return "This volume can't be used. Choose a folder on an SMB network share or a local Mac volume."
            case .folderLocation(.invalidFolderPath):
                return "That folder path can't be used. Choose the folder again."
            case .failed:
                return "Couldn't add that folder. Check that the folder is still available, disk space, and permissions, then try again."
            case .rootAlreadyExists:
                return "A root folder is already added. The existing folder was kept and is shown below."
            }
        }
    }

    enum IndexingActionError: Error, Equatable, Sendable {
        case folderLocation(FolderLocationError)
        case invalidSelection
        case notUnderRoot
        case volumeMismatch
        case volumeUnavailable
        case volumeDisconnected
        case decoderUnavailable
        case interruptionFailed
        case jobAlreadyActive
        case failed

        var userMessage: String {
            switch self {
            case .volumeUnavailable:
                return "The volume isn't mounted. Mount it in Finder, then try again."
            case .volumeDisconnected:
                return "The volume disconnected while indexing. Reconnect it in Finder, then resume indexing."
            case .folderLocation(.volumeNotMounted):
                return "That volume isn't mounted. Mount it in Finder, then choose the folders again."
            case .folderLocation(.volumeRootSelected), .folderLocation(.invalidFolderPath), .invalidSelection:
                return "Choose folders inside the root folder, not the root folder or volume itself."
            case .notUnderRoot:
                return "That folder isn't inside the root folder. Choose folders inside it."
            case .volumeMismatch:
                return "That folder is on a different volume. Choose folders on the same volume as the root folder."
            case .folderLocation(.unsupportedVolume):
                return "This volume can't be used. Choose folders on the root folder's SMB share or local Mac volume."
            case .decoderUnavailable:
                return "Photo metadata tools aren't available. Check the chidori install, then resume indexing."
            case .interruptionFailed:
                return "chidori couldn't pause indexing safely. Reopen the app and check coverage before continuing."
            case .jobAlreadyActive:
                return "Indexing is already queued or running."
            case .failed:
                return "Indexing stopped unexpectedly. Check that the folder is still available, disk space, and permissions, then resume or try again."
            }
        }

        var isVolumeAvailabilityError: Bool {
            switch self {
            case .volumeUnavailable, .volumeDisconnected:
                return true
            default:
                return false
            }
        }
    }

    enum BrowserError: Error, Equatable, Sendable {
        case folderNotFound
        case loadFailed

        var userMessage: String {
            switch self {
            case .folderNotFound:
                return "That folder is no longer in the catalog. Choose another folder."
            case .loadFailed:
                return "Couldn't load this folder. Try again or reopen chidori."
            }
        }
    }

    typealias Opener = @Sendable () throws -> AppEnvironment

    private(set) var phase: Phase = .opening
    private(set) var libraryState: LibraryState = .loading
    private(set) var isAddingRootFolder = false
    private(set) var rootFolderError: RootFolderActionError?
    private(set) var isIndexing = false
    private(set) var isChoosingIndexFolders = false
    private(set) var indexingError: IndexingActionError?
    private(set) var folderRows: [LibraryFolderRow] = []
    private(set) var selectedFolderID: Int64?
    private(set) var folderContents: FolderContents?
    private(set) var browserError: BrowserError?

    private let openEnvironment: Opener
    private let folderPicker: any FolderPicker
    private let pollInterval: Duration
    @ObservationIgnored private var environment: AppEnvironment?
    @ObservationIgnored private var activeIndexTask: Task<IndexingReport?, Error>?
    @ObservationIgnored private var cancelRequested = false
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var selectionGeneration = 0
    @ObservationIgnored private var currentSnapshot: LibrarySnapshot?
    private var hasStarted = false

    init(
        openEnvironment: @escaping Opener = { try AppEnvironment.openDefault() },
        folderPicker: any FolderPicker = OpenPanelFolderPicker(),
        pollInterval: Duration = .milliseconds(400)
    ) {
        self.openEnvironment = openEnvironment
        self.folderPicker = folderPicker
        self.pollInterval = pollInterval
    }

    /// Starts the one-time catalog open; later calls are no-ops.
    func start() async {
        guard !hasStarted else {
            return
        }
        hasStarted = true
        let opener = openEnvironment
        do {
            let environment = try await Task.detached(priority: .userInitiated) {
                try opener()
            }.value
            self.environment = environment
            phase = .ready(environment)
            await loadLibrary(
                using: environment,
                forceBrowserRefresh: true,
                clearBrowserError: true
            )
        } catch let error as AppStartupError {
            phase = .failed(error)
        } catch {
            phase = .failed(.unexpected)
        }
    }

    /// Opens the native folder picker, resolves the selected folder, and adds
    /// it as the catalog's single root folder.
    ///
    /// The busy flag is set before showing the picker so a queued second click
    /// cannot open a second panel or start a parallel add. Cancelling leaves
    /// any prior error untouched.
    func addRootFolder() async {
        guard !isAddingRootFolder, !isIndexing, !isChoosingIndexFolders, let environment else {
            return
        }
        isAddingRootFolder = true
        defer { isAddingRootFolder = false }
        guard let selectedURL = folderPicker.chooseFolder() else {
            return
        }
        rootFolderError = nil

        let path = selectedURL.path
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                let location = try environment.folderLocationResolver.location(
                    forFolderAtPath: path
                )
                return try environment.addRootFolder.execute(
                    AddRootFolderCommand(
                        volumeIdentity: location.volumeIdentity,
                        rootPath: location.relativePath
                    )
                )
            }.value
            await loadLibrary(using: environment)
        } catch let error as FolderLocationError {
            rootFolderError = .folderLocation(error)
        } catch CatalogError.rootFolderAlreadyExists {
            rootFolderError = .rootAlreadyExists
            await loadLibrary(using: environment)
        } catch {
            rootFolderError = .failed
        }
    }

    /// Queues a whole-root job and runs it in the background.
    func indexEverything() async {
        await runIndexing { environment in
            _ = try environment.chooseIndexScope.execute(.everything)
        }
    }

    /// Resumes the active queued or interrupted job without changing its scope.
    func resumeIndexing() async {
        await runIndexing(choose: nil)
    }

    /// Queues and runs only folders that are not indexed yet or are stale.
    func indexRemaining() async {
        await runIndexing { environment in
            _ = try environment.chooseIndexScope.executeRemaining()
        }
    }

    /// Queues and runs one known folder subtree.
    func indexFolder(_ folderID: Int64) async {
        await runIndexing { environment in
            let scope = try IndexScope.folders([folderID])
            _ = try environment.chooseIndexScope.execute(scope)
        }
    }

    /// Opens the native multi-folder picker, resolves chosen subfolders under
    /// the root, and queues them as the explicit scope before indexing.
    func chooseFoldersToIndex() async {
        guard !isIndexing, !isChoosingIndexFolders, !isAddingRootFolder, environment != nil else {
            return
        }
        isChoosingIndexFolders = true
        let urls = folderPicker.chooseFolders()
        isChoosingIndexFolders = false
        guard !urls.isEmpty else {
            return
        }
        let paths = urls.map(\.path)
        await runIndexing { environment in
            let resolver = environment.folderLocationResolver
            var locations: [FolderLocation] = []
            locations.reserveCapacity(paths.count)
            for path in paths {
                locations.append(try resolver.location(forFolderAtPath: path))
            }
            _ = try environment.chooseIndexSubtrees.execute(locations)
        }
    }

    /// Asks the running index job to pause; the catalog interrupts it and marks
    /// in-progress folders stale so it can resume later.
    ///
    /// If the scope write is still in flight, the queued job is kept and shown
    /// as queued/resumable instead of being started.
    func cancelIndexing() {
        cancelRequested = true
        activeIndexTask?.cancel()
    }

    /// Reloads the snapshot and browser, for example after the user remounts
    /// a volume. Preserves the selected folder when it still exists.
    func refreshLibrary() async {
        guard let environment else {
            return
        }
        await loadLibrary(
            using: environment,
            forceBrowserRefresh: true,
            clearBrowserError: true
        )
    }

    /// Selects one known folder and loads its current cataloged items.
    ///
    /// The selection is published immediately so a concurrent poll captures
    /// the new folder; a failed selection restores the previous folder and
    /// reports the typed error.
    func selectFolder(_ folderID: Int64) async {
        guard let environment else {
            return
        }
        selectionGeneration += 1
        let generation = selectionGeneration
        // Restore the folder whose contents are actually displayed, not an
        // earlier optimistic highlight whose load may still be in flight.
        let previousSelection = folderContents?.folder.id ?? selectedFolderID
        selectedFolderID = folderID
        do {
            let contents = try await Task.detached(priority: .userInitiated) {
                try environment.getFolderContents.execute(folderID: folderID)
            }.value
            guard generation == selectionGeneration else {
                return
            }
            folderContents = contents
            browserError = nil
        } catch {
            guard generation == selectionGeneration else {
                return
            }
            selectedFolderID = previousSelection
            if let catalogError = error as? CatalogError,
               case .folderNotFound = catalogError {
                browserError = .folderNotFound
            } else {
                browserError = .loadFailed
            }
        }
    }

    private func runIndexing(
        choose: (@Sendable (AppEnvironment) throws -> Void)?
    ) async {
        guard !isIndexing, !isChoosingIndexFolders, !isAddingRootFolder, let environment else {
            return
        }
        isIndexing = true
        cancelRequested = false
        indexingError = nil
        defer {
            activeIndexTask = nil
            cancelRequested = false
            isIndexing = false
        }

        do {
            if let choose {
                try await Task.detached(priority: .userInitiated) {
                    try choose(environment)
                }.value
                // Publish the queued scope before starting so the panel can
                // already show queued coverage and job status.
                await loadLibrary(using: environment)
            }
            // A pause requested while the picker or scope write was in flight
            // must not start the job afterwards.
            if cancelRequested {
                throw CancellationError()
            }
            try Task.checkCancellation()
            let task = Task.detached(priority: .userInitiated) {
                try await environment.indexer.runNextJob()
            }
            activeIndexTask = task
            let poller = startProgressPolling(using: environment)
            defer { poller.cancel() }
            do {
                _ = try await task.value
            } catch {
                poller.cancel()
                await poller.value
                throw error
            }
            poller.cancel()
            await poller.value
            await loadLibrary(using: environment)
        } catch is CancellationError {
            await loadLibrary(using: environment)
        } catch {
            indexingError = mapIndexingError(error)
            await loadLibrary(using: environment)
        }
    }

    /// Polls the catalog off the main actor while a job runs so coverage and
    /// folder counts update live without rewalking or blocking the window.
    private func startProgressPolling(using environment: AppEnvironment) -> Task<Void, Never> {
        let interval = pollInterval
        return Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    break
                }
                guard !Task.isCancelled else {
                    break
                }
                await self?.loadLibrary(using: environment)
            }
        }
    }

    private func mapIndexingError(_ error: Error) -> IndexingActionError {
        if let locationError = error as? FolderLocationError {
            return .folderLocation(locationError)
        }
        if let subtreeError = error as? IndexSubtreeError {
            switch subtreeError {
            case .volumeMismatch:
                return .volumeMismatch
            case .notUnderRoot:
                return .notUnderRoot
            case .noFoldersSelected, .rootFolderSelected:
                return .invalidSelection
            }
        }
        if let indexing = error as? IndexingError {
            switch indexing {
            case .volumeUnavailable:
                return .volumeUnavailable
            case .volumeDisconnected:
                return .volumeDisconnected
            case .imageDecoderUnavailable:
                return .decoderUnavailable
            case .interruptionFailed, .staleUpdateFailed:
                return .interruptionFailed
            case .fileSystemFailure:
                return .failed
            }
        }
        if let catalogError = error as? CatalogError {
            switch catalogError {
            case .indexJobAlreadyActive:
                return .jobAlreadyActive
            default:
                return .failed
            }
        }
        return .failed
    }

    private func loadLibrary(
        using environment: AppEnvironment,
        forceBrowserRefresh: Bool = false,
        clearBrowserError: Bool = false
    ) async {
        loadGeneration += 1
        let generation = loadGeneration
        let preferredSelection = selectedFolderID
        let selectionGenerationAtStart = selectionGeneration
        let previousSnapshot = currentSnapshot
        let previousContents = folderContents
        do {
            let workspace = try await Task.detached(priority: .userInitiated) {
                try Self.loadWorkspace(
                    using: environment,
                    preferredSelection: preferredSelection,
                    previousSnapshot: previousSnapshot,
                    previousContents: previousContents,
                    forceBrowserRefresh: forceBrowserRefresh
                )
            }.value
            guard generation == loadGeneration else {
                return
            }
            if workspace.snapshot.volumeStatus?.availability == .available,
               let error = indexingError,
               error.isVolumeAvailabilityError {
                indexingError = nil
            }
            currentSnapshot = workspace.snapshot
            libraryState = workspace.snapshot.rootFolder == nil
                ? .noRootFolder
                : .ready(workspace.snapshot)
            let selectionStillCurrent = selectedFolderID == preferredSelection
                && selectionGeneration == selectionGenerationAtStart
            guard let rows = workspace.rows else {
                // Snapshot-only poll: either nothing changed, or the selected
                // indexing folder's contents refreshed live.
                if selectionStillCurrent {
                    if let loadedError = workspace.browserError {
                        browserError = loadedError
                    } else if case .loaded(let contents) = workspace.contents {
                        // Keep any selection error banner visible until a
                        // successful selection or explicit refresh clears it.
                        folderContents = contents
                    }
                }
                return
            }
            folderRows = rows
            if workspace.snapshot.rootFolder == nil {
                selectedFolderID = nil
                folderContents = nil
                browserError = nil
                return
            }
            if let loadedError = workspace.browserError {
                // Attach an error only to the selection it was loaded for; a
                // stale read for an earlier folder must not mark a newer one.
                if selectionStillCurrent {
                    browserError = loadedError
                    selectedFolderID = workspace.selection
                    folderContents = nil
                }
                return
            }
            // A selection made while this workspace read was in flight owns
            // the detail pane; apply the newer snapshot and rows but keep it.
            if selectionStillCurrent {
                selectedFolderID = workspace.selection
                switch workspace.contents {
                case .unchanged:
                    break
                case .loaded(let contents):
                    folderContents = contents
                }
                if clearBrowserError {
                    browserError = nil
                }
            }
        } catch {
            guard generation == loadGeneration else {
                return
            }
            currentSnapshot = nil
            libraryState = .failed(.catalogReadFailed)
            folderRows = []
            selectedFolderID = nil
            folderContents = nil
            browserError = nil
        }
    }

    private enum ContentsUpdate: Sendable {
        case unchanged
        case loaded(FolderContents?)
    }

    private struct LoadedWorkspace: Sendable {
        let snapshot: LibrarySnapshot
        /// Nil when the snapshot was unchanged and the folder table was not reloaded.
        let rows: [LibraryFolderRow]?
        let selection: Int64?
        let contents: ContentsUpdate
        let browserError: BrowserError?
    }

    /// Loads the snapshot and, when needed, the folder list and selected folder
    /// items. Runs off the main actor.
    ///
    /// Idle polls skip browser queries. While the selected folder is indexing,
    /// its contents refresh even when aggregate coverage has not changed yet,
    /// so batches inserted mid-folder appear live. Snapshot changes reload the
    /// folder table but skip contents for an already indexed selected folder.
    nonisolated private static func loadWorkspace(
        using environment: AppEnvironment,
        preferredSelection: Int64?,
        previousSnapshot: LibrarySnapshot?,
        previousContents: FolderContents?,
        forceBrowserRefresh: Bool
    ) throws -> LoadedWorkspace {
        let snapshot = try environment.getLibrarySnapshot.execute()
        guard snapshot.rootFolder != nil else {
            return LoadedWorkspace(
                snapshot: snapshot,
                rows: [],
                selection: nil,
                contents: .loaded(nil),
                browserError: nil
            )
        }
        if !forceBrowserRefresh, snapshot == previousSnapshot {
            let selectedIsIndexing = preferredSelection != nil
                && previousContents?.folder.id == preferredSelection
                && previousContents?.folder.indexState == .indexing
            guard selectedIsIndexing, let preferredSelection else {
                return LoadedWorkspace(
                    snapshot: snapshot,
                    rows: nil,
                    selection: nil,
                    contents: .unchanged,
                    browserError: nil
                )
            }
            do {
                let contents = try environment.getFolderContents.execute(
                    folderID: preferredSelection
                )
                return LoadedWorkspace(
                    snapshot: snapshot,
                    rows: nil,
                    selection: preferredSelection,
                    contents: .loaded(contents),
                    browserError: nil
                )
            } catch {
                return LoadedWorkspace(
                    snapshot: snapshot,
                    rows: nil,
                    selection: preferredSelection,
                    contents: .unchanged,
                    browserError: mapBrowserError(error)
                )
            }
        }
        let rows = try environment.getLibraryFolders.execute()
        let selection: Int64?
        if let preferredSelection,
           rows.contains(where: { $0.folder.id == preferredSelection }) {
            selection = preferredSelection
        } else {
            selection = rows.first(where: { $0.depth == 0 })?.folder.id
                ?? rows.first?.folder.id
        }
        let selectedState = selection.flatMap { id in
            rows.first(where: { $0.folder.id == id })?.folder.indexState
        }
        let shouldLoadContents: Bool
        if forceBrowserRefresh {
            shouldLoadContents = true
        } else if let previousContents, let selection,
                  previousContents.folder.id == selection,
                  previousContents.folder.indexState == .indexed,
                  selectedState == .indexed {
            // Another folder finished: this indexed folder's contents are
            // unchanged, so avoid re-decoding a potentially large item list.
            shouldLoadContents = false
        } else {
            shouldLoadContents = true
        }
        guard shouldLoadContents else {
            return LoadedWorkspace(
                snapshot: snapshot,
                rows: rows,
                selection: selection,
                contents: .unchanged,
                browserError: nil
            )
        }
        do {
            let contents: FolderContents?
            if let selection {
                contents = try environment.getFolderContents.execute(folderID: selection)
            } else {
                contents = nil
            }
            return LoadedWorkspace(
                snapshot: snapshot,
                rows: rows,
                selection: selection,
                contents: .loaded(contents),
                browserError: nil
            )
        } catch {
            return LoadedWorkspace(
                snapshot: snapshot,
                rows: rows,
                selection: nil,
                contents: .loaded(nil),
                browserError: mapBrowserError(error)
            )
        }
    }

    nonisolated private static func mapBrowserError(_ error: Error) -> BrowserError {
        if let catalogError = error as? CatalogError,
           case .folderNotFound = catalogError {
            return .folderNotFound
        }
        return .loadFailed
    }
}
