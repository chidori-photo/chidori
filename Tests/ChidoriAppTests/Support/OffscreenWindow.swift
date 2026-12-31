import AppKit
import SwiftUI

/// A view in a window that is never shown. Keyboard shortcuts work there too, so a
/// test can check which button a key belongs to.
///
/// macOS opens a question over it all the same, and only a `PretendWindow` keeps that invisible.
///
/// A test in which the view lets VoiceOver say something belongs in `WindowTests`. All tests
/// share `Announcement`, so another one that runs at the same time would record it.
@MainActor
final class OffscreenWindow {
    enum Key: UInt16 {
        case returnKey = 36
        case escape = 53

        var characters: String { self == .escape ? "\u{1b}" : "\r" }
    }

    private let window: PretendWindow

    init(_ view: some View, width: CGFloat = 1_000, height: CGFloat = 800) {
        window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        // SwiftUI describes its controls to assistive apps only while one is
        // running. This makes it do so here too.
        describeScrolledContent()
        window.contentView = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        window.layoutIfNeeded()
    }

    /// The question that is open over it.
    var question: NSWindow? { window.question }

    /// How much room the view needs from top to bottom.
    var contentHeight: CGFloat {
        window.layoutIfNeeded()
        return window.contentView?.fittingSize.height ?? 0
    }

    /// Presses a key as the window handles it, and returns whether a button took it.
    func press(_ key: Key) -> Bool {
        window.layoutIfNeeded()
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key.characters,
            charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.rawValue)
        else { return false }
        return window.performKeyEquivalent(with: event)
    }

    /// Presses a button as VoiceOver does, and returns whether there is one.
    func pressButton(_ name: String) -> Bool {
        guard let button = control(.button, name) else {
            return false
        }
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
        return true
    }

    /// The same for a check box.
    func pressCheckBox(_ name: String) -> Bool {
        guard let checkBox = control(.checkBox, name) else {
            return false
        }
        _ = checkBox.perform(NSSelectorFromString("accessibilityPerformPress"))
        return true
    }

    /// The switches of a form, from top to bottom. They are AppKit's own, so a click changes them
    /// before anything else decides whether that holds.
    func switches() -> [NSSwitch] {
        window.layoutIfNeeded()
        func all(_ view: NSView) -> [NSSwitch] {
            ((view as? NSSwitch).map { [$0] } ?? []) + view.subviews.flatMap(all)
        }
        return (window.contentView.map(all) ?? [])
            .sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
    }

    /// Nil if there is no such button. One that opens a menu counts too.
    func isButtonEnabled(_ name: String) -> Bool? {
        let button = control(.button, name) ?? control(.menuButton, name)
        return button?.value(forKey: "accessibilityEnabled") as? Bool
    }

    private func control(_ role: NSAccessibility.Role, _ name: String) -> NSObject? {
        window.layoutIfNeeded()
        func search(_ element: NSObject) -> NSObject? {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else {
                return nil
            }
            // The title of a menu's button has a style.
            func text(_ key: String) -> String? {
                let value = element.value(forKey: key)
                return (value as? NSAttributedString)?.string ?? value as? String
            }
            if element.value(forKey: "accessibilityRole") as? String == role.rawValue,
               ["accessibilityLabel", "accessibilityTitle"].contains(where: { text($0) == name }) {
                return element
            }
            return (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).lazy.compactMap(search).first
        }
        return window.contentView.flatMap(search)
    }

    /// What VoiceOver finds, by role: the names of the controls, and the texts.
    func spokenNames(_ role: NSAccessibility.Role) -> [String] {
        window.layoutIfNeeded()
        var found: [String] = []
        // SwiftUI's accessibility elements only answer Objective-C messages, so
        // they are asked by name.
        func collect(_ element: NSObject) {
            // Rows of AppKit's lists don't answer.
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else {
                return
            }
            if element.value(forKey: "accessibilityRole") as? String == role.rawValue {
                let names = ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap {
                    element.value(forKey: $0) as? String
                }
                found.append(names.first { !$0.isEmpty } ?? "")
            }
            let children = element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []
            children.forEach(collect)
        }
        window.contentView.map(collect)
        return found
    }

    /// What VoiceOver says after the name of an element, or nil if there is none with that name.
    func spokenValue(of name: String) -> String? {
        window.layoutIfNeeded()
        func search(_ element: NSObject) -> String? {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else {
                return nil
            }
            if element.value(forKey: "accessibilityLabel") as? String == name,
               // Of a bar, `accessibilityValue` is a number.
               let value = element.value(forKey: "accessibilityValueDescription") as? String {
                return value
            }
            return (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).lazy.compactMap(search).first
        }
        return window.contentView.flatMap(search)
    }

    /// The tooltips, which VoiceOver also knows as help.
    func tooltips() -> [String] {
        window.layoutIfNeeded()
        var found: [String] = []
        func collect(_ element: NSObject) {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return }
            if element.responds(to: NSSelectorFromString("accessibilityHelp")),
               let help = element.value(forKey: "accessibilityHelp") as? String, !help.isEmpty {
                found.append(help)
            }
            (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(collect)
        }
        window.contentView.map(collect)
        return found
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}
