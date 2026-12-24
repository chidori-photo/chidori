import AppKit

/// The running app. macOS has one object for it, which finds out what a menu item acts on.
///
/// The Edit menu's Select All is macOS's own. It starts at the view with the keyboard and
/// takes the first one that can select everything. In the folder tree that would be the
/// folders, and the list in the right panel is SwiftUI's own view, which can't be changed.
/// So this answers first: Select All means the photos, wherever the keyboard is.
///
/// It must be made before anything else asks for `NSApplication.shared` (`Chidori.init`).
public class LibraryApplication: NSApplication {
    /// The menu asks this to know whether the item is enabled. Nil disables it.
    public override func target(forAction action: Selector, to target: Any?, from sender: Any?) -> Any? {
        let usual = super.target(forAction: action, to: target, from: sender)
        guard action == #selector(selectAll(_:)), target == nil else {
            return usual
        }
        if let window = keyWindow, let library = Self.library(in: window), !(window.firstResponder is NSText) {
            return library.photos == nil ? nil : library
        }
        // From a sheet, macOS goes on to the window behind it.
        if let window = (usual as? NSView)?.window, window !== keyWindow, Self.library(in: window) != nil {
            return nil
        }
        return usual
    }

    /// Runs the menu item. macOS doesn't call the function above for that.
    public override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        guard action == #selector(selectAll(_:)), target == nil else {
            return super.sendAction(action, to: target, from: sender)
        }
        guard let target = self.target(forAction: action, to: nil, from: sender) else {
            return false
        }
        return super.sendAction(action, to: target, from: sender)
    }

    private static func library(in window: NSWindow) -> LibraryPanelsView? {
        func find(in view: NSView) -> LibraryPanelsView? {
            view as? LibraryPanelsView ?? view.subviews.lazy.compactMap(find).first
        }
        return window.contentView.flatMap(find)
    }
}
