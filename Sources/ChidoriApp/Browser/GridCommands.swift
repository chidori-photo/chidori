import SwiftUI

/// The View menu's items for the sidebar and the photo grid, so that the keyboard
/// reaches everything the grid's toolbar offers.
public struct GridCommands: Commands {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        // Hide Sidebar, with the system's shortcut.
        SidebarCommands()
        CommandGroup(after: .sidebar) {
            GridMenuItems(model: model)
        }
    }
}

/// What chidori adds to the View menu, as a view so that tests can make a menu of it.
struct GridMenuItems: View {
    let model: AppModel

    var body: some View {
        Divider()
        Menu("Sort By") {
            FolderSortMenuItems(model: model)
        }
        .disabled(model.openContents == nil)
        Button("Larger Thumbnails") {
            model.stepThumbnailSize(1)
        }
        // The key with the plus sign, without Shift. With "+", macOS would only
        // react to Shift as well.
        .keyboardShortcut("=", modifiers: .command)
        .disabled(!model.canStepThumbnailSize(1))
        Button("Smaller Thumbnails") {
            model.stepThumbnailSize(-1)
        }
        .keyboardShortcut("-", modifiers: .command)
        .disabled(!model.canStepThumbnailSize(-1))
        Divider()
    }
}
