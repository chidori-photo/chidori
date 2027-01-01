import SwiftUI

/// The Library menu: every indexing action, with keyboard shortcuts (#121), the
/// color label of the selected folders, Reveal in Finder for one, the details, the event log,
/// the smart collections and their folders, and a backup.
///
/// An item is enabled exactly when its button is, because both ask
/// `AppModel.canPerform`. The buttons have no shortcuts of their own, or a key
/// press would have two owners.
public struct LibraryCommands: Commands {
    let model: AppModel
    /// Brings the window to the front, or opens it again (`LibraryAppDelegate.showWindow`).
    let showWindow: @MainActor () -> Void

    /// `AppModel.libraryMenu` must not use it as well.
    nonisolated static let detailsShortcut = KeyboardShortcut("i", modifiers: [.command, .control])

    public init(model: AppModel, showWindow: @escaping @MainActor () -> Void) {
        self.model = model
        self.showWindow = showWindow
    }

    public var body: some Commands {
        CommandMenu("Library") {
            LibraryMenuItems(model: model, showWindow: showWindow)
        }
    }
}

/// What is in the Library menu, as a view so that tests can make a menu of it.
struct LibraryMenuItems: View {
    let model: AppModel
    var showWindow: @MainActor () -> Void = {}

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
        Button("Index Details") {
            if model.isWindowClosed {
                showWindow()
            }
            model.showDetails()
        }
        .keyboardShortcut(LibraryCommands.detailsShortcut)
        // Also without the window, because nothing else says what is wrong with the library.
        .disabled(!model.hasLibrary)
        // Also without a library or its window, because the log is a file of its own.
        OpenWindowButton("Event Log", windowID: EventLogView.windowID)
        // Without a library, the window says that there is none.
        OpenWindowButton(StatisticsView.title, windowID: StatisticsView.windowID)
        Divider()
        collectionItems
            .disabled(model.isWindowClosed)
        Divider()
        Button("Back Up Now") {
            Task { await model.backUpCatalogFromMenu() }
        }
        .disabled(!model.canBackUpCatalog)
    }

    /// For the folders selected in the window, and the message about the open one.
    @ViewBuilder
    private var folderItems: some View {
        let labels = model.selectionLabelMenu
        Menu(labels.menuBarTitle) {
            ColorLabelMenuItems(text: model.labelText, isChecked: labels.isChecked) { label in
                // At once, so that quitting right after it waits for it.
                Task.immediate { await model.setFolderLabel(label, for: labels.folderIDs) }
            }
        }
        .disabled(labels.folderIDs.isEmpty)
        // Without a key: ⌘R is about the active photo everywhere (docs/design/keyboard.md).
        Button("Reveal Folder in Finder") {
            if let folder = model.folderToReveal(among: model.selectedFolderIDs) {
                Task { await model.revealFolder(folder.id) }
            }
        }
        .disabled(!model.canRevealFolder(model.selectedFolderIDs))
        OutlineClosingItems { model.closingFolders() }
        Button("Dismiss Message about This Folder") { model.dismissFolderMessage() }
            .disabled(!model.hasFolderMessage)
    }

    @ViewBuilder
    private var collectionItems: some View {
        Button(CollectionText.new) {
            Task { await model.newSmartCollection() }
        }
        .keyboardShortcut("n")
        .disabled(!model.canEditCollections)
        let folder = model.folderForCollection(among: model.selectedFolderIDs)
        Button(CollectionText.newForFolder) {
            if let folder {
                Task { await model.newSmartCollection(for: folder) }
            }
        }
        .disabled(folder == nil || !model.canEditCollections)
        .help(model.whyNoCollection(for: model.selectedFolderIDs) ?? "")
        Button(CollectionText.newFolder) {
            model.newCollectionFolder()
        }
        .disabled(!model.canEditCollections)
        Button("Edit Rules…") {
            if let collection = model.collections.highlightedCollection {
                Task { await model.editRules(of: collection) }
            }
        }
        .disabled(model.collections.highlightedCollection == nil || !model.canEditCollections)
        Button("\(CollectionText.renameTitle(isFolder: model.collections.highlightedFolder != nil))…") {
            if let entry = model.collections.highlightedEntry {
                model.askToRename(entry)
            }
        }
        .disabled(model.collections.highlightedEntry == nil || model.collections.isAsking)
        Button(CollectionText.newLikeThis) {
            if let collection = model.collections.highlightedCollection {
                Task { await model.newSmartCollection(like: collection) }
            }
        }
        .disabled(model.collections.highlightedCollection == nil || !model.canEditCollections)
        Button("Duplicate Smart Collection") {
            if let collection = model.collections.highlightedCollection {
                model.duplicate(collection)
            }
        }
        .disabled(model.collections.highlightedCollection == nil || model.collections.isAsking)
        MoveCollectionMenu(model: model)
        let isOff = model.collections.highlightedEntry == nil || model.collections.isAsking
        Button(model.collections.highlightedFolder == nil ? "Delete Smart Collection…" : CollectionText.deleteFolder) {
            deleteHighlightedCollection()
        }
        // Elsewhere, ⌘⌫ belongs to the text fields and to the Keyword List.
        .keyboardShortcut(
            isOff || !model.collections.hasKeyboard ? nil : KeyboardShortcut(.delete, modifiers: .command))
        .disabled(isOff)
        OutlineClosingItems { model.closingCollections() }
    }

    /// As with the Keyword List, the menu bar can still have the key after the list has lost the
    /// keyboard. So the key then goes on to what has it now, and also from another window. The other
    /// way around, the list knows ⌘⌫ itself (`OutlineTreeController.onCommandDelete`).
    private func deleteHighlightedCollection() {
        // Without ⌘, it is the Return key that chose the item in the open menu.
        if let event = NSApp.currentEvent, event.type == .keyDown, event.modifierFlags.contains(.command),
           !model.collections.hasKeyboard || event.window !== model.panels?.window {
            SelectionMenuItems.handOn(event)
        } else if let entry = model.collections.highlightedEntry {
            model.askToDelete(entry)
        }
    }
}
