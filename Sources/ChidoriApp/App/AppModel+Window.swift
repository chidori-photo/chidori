import AppKit
import SwiftUI

/// What closing the window and opening it again does. All of chidori's work goes on without
/// the window (`AppModel.work`), and what the window shows is in the model anyway. So this is
/// only about what the views know or do themselves.
extension AppModel {
    /// The window is there, for the first time or again.
    func windowDidOpen() {
        guard isWindowClosed else {
            return
        }
        isWindowClosed = false
        // `windowDidClose` let go of the thumbnails. SwiftUI shows the same views as before, and
        // updates them only if something has changed for them.
        thumbnails.letViewsAskAgain()
        if problems.detailsRequest != nil {
            // Asked for while the window was closed. Later, once its toolbar is there.
            Task { showDetails() }
        }
        updateMenuBar()
        compareIfNeeded()
    }

    func windowDidClose() {
        isWindowClosed = true
        // They closed with it. SwiftUI leaves the request there, and also one that couldn't open
        // them, such as in full screen. The next window would open them by itself.
        problems.detailsRequest = nil
        releaseThumbnails()
        collections.comparison.stop()
        // The sidebar stays in the window, and nothing tells it that the pointer left.
        sections.sidebar.letGo()
        // SwiftUI keeps the views, but doesn't say for how long. New ones would know no place.
        restoreScroll(browserScrollAnchors, because: .window)
        updateMenuBar()
    }

    /// SwiftUI looks at the items of the menu bar only when macOS asks, such as when a menu
    /// opens. Until then, a key would do what it did the last time. A key that was gray would
    /// even stay dead after the window is back.
    private func updateMenuBar() {
        // Later, because SwiftUI is updating its views now.
        Task {
            for menu in NSApplication.shared.mainMenu?.items.compactMap(\.submenu) ?? [] {
                menu.delegate?.menuNeedsUpdate?(menu)
            }
        }
    }

    /// The key of a menu item that is about the window, or nil while that is closed. For keys
    /// without ⌘: a gray item would still take them from the Settings window.
    func keyInWindow(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> KeyboardShortcut? {
        isWindowClosed ? nil : KeyboardShortcut(key, modifiers: modifiers)
    }
}

extension View {
    /// Like `onChange`, but if the value changes while the window is closed, the action runs
    /// once the window is back. So VoiceOver tells what the user can then read.
    ///
    /// SwiftUI runs an `onChange` late by itself if the closed window keeps its views, but not in new
    /// ones, and it doesn't know what something else has said meanwhile. So both compare with the
    /// value that was told last.
    ///
    /// - Parameters:
    ///   - name: For a value that something else can say while the window is closed
    ///     (`sayAboutBackups`).
    ///   - file: Swift fills in where the call is, which tells the values apart.
    func onNews<Value: Equatable>(
        of value: Value, in model: AppModel, as name: String? = nil, file: String = #fileID, line: Int = #line,
        _ action: @escaping (_ old: Value, _ new: Value) -> Void
    ) -> some View {
        let source = name ?? "\(file):\(line)"
        func tell(_ old: Value, _ new: Value) {
            let told = model.toldValues[source] as? Value ?? old
            model.toldValues[source] = new
            if told != new {
                action(told, new)
            }
        }
        return onChange(of: value, tell).onAppear { tell(value, value) }
    }
}
