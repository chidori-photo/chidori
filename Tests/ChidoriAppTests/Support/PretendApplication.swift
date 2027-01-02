import AppKit
import Synchronization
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
    static var isInFront: Bool {
        get { front.withLock { $0 } }
        set { front.withLock { $0 = newValue } }
    }
    private nonisolated static let front = Mutex(false)
    /// Any thread may ask for this and the next one, for the same reason as with `PretendWindow`.
    override nonisolated var isActive: Bool {
        Self.front.withLock { $0 } || answerOfMacOS(#selector(getter: NSApplication.isActive))
    }

    /// Whether Keyboard Navigation is on in System Settings: Tab goes to all controls, and Space
    /// presses them.
    static var hasKeyboardNavigation: Bool {
        get { navigation.withLock { $0 } }
        set { navigation.withLock { $0 = newValue } }
    }
    private nonisolated static let navigation = Mutex(false)
    override nonisolated var isFullKeyboardAccessEnabled: Bool {
        Self.navigation.withLock { $0 } || answerOfMacOS(#selector(getter: NSApplication.isFullKeyboardAccessEnabled))
    }

    /// What `super` says, which Swift allows only on the main thread here.
    private nonisolated func answerOfMacOS(_ name: Selector) -> Bool {
        typealias Getter = @convention(c) (NSApplication, Selector) -> Bool
        return unsafeBitCast(NSApplication.instanceMethod(for: name), to: Getter.self)(self, name)
    }

    /// What the user did that the app hasn't handled yet.
    static var waitingEvents: [NSEvent] = []

    /// Only looking is pretended. macOS runs the main thread's loop for this and stops it again,
    /// which would end the test process. The app has a loop of its own and goes on.
    override func nextEvent(
        matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode, dequeue: Bool
    ) -> NSEvent? {
        guard !dequeue else {
            return super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: true)
        }
        return Self.waitingEvents.first { mask.contains(NSEvent.EventTypeMask(type: $0.type)) }
    }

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
