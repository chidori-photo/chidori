import AppKit

/// Native folder picker abstraction so the root-folder flow is testable.
@MainActor
protocol FolderPicker {
    func chooseFolder() -> URL?
    func chooseFolders(inside root: URL) -> [URL]
}

/// Where a folder is compared to the root folder.
enum IndexFolderPosition: Equatable {
    case inside
    case root
    case above
    case outside

    init(of url: URL, root: URL) {
        self = .inside
    }
}

/// Live AppKit folder picker for choosing the library root folder.
@MainActor
struct OpenPanelFolderPicker: FolderPicker {
    func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Choose Folder"
        panel.message = "Choose the folder that holds your photo library."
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
        panel.prompt = "Choose Folders"
        panel.message = "Choose one or more folders inside the root folder to index first."
        return panel.runModal() == .OK ? panel.urls : []
    }
}
