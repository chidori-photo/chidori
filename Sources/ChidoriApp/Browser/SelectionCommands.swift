import AppKit
import SwiftUI

/// The Edit menu's items for the selection, with the keys of Lightroom Classic
/// (DESIGN.md, "Keyboard"). Select All is there already, and
/// `LibraryApplication` sends it to the photos.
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
            SelectionMenuItems.unlessElsewhere(than: model.panels?.window) { model.selectItem(nil) }
        }
        .keyboardShortcut("d", modifiers: .command)
        .disabled(model.selection.isEmpty)
        Button("Select Only the Active Photo") {
            model.selectItem(model.selectedItemID)
        }
        .keyboardShortcut("d", modifiers: [.command, .shift])
        .disabled(model.selection.count < 2)
        // The others are never disabled. A menu takes its keys even then, so they
        // couldn't be typed into a text field.
        Button("Deselect the Active Photo") {
            Self.ifForPhotos {
                model.selectedItemID.map(model.toggleItem)
            }
        }
        .keyboardShortcut("/", modifiers: [])
        Divider()
        Button("Previous Photo") {
            step(forward: false)
        }
        .keyboardShortcut(.leftArrow, modifiers: [])
        Button("Next Photo") {
            step(forward: true)
        }
        .keyboardShortcut(.rightArrow, modifiers: [])
        Button("First Photo") {
            Self.ifForPhotos { model.selectFirstItem() }
        }
        .keyboardShortcut(.home, modifiers: [])
        Button("Last Photo") {
            Self.ifForPhotos { model.selectLastItem() }
        }
        .keyboardShortcut(.end, modifiers: [])
    }

    private func step(forward: Bool) {
        Self.ifForPhotos {
            // The grid scrolls no further than it has to if it moves by itself.
            if model.loupe == nil, let grid = NSApp.currentEvent?.window?.firstResponder as? ThumbnailCollectionView {
                forward ? grid.moveRight(nil) : grid.moveLeft(nil)
            } else {
                model.stepToPhoto(forward: forward)
            }
        }
    }

    /// Runs the action, unless its key was pressed while something other than the
    /// photos has the keyboard: a text, the folder list or a control. macOS asks the
    /// menu first, so the key has to be handed on to that.
    static func ifForPhotos(event: NSEvent? = NSApp.currentEvent, _ action: () -> Void) {
        guard let event, event.type == .keyDown, let window = event.window else {
            // The item was chosen with the mouse.
            return action()
        }
        guard let focused = window.firstResponder, focused !== window else {
            // Nothing has the keyboard. A sheet or the settings aren't about photos.
            if let content = window.contentView, showsPhotos(content) {
                action()
            }
            return
        }
        if focused is any PhotoKeyView {
            action()
        } else {
            focused.keyDown(with: event)
        }
    }

    /// Runs the action, unless its key was pressed while a text has the keyboard, or in
    /// a sheet or another window than `library`. The photos don't need to have it, so
    /// that a panel can hide itself.
    ///
    /// - Parameter isCharacter: The key also types something, unlike F6. Then it goes on to
    ///   whatever has the keyboard, because macOS asks the menu first.
    static func unlessTyping(
        in library: NSWindow?, isCharacter: Bool = false, event: NSEvent? = NSApp.currentEvent,
        _ action: () -> Void
    ) {
        if let event, event.type == .keyDown {
            // A key goes to the sheet if there is one, because that is a window too.
            // While a text field is edited, an `NSText` has the keyboard for it.
            guard let window = event.window, window === library, !(window.firstResponder is NSText) else {
                if isCharacter {
                    handOn(event)
                }
                return
            }
        }
        action()
    }

    /// Gives a key that the menu took to whatever has the keyboard, as if no item had it.
    static func handOn(_ event: NSEvent) {
        if let focused = event.window?.firstResponder, focused !== event.window {
            focused.keyDown(with: event)
        }
    }

    /// Runs the action, unless its key was pressed in a sheet or another window than
    /// `library`. For keys with ⌘, which also work while a text has the keyboard.
    static func unlessElsewhere(
        than library: NSWindow?, event: NSEvent? = NSApp.currentEvent, _ action: () -> Void
    ) {
        // A key goes to the sheet if there is one, because that is a window too.
        guard event?.type != .keyDown || event?.window != nil && event?.window === library else {
            return
        }
        action()
    }

    private static func showsPhotos(_ view: NSView) -> Bool {
        view is any PhotoKeyView || view.subviews.contains(where: showsPhotos)
    }
}

/// A view that shows photos: the grid, the filmstrip and the large photo. While one of
/// them has the keyboard, keys without ⌘ are about the photos.
///
/// `AnyObject` and more is implied by `NSView`: only its subclasses can be one.
protocol PhotoKeyView: NSView {}
