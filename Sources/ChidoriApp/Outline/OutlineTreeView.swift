import AppKit
import SwiftUI

/// SwiftUI host for the shared AppKit outline presentation kit.
@MainActor
struct OutlineTreeView<ID: Hashable & Sendable>: NSViewRepresentable {
    let nodes: [OutlineNodeSnapshot<ID>]
    /// See `OutlineTreeController.setNodes`.
    var isNarrowed = false
    /// Another number or text here takes the list back to its start.
    var startsAgain: AnyHashable?
    /// See `OutlineTreeController.setReplacedMarks`.
    var replacedMarks: [ID: OutlineMark] = [:]
    /// See `OutlineTreeController.setReplacedDetails`.
    var replacedDetails: [OutlineDetail: OutlineDetail] = [:]
    /// See `OutlineTreeController.setCounts`.
    var counts: [ID: Int]?
    var spokenCount: (Int) -> String = { $0.formatted() }
    /// See `OutlineTreeController.checkboxes`.
    var checkboxes: OutlineCheckboxes<ID>?
    /// See `OutlineTreeController.toolTip`.
    var toolTip: ((ID) -> String?)?
    /// The selected nodes from top to bottom.
    let selection: Binding<[ID]>
    let accessibilityLabel: String
    /// Above the first row, with which it scrolls. The tree keeps the first one, which reads by itself
    /// whatever can change in it.
    var heading: AnyView?
    /// See `OutlineScrollView.rowsFollowHeading`. It stays as it is at first.
    var rowsFollowHeading = false
    /// See `OutlineTreeController.setEditor`.
    var editor: OutlineRowEditor<ID>?
    /// Finds the children of a node that the user expanded, and returns false if
    /// that failed. See `OutlineTreeController.onExpand`.
    var onExpand: ((ID) async -> Bool)?
    /// See `OutlineTreeController.expandsOnlyKnown`. It stays as it is at first.
    var expandsOnlyKnown = false
    /// The menu for the nodes that the user right-clicked.
    var menuItems: (([ID]) -> [OutlineMenuItem])?
    /// See `OutlineTreeController.closingItems`.
    var closingItems: ((ID?) -> [OutlineMenuItem])?
    /// See `OutlineTreeController.onChoose`.
    var onChoose: ((ID) -> Void)?
    /// See `OutlineTreeController.onReturn`.
    var onReturn: ((ID) -> Void)?
    /// See `OutlineTreeController.onDoubleClick`.
    var onDoubleClick: ((ID) -> Void)?
    /// Whether the user can select more than one node.
    var allowsSeveral = true
    /// What Escape does, if anything.
    var onEscape: (() -> Void)?
    /// See `OutlineTreeController.onCommandDelete`.
    var onCommandDelete: (() -> Void)?
    /// See `OutlineTreeController.onKeyboard`.
    var onKeyboard: ((Bool) -> Void)?
    /// Whether it gets the keyboard as soon as it is in a window.
    var takesKeyboard = false
    /// See `OutlineTreeController.leavesKeyboard`. It stays as it is at first.
    var leavesKeyboard = false
    /// See `OutlineDrag.rules`.
    var dragging: OutlineDragging<ID>?
    /// See `OutlineTreeController.openID`.
    var openID: ID?
    /// See `OutlineTreeController.reveal`.
    var revealed: OutlineReveal<ID>?
    /// Keeps what is open in the tree while the view is gone. It stays as it is at first.
    let memory: OutlineMemory<ID>
    /// See `OutlineScrollView.hasBackground`. It stays as it is at first.
    var hasBackground = false

    func makeCoordinator() -> Coordinator {
        Coordinator(memory: memory)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let controller = context.coordinator.controller
        controller.takesKeyboard = takesKeyboard
        controller.expandsOnlyKnown = expandsOnlyKnown
        controller.leavesKeyboard = leavesKeyboard
        controller.scrollView.hasBackground = hasBackground
        controller.scrollView.rowsFollowHeading = rowsFollowHeading
        if let heading { controller.scrollView.setHeading(OutlineHostedView(heading)) }
        context.coordinator.startsAgain = startsAgain
        update(controller)
        controller.reveal(revealed)
        // What is being edited is in view in a new list too.
        if let editor { controller.show(editor.id) }
        return controller.scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let controller = context.coordinator.controller
        update(controller)
        if context.coordinator.startsAgain != startsAgain {
            context.coordinator.startsAgain = startsAgain
            controller.scrollView.scrollToStart()
        }
        controller.reveal(revealed)
    }

