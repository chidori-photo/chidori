import AppKit
import SwiftUI

/// The Edit menu's items for the selection, with the keys of Lightroom Classic
/// (DESIGN.md, "Keyboard"). Select All is there already: macOS sends it to the
/// focused view.
public struct SelectionCommands: Commands {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        CommandGroup(after: .pasteboard) {
            SelectionMenuItems(model: model)
        }
    }
}

/// What chidori adds to the Edit menu, as a view so that tests can make a menu of it.
struct SelectionMenuItems: View {
    let model: AppModel

    var body: some View {
        Divider()
        Button("Select None") {
            model.selectItem(nil)
        }
        .keyboardShortcut("d", modifiers: .command)
        .disabled(model.selection.isEmpty)
        Button("Select Only the Active Photo") {
            model.selectItem(model.selectedItemID)
        }
        .keyboardShortcut("d", modifiers: [.command, .shift])
        .disabled(model.selection.count < 2)
        // The next three are never disabled. A menu takes its keys even then, so they
        // couldn't be typed into a text field.
        Button("Deselect the Active Photo") {
            Self.ifForPhotos {
                model.selectedItemID.map(model.toggleItem)
            }
        }
        .keyboardShortcut("/", modifiers: [])
        Divider()
        Button("First Photo") {
            Self.ifForPhotos { model.selectFirstItem() }
        }
        .keyboardShortcut(.home, modifiers: [])
        Button("Last Photo") {
            Self.ifForPhotos { model.selectLastItem() }
        }
        .keyboardShortcut(.end, modifiers: [])
    }

    /// Runs the action, unless its key was pressed while something other than the
    /// photos has the keyboard: a text, the folder list or a control. macOS asks the
    /// menu first, so the key has to be handed on to that.
    static func ifForPhotos(event: NSEvent? = NSApp.currentEvent, _ action: () -> Void) {
        guard let event, event.type == .keyDown, let window = event.window,
              let focused = window.firstResponder, focused !== window,
              !(focused is ThumbnailCollectionView) else {
            // Also when the item was chosen with the mouse, or nothing has the keyboard.
            return action()
        }
        focused.keyDown(with: event)
    }
}
