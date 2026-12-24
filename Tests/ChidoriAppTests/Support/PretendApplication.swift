import AppKit
import Testing
@testable import ChidoriApp

/// The app of the tests. macOS doesn't bring it to the front, so none of its windows would
/// ever be the one that gets the keys and the menu's commands. Here that is the
/// `PretendWindow` that a test puts in front.
final class PretendApplication: LibraryApplication {
    override var keyWindow: NSWindow? { windows.first { $0.isKeyWindow } }
    /// While a sheet has the keys, this is the window behind it. macOS looks there next.
    override var mainWindow: NSWindow? { windows.first { $0.isMainWindow && !$0.isKeyWindow } ?? keyWindow }

    /// Whether the app pretends to be the one in front. Only then, AppKit draws the frame of
    /// the keyboard focus, and SwiftUI's buttons react to the space bar.
    static var isInFront = false
    override var isActive: Bool { Self.isInFront || super.isActive }

    /// A process has a single app object, and other tests may have made it already. So this
    /// changes the class of that one. It adds no stored property, for which there is no room.
    static func install() throws {
        let app = NSApplication.shared
        if app is PretendApplication { return }
        let current: AnyClass = try #require(object_getClass(app))
        if current === NSApplication.self {
            object_setClass(app, PretendApplication.self)
        } else {
            // SwiftUI observes it, for which macOS made a subclass. Swift doesn't offer the
            // function that changes what that one inherits from, so it is looked up by name.
            try #require(class_getSuperclass(current) === NSApplication.self)
            typealias SetSuperclass = @convention(c) (AnyClass, AnyClass) -> AnyClass?
            // -2 stands for all libraries that are loaded (`RTLD_DEFAULT`).
            let symbol = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "class_setSuperclass"))
            _ = unsafeBitCast(symbol, to: SetSuperclass.self)(current, PretendApplication.self)
        }
        try #require(app is PretendApplication)
    }
}

/// How the user chooses a menu item.
enum MenuUse: CaseIterable {
    case key, mouse
}

/// Uses Select All as macOS puts it into the Edit menu: it has no target, so the app looks
/// for one. Returns whether the item is enabled.
@MainActor
func chooseSelectAll(with use: MenuUse) throws -> Bool {
    try PretendApplication.install()
    let menu = NSMenu()
    let item = menu.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
    menu.update()
    switch use {
    case .mouse where item.isEnabled:
        menu.performActionForItem(at: 0)
    case .mouse:
        break
    case .key:
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        _ = menu.performKeyEquivalent(with: event)
    }
    return item.isEnabled
}
