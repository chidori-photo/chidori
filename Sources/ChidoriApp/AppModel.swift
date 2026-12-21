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

    typealias Opener = @Sendable () throws -> AppEnvironment

    private(set) var phase: Phase = .opening
    private(set) var libraryState: LibraryState = .loading
    private(set) var isAddingRootFolder = false
    private(set) var rootFolderError: RootFolderActionError?

    private let openEnvironment: Opener
    private let folderPicker: any FolderPicker
    @ObservationIgnored private var environment: AppEnvironment?
    @ObservationIgnored private var loadGeneration = 0
    private var hasStarted = false

    init(
        openEnvironment: @escaping Opener = { try AppEnvironment.openDefault() },
        folderPicker: any FolderPicker = OpenPanelFolderPicker()
    ) {
        self.openEnvironment = openEnvironment
        self.folderPicker = folderPicker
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
