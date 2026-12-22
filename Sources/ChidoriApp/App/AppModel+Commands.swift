import SwiftUI

/// One item of the Library menu.
struct LibraryMenuItem {
    let title: String
    /// Nil if the item has nothing to act on.
    let control: LibraryStatusControl?
    var shortcut: KeyboardShortcut?
}

/// The indexing actions, which the status bar, the menus and the folder's header
/// share.
extension AppModel {
    /// What the status bar says and offers now, or nil without a root folder.
    var libraryStatus: LibraryStatus? { nil }

    /// Whether the action can be started now.
    func canPerform(_ control: LibraryStatusControl) -> Bool { false }

    /// Starts an action, or asks first.
    func perform(_ control: LibraryStatusControl) {
    }

    /// What Index Folder does with the folders selected in the tree.
    var selectionIndexAction: LibraryIndexAction? {
        folderList.indexAction(for: selectedFolderIDs)
    }

    /// The Library menu, in groups that a line separates.
    var libraryMenu: [[LibraryMenuItem]] { [] }

    /// The menu that a right-click in the folder tree opens.
    func folderMenu(for folderIDs: [Int64]) -> [OutlineMenuItem] { [] }
}
