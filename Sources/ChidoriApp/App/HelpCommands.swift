import SwiftUI

/// Takes macOS's own item out of the Help menu. chidori has no help book, so it would only
/// open a message that there is no help. macOS keeps the menu with its search field, which
/// finds the items of all menus.
public struct HelpCommands: Commands {
    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .help) {}
    }
}
