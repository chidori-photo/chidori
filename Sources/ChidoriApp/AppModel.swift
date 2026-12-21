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
                return "This volume can't be used. Choose a folder on the SMB share or a local Mac volume."
            case .folderLocation(.invalidFolderPath), .failed:
                return "That folder can't be used. Choose the folder again."
            case .rootAlreadyExists:
                return "A root folder is already added."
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
            phase = .ready(environment)
        } catch let error as AppStartupError {
            phase = .failed(error)
        } catch {
            phase = .failed(.unexpected)
        }
    }

    /// Opens the native folder picker, resolves the selected folder, and adds
    /// it as the catalog's single root folder.
    func addRootFolder() async {
        rootFolderError = .failed
    }
}
