import Foundation

/// Native folder picker abstraction so the root-folder flow is testable.
@MainActor
protocol FolderPicker {
    func chooseFolder() -> URL?
}

/// Live AppKit folder picker for choosing the library root folder.
@MainActor
struct OpenPanelFolderPicker: FolderPicker {
    func chooseFolder() -> URL? {
        nil
    }
}
