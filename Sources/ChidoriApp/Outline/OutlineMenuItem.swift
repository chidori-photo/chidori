import AppKit

/// One item of the menu that a right-click opens.
struct OutlineMenuItem {
    let title: String
    let isEnabled: Bool
    var isChecked = false
    /// Whether a line is above it.
    var startsGroup = false
    /// Whether it deletes something. Only SwiftUI's menus have a look for that.
    var isDestructive = false
    /// Always shown, so only for one that says something, such as the color of a label.
    var image: NSImage?
    /// The tooltip. An item that is off for a moment says there why.
    var help: String?
    /// If there are any, the item opens a menu with them and does nothing itself.
    var submenu: [OutlineMenuItem] = []
    var action: @MainActor () -> Void = {}
}

/// An `NSMenuItem` normally sends a message to a target object. This one is its
/// own target and runs a closure.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(_ item: OutlineMenuItem) {
        run = item.action
        super.init(title: item.title, action: #selector(choose), keyEquivalent: "")
        target = self
        isEnabled = item.isEnabled
        state = item.isChecked ? .on : .off
        image = item.image
        // Since macOS 27, menus hide most images. macOS has some of its own for commands,
        // and still decides about those.
        if item.image != nil, #available(macOS 27, *) {
            preferredImageVisibility = .visible
        }
        toolTip = item.help
        if !item.submenu.isEmpty {
            let menu = NSMenu()
            // Otherwise AppKit decides by itself which items are enabled.
            menu.autoenablesItems = false
            item.submenu.forEach { menu.addItem(ClosureMenuItem($0)) }
            submenu = menu
        }
    }

    required init(coder: NSCoder) {
        fatalError("Menu items are only made in code")
    }

    @objc private func choose() {
        run()
    }
}
