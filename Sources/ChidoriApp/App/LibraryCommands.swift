import SwiftUI

/// The Library menu: every indexing action, with keyboard shortcuts (#121), the
/// color label of the selected folders, and the details.
///
/// An item is enabled exactly when its button is, because both ask
/// `AppModel.canPerform`. The buttons have no shortcuts of their own, or a key
/// press would have two owners.
public struct LibraryCommands: Commands {
    let model: AppModel

    /// `AppModel.libraryMenu` must not use it as well.
    static let detailsShortcut = KeyboardShortcut("i", modifiers: [.command, .control])

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        CommandMenu("Library") {
            LibraryMenuItems(model: model)
        }
    }
}

/// What is in the Library menu, as a view so that tests can make a menu of it.
struct LibraryMenuItems: View {
    let model: AppModel

    var body: some View {
        // The groups and items keep their places, so those identify them.
        ForEach(Array(model.libraryMenu.enumerated()), id: \.offset) { index, group in
            if index > 0 {
                Divider()
            }
            ForEach(Array(group.enumerated()), id: \.offset) { _, item in
                Button(item.title) {
                    if let control = item.control {
                        model.perform(control)
                    }
                }
                .keyboardShortcut(item.shortcut)
                .disabled(item.control.map(model.canPerform) != true)
            }
        }
        Divider()
        let labels = model.selectionLabelMenu
        Menu(labels.title) {
            ColorLabelMenuItems(isChecked: labels.isChecked) { label in
                Task { await model.setFolderLabel(label, for: labels) }
            }
        }
        .disabled(!model.canLabelFolders(labels))
        Button("Index Details") {
            model.showDetails()
        }
        .keyboardShortcut(LibraryCommands.detailsShortcut)
        .disabled(!model.hasLibrary)
    }
}
