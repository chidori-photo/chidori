import SwiftUI

/// The Library menu: every indexing action, with keyboard shortcuts (#121), the
/// color label of the selected folders, Reveal in Finder for one, the details, deleting the
/// highlighted smart collection and a backup.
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
                .disabled(item.control.map { model.canPerform($0) && !(model.isWindowClosed && $0.needsWindow) } != true)
            }
        }
        Divider()
        folderItems
            .disabled(model.isWindowClosed)
        Divider()
        Button("Back Up Now") {
            Task { await model.backUpCatalogFromMenu() }
        }
        .disabled(!model.canBackUpCatalog)
    }

    /// For the folders and the smart collection selected in the window, and the details there.
    @ViewBuilder
    private var folderItems: some View {
        let labels = model.selectionLabelMenu
        Menu(labels.menuBarTitle) {
            ColorLabelMenuItems(text: model.labelText, isChecked: labels.isChecked) { label in
                // At once, so that quitting right after it waits for it.
                Task.immediate { await model.setFolderLabel(label, for: labels) }
            }
        }
        .disabled(!model.canLabelFolders(labels))
        // Without a key: ⌘R is about the active photo everywhere (DESIGN.md, "Keyboard").
        Button("Reveal Folder in Finder") {
            if let folder = model.folderToReveal(among: model.selectedFolderIDs) {
                Task { await model.revealFolder(folder.id) }
            }
        }
        .disabled(!model.canRevealFolder(model.selectedFolderIDs))
        Button("Index Details") {
            model.showDetails()
        }
        .keyboardShortcut(LibraryCommands.detailsShortcut)
        .disabled(!model.hasLibrary)
        Divider()
        Button(CollectionText.new) {
            Task { await model.newSmartCollection() }
        }
        .keyboardShortcut("n")
        .disabled(!model.canEditCollections)
        Button("Edit Rules…") {
            if let collection = model.collections.highlightedCollection {
                Task { await model.editRules(of: collection) }
            }
        }
        .disabled(model.collections.highlightedCollection == nil || !model.canEditCollections)
        Button("Delete Smart Collection…") {
            if let collection = model.collections.highlightedCollection {
                model.askToDelete(collection)
            }
        }
        .disabled(model.collections.highlightedCollection == nil || model.collections.isAsking)
    }
}
