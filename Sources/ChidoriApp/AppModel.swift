import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Main-actor startup and workspace state for the app shell.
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
                return "Choose folders inside the root folder, not the volume itself."
            case .folderLocation(.unsupportedVolume):
                return "This volume can't be used. Choose folders on the root folder's SMB share or local Mac volume."
            case .decoderUnavailable:
                return "Photo metadata tools aren't available. Check the chidori install, then resume indexing."
            case .interruptionFailed:
                return "chidori couldn't pause indexing safely. Reopen the app and check coverage before continuing."
            case .jobAlreadyActive:
                return "Indexing is already queued or running."
            case .failed:
                return "Indexing stopped unexpectedly. Check that the volume is available, then resume or try again."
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

    private let openEnvironment: Opener
    private let folderPicker: any FolderPicker
    private let pollInterval: Duration
    @ObservationIgnored private var environment: AppEnvironment?
    @ObservationIgnored private var loadGeneration = 0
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
            await loadLibrary(using: environment)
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
        guard !isAddingRootFolder, let environment else {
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
    }

    /// Resumes the active queued or interrupted job without changing its scope.
    func resumeIndexing() async {
    }

    /// Queues and runs only folders that are not indexed yet or are stale.
    func indexRemaining() async {
    }

    /// Queues and runs one known folder subtree.
    func indexFolder(_ folderID: Int64) async {
    }

    /// Opens the native multi-folder picker, resolves chosen subfolders under
    /// the root, and queues them as the explicit scope before indexing.
    func chooseFoldersToIndex() async {
    }

    /// Asks the running index job to pause; the catalog interrupts it and marks
    /// in-progress folders stale so it can resume later.
    func cancelIndexing() {
    }

    private func loadLibrary(using environment: AppEnvironment) async {
        loadGeneration += 1
        let generation = loadGeneration
        do {
            let snapshot = try await Task.detached(priority: .userInitiated) {
                try environment.getLibrarySnapshot.execute()
            }.value
            guard generation == loadGeneration else {
                return
            }
            libraryState = snapshot.rootFolder == nil ? .noRootFolder : .ready(snapshot)
        } catch {
            guard generation == loadGeneration else {
                return
            }
            libraryState = .failed(.catalogReadFailed)
        }
    }
}
