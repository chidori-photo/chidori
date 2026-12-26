#if DEBUG
import AppKit
import Testing

/// Context menus without opening them. An open one would hold up the main thread until
/// somebody closes it.
@MainActor
extension HostedApp {
    /// The menu that a right-click at this place in the window opens, or nil if none does.
    func menu(onRightClickAt point: NSPoint) throws -> NSMenu? {
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        // As AppKit does: the view under the pointer, or else the next one around it.
        let views = sequence(first: window.contentView?.superview?.hitTest(point)) { $0?.superview }
        let menu = views.lazy.prefix { $0 != nil }.compactMap { $0?.menu(for: event) }.first
        menu?.update()
        return menu
    }

    /// Catches the menu that macOS is about to open for VoiceOver or a key.
    func menu(openedBy action: () -> Void) throws -> NSMenu? {
        var opened: NSMenu?
        let forVoiceOver: @convention(block) (AnyObject, NSMenu, NSEvent, NSView) -> Void = { _, menu, _, _ in
            opened = menu
        }
        let forKey: @convention(block) (NSMenu, AnyObject?, NSView?) -> Void = { menu, _, _ in opened = menu }
        let methods = [
            (try #require(class_getClassMethod(NSMenu.self, #selector(NSMenu.popUpContextMenu(_:with:for:)))),
             imp_implementationWithBlock(forVoiceOver)),
            // Has no public name. If macOS renames it, this fails before a menu can open.
            (try #require(class_getInstanceMethod(NSMenu.self, Selector(("_popUpMenuWithContext:forView:")))),
             imp_implementationWithBlock(forKey)),
        ]
        let originals = methods.map { method_setImplementation($0.0, $0.1) }
        defer { zip(methods, originals).forEach { method_setImplementation($0.0, $1) } }
        action()
        opened?.update()
        return opened
    }

    /// Also of a menu that has been open for a while.
    func choose(_ title: String, in menu: NSMenu) throws {
        let index = menu.indexOfItem(withTitle: title)
        try #require(index >= 0, "\(title) in \(menu.items.map(\.title))")
        menu.performActionForItem(at: index)
    }
}
#endif
