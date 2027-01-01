import AppKit
import SwiftUI

/// Makes the Edit menu's own Undo and Redo work for photos, the labels of folders, keywords and smart collections.
///
/// These two items ask the window that has the keyboard, and the window asks its
/// `UndoManager`: whether there is something to undo, what it is called, and then to do
/// it. A sheet and the settings are windows of their own, so they never ask this one.
/// A text that is edited has its own `UndoManager` too.
struct PhotoUndo: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> PhotoUndoView {
        PhotoUndoView(model: model)
    }

    func updateNSView(_ view: PhotoUndoView, context: Context) {}
}

/// An empty view, which keeps the window's `UndoManager` at what the model can undo.
///
/// The real history is in `UndoableChanges`. The manager only gets one entry for Undo and
/// one for Redo, which are replaced after every change.
final class PhotoUndoView: NSView {
    private let model: AppModel
    /// Ends by itself when it is released.
    private var focusObservation: NSKeyValueObservation?
    private var isMovingRedo = false

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        followModel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // The manager doesn't keep this view alive.
        window?.undoManager?.removeAllActions()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusObservation = window?.observe(\.firstResponder) { [weak self] _, _ in
            // AppKit changes it on the main thread, which the compiler can't know.
            MainActor.assumeIsolated { self?.updateMenu() }
        }
        updateMenu()
    }

    /// Updates the menu whenever something changes that `undoMenu` reads. The closure
    /// `onChange` is called once and before the change, hence the task and the new call.
    private func followModel() {
        withObservationTracking {
            _ = model.undoMenu
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateMenu()
                self?.followModel()
            }
        }
    }

    private func updateMenu() {
        guard let window, let manager = window.undoManager else {
            return
        }
        manager.removeAllActions()
        // A text field that has nothing to undo would pass ⌘Z on to this manager.
        guard !(window.firstResponder is NSText) else {
            return
        }
        let menu = model.undoMenu
        // Otherwise it would put both into one group, and undo them together.
        manager.groupsByEvent = false
        defer { manager.groupsByEvent = true }
        for (direction, name) in [(UndoDirection.undo, menu.undo), (.redo, menu.redo)] {
            if let name {
                manager.beginUndoGrouping()
                register(direction, in: manager)
                manager.setActionName(name)
                manager.endUndoGrouping()
            }
        }
        if menu.redo != nil {
            // Only undoing something makes it something to redo.
            isMovingRedo = true
            manager.undo()
            isMovingRedo = false
        }
    }

    private func register(_ direction: UndoDirection, in manager: UndoManager) {
        manager.registerUndo(withTarget: self) { view in
            if view.isMovingRedo {
                view.register(direction, in: manager)
            } else {
                view.perform(direction)
            }
        }
    }

    /// Runs when the user chooses the menu item or presses its key.
    ///
    /// A key that is held down counts once. Otherwise it would take back one change after
    /// the other before the user could see what happens.
    func perform(_ direction: UndoDirection, event: NSEvent? = NSApp.currentEvent) {
        if event?.type != .keyDown || event?.isARepeat == false {
            model.takeBack(direction)
        }
        // The manager has used up its entry. It can only get a new one once it is done.
        Task { updateMenu() }
    }
}
