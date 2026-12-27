import AppKit
import SwiftUI
import ChidoriDomain

/// A line in the menu of smart collections: one of them, or a collection folder with those in it.
enum CollectionChoice: Equatable {
    case collection(Int64, String)
    case folder(String, [CollectionChoice])

    /// Those that a rule can name, in the order of the sidebar. A folder in which nothing is left
    /// is left out too.
    static func choices(
        in nodes: [OutlineNodeSnapshot<CollectionRowID>], context: RuleContext
    ) -> [CollectionChoice] {
        nodes.compactMap { node in
            switch node.id {
            case .collection(let id): return context.canOffer(id) ? .collection(id, node.title) : nil
            case .folder:
                let inside = choices(in: node.children, context: context)
                return inside.isEmpty ? nil : .folder(node.title, inside)
            }
        }
    }
}

/// The menu for the value of a rule about another smart collection. Collection folders are
/// submenus, which a menu that shows what is chosen can't have. So this one has a title of its own.
struct RuleCollectionMenu: NSViewRepresentable {
    let title: String
    let choices: [CollectionChoice]
    /// What the menu says if there are none.
    let noChoice: String
    let chosen: Int64?
    let place: RulePlace
    let onChoose: (Int64) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = RulePopUpButton(frame: .zero, pullsDown: true)
        button.focus = place.focus
        button.setAccessibilityLabel("Smart collection")
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The name is at the end of the path.
        button.cell?.lineBreakMode = .byTruncatingHead
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.onChoose = onChoose
        place.focus.register(button, row: place.row, column: place.column)
        let shown = Coordinator.Shown(title: title, choices: choices, noChoice: noChoice, chosen: chosen)
        guard coordinator.shown != shown else {
            return
        }
        coordinator.shown = shown
        let menu = NSMenu()
        // Otherwise AppKit decides by itself which items are enabled.
        menu.autoenablesItems = false
        // Macs show the first item of such a menu as the title of the button.
        menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        coordinator.add(choices, to: menu)
        if choices.isEmpty {
            let line = NSMenuItem(title: noChoice, action: nil, keyEquivalent: "")
            line.isEnabled = false
            menu.addItem(line)
        }
        button.menu = menu
        button.setAccessibilityValue(title)
        button.toolTip = title
    }

    @MainActor
    final class Coordinator: NSObject {
        /// What the menu was made of.
        struct Shown: Equatable {
            let title: String
            let choices: [CollectionChoice]
            let noChoice: String
            let chosen: Int64?
        }

        var onChoose: (Int64) -> Void = { _ in }
        var shown: Shown?

        func add(_ choices: [CollectionChoice], to menu: NSMenu) {
            for choice in choices {
                switch choice {
                case .collection(let id, let title):
                    let item = NSMenuItem(title: title, action: #selector(choose), keyEquivalent: "")
                    item.target = self
                    item.representedObject = id
                    item.state = id == shown?.chosen ? .on : .off
                    menu.addItem(item)
                case .folder(let title, let inside):
                    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    let submenu = NSMenu()
                    add(inside, to: submenu)
                    item.submenu = submenu
                    menu.addItem(item)
                }
            }
        }

        @objc func choose(_ item: NSMenuItem) {
            if let id = item.representedObject as? Int64 { onChoose(id) }
        }
    }
}
