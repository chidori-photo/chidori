import AppKit

/// Native folder picker abstraction so the root-folder flow is testable.
@MainActor
protocol FolderPicker {
    func chooseFolder() -> URL?
    /// Asks for the folder on the NAS where catalog backups go.
    func chooseBackupFolder() -> URL?
    /// Asks for folders to index, starting in the root folder.
    func chooseFolders(inside root: URL) -> [URL]
}

/// Where a folder is compared to the root folder.
///
/// It only compares the paths, so it never waits for the NAS. Indexing checks
/// the chosen folders again, including their volume (`ChooseIndexSubtrees`).
enum IndexFolderPosition: Equatable {
    case inside
    case root
    /// The root folder is somewhere inside this folder.
    case above
    case outside

    init(of url: URL, root: URL) {
        let folder = url.pathComponents
        let root = root.pathComponents
        // `zip` stops at the end of the shorter path.
        let sharesPath = zip(folder, root).allSatisfy {
            $0.compare($1, options: .caseInsensitive) == .orderedSame
        }
        if !sharesPath {
            self = .outside
        } else if folder.count > root.count {
            self = .inside
        } else {
            self = folder.count == root.count ? .root : .above
        }
    }

    /// Folders above the root folder stay enabled, because they lead back to it.
    var isEnabledInPicker: Bool {
        self != .outside
    }

    /// Why the folder can't be indexed, or nil when it can.
    var problem: AppModel.IndexingActionError? {
        switch self {
        case .inside:
            return nil
        case .root:
            return .invalidSelection
        case .above, .outside:
            return .notUnderRoot
        }
    }
}

/// Live AppKit folder picker for choosing the library root folder.
@MainActor
struct OpenPanelFolderPicker: FolderPicker {
    func chooseFolder() -> URL? {
        chooseFolder(message: "Choose the folder that holds your photo library.")
    }

    func chooseBackupFolder() -> URL? {
        chooseFolder(message: "Choose a folder on the NAS for the backups of your catalog. It must be outside your photo library.")
    }

    private func chooseFolder(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Choose Folder"
        panel.message = message
        // The choose button is disabled while the picker is up, so a second
        // queued click cannot open a second panel.
        return panel.runModal() == .OK ? panel.url : nil
    }

    func chooseFolders(inside root: URL) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.directoryURL = root
        panel.prompt = "Choose Folders"
        panel.message = "Choose one or more folders in “\(root.lastPathComponent)” to index. Their subfolders are included."
        // The panel doesn't keep its delegate alive, so do it here until the
        // panel closes.
        let delegate = IndexFolderPanelDelegate(root: root)
        panel.delegate = delegate
        return withExtendedLifetime(delegate) {
            panel.runModal() == .OK ? panel.urls : []
        }
    }
}

/// Keeps the picker's choice inside the root folder.
@MainActor
private final class IndexFolderPanelDelegate: NSObject, NSOpenSavePanelDelegate {
    private let root: URL

    init(root: URL) {
        self.root = root
    }

    /// Dims folders for which this returns false.
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        IndexFolderPosition(of: url, root: root).isEnabledInPicker
    }

    /// Runs when the user confirms. Throwing shows the message on the panel and
    /// keeps it open.
    func panel(_ sender: Any, validate url: URL) throws {
        guard let problem = IndexFolderPosition(of: url, root: root).problem else {
            return
        }
        throw NSError(
            domain: "chidori.folder-picker",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: problem.userMessage]
        )
    }
}