    private func update(_ controller: OutlineTreeController<ID>) {
        wireCallbacks(controller)
        controller.setNodes(nodes, isNarrowed: isNarrowed)
        controller.setReplacedMarks(replacedMarks)
        controller.setReplacedDetails(replacedDetails)
        controller.setCounts(counts)
        controller.refreshCheckboxes()
        controller.setEditor(editor)
        controller.syncSelectionFromBinding(selection.wrappedValue)
        controller.outlineView.setAccessibilityLabel(accessibilityLabel)
    }

    /// Whoever offers it endless height learns how much its rows need. Otherwise it takes all it is
    /// offered.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, proposal.height == .infinity else {
            return nil
        }
        let scrollView = context.coordinator.controller.scrollView
        return CGSize(width: width, height: scrollView.rowsHeight + scrollView.scrollBarHeight)
    }

    /// SwiftUI calls this when the view goes away.
    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.controller.childSearch.cancelAll()
        coordinator.controller.drag.end()
    }

    private func wireCallbacks(_ controller: OutlineTreeController<ID>) {
        controller.onExpand = onExpand
        controller.toolTip = toolTip
        controller.checkboxes = checkboxes
        controller.menuItems = menuItems
        controller.closingItems = closingItems
        controller.onChoose = onChoose
        controller.onReturn = onReturn
        controller.onDoubleClick = onDoubleClick
        controller.onEscape = onEscape
        controller.onCommandDelete = onCommandDelete
        controller.onKeyboard = onKeyboard
        controller.drag.rules = dragging
        controller.openID = openID
        controller.outlineView.allowsMultipleSelection = allowsSeveral
        controller.spokenCount = spokenCount
        let binding = selection
        controller.onSelectionChange = { ids in
            if binding.wrappedValue != ids {
                binding.wrappedValue = ids
            }
        }
    }

    @MainActor
    final class Coordinator {
        let controller: OutlineTreeController<ID>
        var startsAgain: AnyHashable?

        init(memory: OutlineMemory<ID>) {
            controller = OutlineTreeController(memory: memory)
        }
    }
}

#if DEBUG
#Preview("Outline") {
    OutlineTreeView(
        nodes: FolderList(rows: PreviewFixtures.folderRows()).nodes,
        selection: .constant([1]),
        accessibilityLabel: "Folders",
        memory: OutlineMemory()
    )
    .frame(width: 280, height: 320)
}

/// Scroll sideways to read the long names.
#Preview("Outline: many levels") {
    let names = ["Photos", "2019–2024 Travel and Family", "日本の旅行アルバム", "Kansai", "京都の秋の旅行と紅葉のお寺めぐり"]
    let nodes = (0..<13).reversed().reduce([OutlineNodeSnapshot<Int>]()) { children, level in
        [OutlineNodeSnapshot(
            id: level, title: names[level % names.count], mark: OutlineMark(symbolName: "circle", text: "Not indexed"), detail: nil,
            children: children)]
    }
    let memory = OutlineMemory<Int>()
    memory.begin(with: 0..<13)
    return OutlineTreeView(
        nodes: nodes,
        counts: Dictionary(uniqueKeysWithValues: (0..<13).map { ($0, 3_482_141 >> (2 * $0)) }),
        selection: .constant([3]),
        accessibilityLabel: "Folders",
        memory: memory
    )
    .frame(width: 260, height: 340)
}

/// Expand "Trips" to see its row while it is loading.
#Preview("Outline: folder that takes long") {
    OutlineTreeView(
        nodes: [
            OutlineNodeSnapshot(id: 1, title: "Library", detail: nil, children: [
                OutlineNodeSnapshot(
                    id: 2, title: "Trips", detail: ColorLabelText.colors.outlineDetail(for: .green),
                    mayHaveChildren: true, children: []
                ),
            ]),
        ],
        selection: .constant([]),
        accessibilityLabel: "Folders",
        onExpand: { _ in
            try? await Task.sleep(for: .seconds(60))
            return false
        },
        memory: OutlineMemory()
    )
    .frame(width: 280, height: 320)
}
#endif
