import SwiftUI

/// Puts the list of all keys in place of macOS's own item in the Help menu. chidori has no help
/// book, so that one would only open a message that there is no help. macOS keeps the menu's search
/// field, which finds the items of all menus.
public struct HelpCommands: Commands {
    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .help) {
            KeyListButton()
        }
    }
}
