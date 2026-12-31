#if DEBUG
import AppKit
import Testing
@testable import ChidoriApp

/// Context menus without opening them. An open one would hold up the main thread until
/// somebody closes it.
@MainActor
extension HostedApp {
    /// The menu that a right-click at this place in the window opens, or nil if none does.
    ///
    /// - Parameter whileOpen: Runs while the menu is open, as far as the views know.
    func menu(onRightClickAt point: NSPoint, whileOpen: ((NSMenu) throws -> Void)? = nil) throws -> NSMenu? {
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        // As AppKit does: the view under the pointer, or else the next one around it.
        let views = sequence(first: window.contentView?.superview?.hitTest(point)) { $0?.superview }
        let found = views.lazy.prefix { $0 != nil }.compactMap { view in view?.menu(for: event).map { (view, $0) } }.first
        guard let (view, menu) = found else {
            return nil
        }
        // As `LibraryAppDelegate` does.
        model.menuDidOpen()
        menu.updateAsWhenOpening()
        if let whileOpen {
            // AppKit tells the view whose menu it is.
            view?.willOpenMenu(menu, with: event)
            defer { view?.didCloseMenu(menu, with: event) }
            try whileOpen(menu)
        }
        return menu
    }

    /// Catches the menu that macOS is about to open for VoiceOver or a key.
    ///
    /// - Parameter whileOpen: Runs while the menu is open, as far as the views know.
    func menu(whileOpen: ((NSMenu) -> Void)? = nil, openedBy action: () -> Void) throws -> NSMenu? {
        var opened: NSMenu?
        func open(_ menu: NSMenu, in view: NSView?) {
            opened = menu
            model.menuDidOpen()
            // AppKit tells the view that the menu is opened for.
            if let whileOpen, let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                view?.willOpenMenu(menu, with: event)
                whileOpen(menu)
                view?.didCloseMenu(menu, with: event)
            }
        }
        let forVoiceOver: @convention(block) (AnyObject, NSMenu, NSEvent, NSView) -> Void = { _, menu, _, view in
            open(menu, in: view)
        }
        let forKey: @convention(block) (NSMenu, AnyObject?, NSView?) -> Void = { menu, _, view in open(menu, in: view) }
        let methods = [
            (try #require(class_getClassMethod(NSMenu.self, #selector(NSMenu.popUpContextMenu(_:with:for:)))),
             imp_implementationWithBlock(forVoiceOver)),
            // Has no public name. If macOS renames it, this fails before a menu can open.
            (try #require(class_getInstanceMethod(NSMenu.self, NSSelectorFromString("_popUpMenuWithContext:forView:"))),
             imp_implementationWithBlock(forKey)),
        ]
        let originals = methods.map { method_setImplementation($0.0, $0.1) }
        defer { zip(methods, originals).forEach { method_setImplementation($0.0, $1) } }
        action()
        opened?.updateAsWhenOpening()
        return opened
    }

    /// Also of a menu that has been open for a while.
    func choose(_ title: String, in menu: NSMenu) throws {
        let index = menu.indexOfItem(withTitle: title)
        try #require(index >= 0, "\(title) in \(menu.items.map(\.title))")
        menu.performActionForItem(at: index)
    }
}

@MainActor
extension NSMenu {
    /// What AppKit does right before a menu opens.
    func updateAsWhenOpening() {
        delegate?.menuNeedsUpdate?(self)
        update()
    }
}
#endif
