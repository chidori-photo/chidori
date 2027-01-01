import SwiftUI

/// The two menu items that close many nodes of a tree at once. The folder tree, the collections and the
/// Keyword List have them, in the context menu and in the menu bar.
///
/// They only change which nodes are open (`OutlineMemory`), and never what is selected or open in the window.
@MainActor
struct OutlineClosing<ID: Hashable & Sendable> {
    /// What the titles call the nodes, such as "Folders".
    let name: String
    let nodes: [OutlineNodeSnapshot<ID>]
    let memory: OutlineMemory<ID>
    /// The node around another one, or nil at the top level.
    let parent: (ID) -> ID?
    /// The node whose photos the window shows, if it is in this tree.
    var openID: ID?
    /// The node that the user right-clicked, or else the highlighted one.
    var clickedID: ID?
    /// Whether the nodes at the top level stay open, because there is only one that everything is in.
    var keepsTopLevel = false
    /// Why nothing can be closed now, such as while the list is hidden.
    var whyOff: String?

    var items: [OutlineMenuItem] {
        // Where nothing can be open, as in the Keyword List, the menu is about the node itself.
        let target = openID ?? clickedID
        return [
            item(
                "Close Other \(name)", keeping: target.map(way) ?? [],
                whyOff: whyOff ?? (target == nil ? "Nothing in this list is highlighted." : nil),
                whyNothing: "Nothing else is open in this list."),
            item("Close All \(name)", keeping: [], whyOff: whyOff, whyNothing: "Everything in this list is closed."),
        ]
    }

    private func item(
        _ title: String, keeping way: Set<ID>, whyOff: String?, whyNothing: String
    ) -> OutlineMenuItem {
        let kept = keepsTopLevel ? way.union(nodes.map(\.id)) : way
        let whyOff = whyOff ?? (isOneOpen(in: nodes, besides: kept) ? nil : whyNothing)
        return OutlineMenuItem(title: title, isEnabled: whyOff == nil, help: whyOff) {
            memory.close(allBut: kept, showing: clickedID ?? openID)
        }
    }

    /// A node with everything that it is in.
    private func way(to id: ID) -> Set<ID> {
        var way: Set<ID> = [id]
        var next = parent(id)
        while let current = next, way.insert(current).inserted {
            next = parent(current)
        }
        return way
    }

    /// Whether the user sees an open node that isn't one of these. Ends at the first one, and otherwise has
    /// only looked at the top level and at what is directly in `kept`, however many nodes there are.
    private func isOneOpen(in nodes: [OutlineNodeSnapshot<ID>], besides kept: Set<ID>) -> Bool {
        // The memory isn't observable, so this makes SwiftUI ask again when something was opened or closed.
        _ = memory.revision.number
        return nodes.contains { node in
            !node.children.isEmpty && memory.openIDs.contains(node.id)
                && (!kept.contains(node.id) || isOneOpen(in: node.children, besides: kept))
        }
    }
}

/// Goes up when a node of a tree is opened or closed. Apart from `OutlineMemory`, so that only a view
/// that reads it is updated then.
@MainActor
@Observable
final class OutlineRevision {
    var number = 0
}

/// Items of a tree's menu as SwiftUI's menus have them.
struct OutlineMenuButtons: View {
    let items: [OutlineMenuItem]

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if item.startsGroup {
                Divider()
            }
            Button(item.title, role: item.isDestructive ? .destructive : nil, action: item.action)
                .disabled(!item.isEnabled)
                .help(item.help ?? "")
        }
    }
}

/// The items in the menu bar. A view of its own, so that opening a node updates nothing else of the menu.
struct OutlineClosingItems<ID: Hashable & Sendable>: View {
    let closing: () -> OutlineClosing<ID>

    var body: some View { OutlineMenuButtons(items: closing().items) }
}
