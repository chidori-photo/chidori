import AppKit


/// The state of a node in words, with a small symbol near the end of its row if it needs one.
///
/// It is a class so that thousands of nodes can share one, and comparing two of
/// them usually only compares where they are in memory (`===`).
final class OutlineMark: Equatable, Sendable {
    /// The name of an SF Symbol, one of the system's icons.
    let symbolName: String?
    let text: String
    /// Whether the symbol is as dark as the title. The others stand back.
    let isProblem: Bool

    init(symbolName: String?, text: String, isProblem: Bool = false) {
        self.symbolName = symbolName
        self.text = text
        self.isProblem = isProblem
    }

    static func == (first: OutlineMark, second: OutlineMark) -> Bool {
        first === second || (
            first.symbolName == second.symbolName && first.text == second.text
                && first.isProblem == second.isProblem
        )
    }
}

/// A number at the end of a node's row, after its mark and its dot.
struct OutlineCount: Equatable, Sendable {
    let number: Int
    /// What VoiceOver and the tooltip say, which also names what is counted.
    let spokenText: String
}

/// A dot near the end of a node's row, before its number.
struct OutlineDetail: Hashable, Sendable {
    /// What it stands for. Only the tooltip and VoiceOver say it.
    let text: String
    let dotColor: NSColor
}

/// One presentation node in a shared outline tree.
///
/// The kit is deliberately independent of domain types: callers adapt folder,
/// keyword or other rows into immutable snapshots, and stable `id` values let
/// the controller preserve expansion and selection across reloads.
struct OutlineNodeSnapshot<ID: Hashable & Sendable>: Equatable {
    let id: ID
    /// The name of the SF Symbol before the title.
    let symbolName: String
    let title: String
    let mark: OutlineMark?
    let detail: OutlineDetail?
    /// Whether the node can be expanded although it has no children yet, because
    /// nobody has looked for them.
    let mayHaveChildren: Bool
    let children: [OutlineNodeSnapshot<ID>]

    init(
        id: ID,
        symbolName: String = "folder",
        title: String,
        mark: OutlineMark? = nil,
        detail: OutlineDetail?,
        mayHaveChildren: Bool = false,
        children: [OutlineNodeSnapshot<ID>]
    ) {
        self.id = id
        self.symbolName = symbolName
        self.title = title
        self.mark = mark
        self.detail = detail
        self.mayHaveChildren = mayHaveChildren
        self.children = children
    }

    /// Plain VoiceOver text for one row: title plus optional mark and detail.
    var accessibilityLabel: String {
        Self.accessibilityLabel(of: [title, mark?.text, detail?.text])
    }

    static func accessibilityLabel(of parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Flat parent-linked row input used to build outline nodes.
///
/// Rows keep their input order among siblings. Duplicate IDs are ignored, rows
/// whose parent is missing become roots, and rows not reachable from any root
/// (including pure cycles and their attached descendants) are omitted.
struct OutlineFlatRow<ID: Hashable & Sendable>: Equatable {
    let id: ID
    let parentID: ID?
    let symbolName: String
    let title: String
    let mark: OutlineMark?
    let detail: OutlineDetail?
    let mayHaveChildren: Bool

    init(
        id: ID,
        parentID: ID?,
        symbolName: String = "folder",
        title: String,
        mark: OutlineMark? = nil,
        detail: OutlineDetail?,
        mayHaveChildren: Bool = false
    ) {
        self.id = id
        self.parentID = parentID
        self.symbolName = symbolName
        self.title = title
        self.mark = mark
        self.detail = detail
        self.mayHaveChildren = mayHaveChildren
    }
}

extension OutlineNodeSnapshot {
    /// Builds the tree. Parts that are equal in `previous` are taken from there,
    /// so that the controller can skip them without comparing them; see
    /// `sharesStorage(_:_:)`.
    static func makeTree(
        from rows: [OutlineFlatRow<ID>],
        reusing previous: [OutlineNodeSnapshot<ID>] = []
    ) -> [OutlineNodeSnapshot<ID>] {
        var previousByID: [ID: OutlineNodeSnapshot<ID>] = [:]
        previousByID.reserveCapacity(previous.isEmpty ? 0 : rows.count)
        func remember(_ node: OutlineNodeSnapshot<ID>) {
            previousByID[node.id] = node
            node.children.forEach(remember)
        }
        previous.forEach(remember)

        var uniqueRows: [OutlineFlatRow<ID>] = []
        var allIDs = Set<ID>()
        uniqueRows.reserveCapacity(rows.count)
        for row in rows where allIDs.insert(row.id).inserted {
            uniqueRows.append(row)
        }

        var childrenByParent: [ID: [OutlineFlatRow<ID>]] = [:]
        for row in uniqueRows {
            if let parentID = row.parentID {
                childrenByParent[parentID, default: []].append(row)
            }
        }

        // A row whose parent is absent is treated as a root. Rows not
        // reachable from any root (cycles and their descendants) are omitted
        // and the visited set prevents infinite recursion.
        let roots = uniqueRows.filter { row in
            guard let parentID = row.parentID else {
                return true
            }
            return !allIDs.contains(parentID)
        }

        var visited = Set<ID>()
        func build(_ row: OutlineFlatRow<ID>) -> OutlineNodeSnapshot<ID>? {
            guard visited.insert(row.id).inserted else {
                return nil
            }
            let children = (childrenByParent[row.id] ?? []).compactMap(build)
            let node = OutlineNodeSnapshot(
                id: row.id,
                symbolName: row.symbolName,
                title: row.title,
                mark: row.mark,
                detail: row.detail,
                mayHaveChildren: row.mayHaveChildren,
                children: children
            )
            // Children are built first. So equal ones share their storage by
            // now, and comparing the node doesn't go through its whole subtree.
            if let previousNode = previousByID[row.id], previousNode == node {
                return previousNode
            }
            return node
        }
        return roots.compactMap(build)
    }
}

/// Asks a tree to show one of its nodes, once.
struct OutlineReveal<ID: Hashable & Sendable>: Equatable {
    let id: ID
    /// Another one is another request, also for the same node.
    let number: Int
    /// Whether it is out of date as soon as something else is selected. Not for a new node, which
    /// nobody has selected.
    var needsSelection = true
}

/// What a tree still knows when its view goes away and is made again, such as after the user hid it:
/// SwiftUI then makes a new `NSOutlineView`, in which nothing is open or selected.
///
/// Whoever shows the tree keeps it. A class, so that the tree can write into it without a new
/// update of the view.
@MainActor
final class OutlineMemory<ID: Hashable & Sendable> {
    /// Every node that is expanded, including those inside a collapsed one and those that have no
    /// children at the moment.
    var expandedIDs = Set<ID>()
    /// Whether a tree has shown nodes with it, and so knows which ones are open.
    var isInUse = false
    /// The selection that a tree has already shown. What it is in was opened for that, once.
    var shownSelection: [ID]?
    /// The number of the last request that `OutlineTreeController.reveal` followed.
    var lastReveal: Int?
    /// Which nodes the user sees now. The view answers, and without one there are none. Asking when it
    /// matters is safer than keeping a list that every scroll has to update.
    var idsInView: () -> [ID] = { [] }
}

/// Whether both arrays are unmodified copies of the same one, and so are equal.
///
/// Copying an array in Swift copies only a reference to its elements until one
/// of the copies changes. This tells at once that nothing below two nodes
/// differs, while `==` would go through all elements of two equal arrays.
func sharesStorage<Element>(_ first: [Element], _ second: [Element]) -> Bool {
    first.withUnsafeBufferPointer { first in
        second.withUnsafeBufferPointer { second in
            first.baseAddress == second.baseAddress && first.count == second.count
        }
    }
}

/// Shared metrics for outline rows so folder and keyword trees stay consistent.
enum OutlinePresentationMetrics {
    static let indentationPerLevel: CGFloat = 12
    static let rowHeight: CGFloat = 24
    /// What a list in the look of a sidebar leaves free below its last row.
    static let spaceBelowRows: CGFloat = 10
    static let dotSize: CGFloat = 8
    /// The ring around the dot in a highlighted row.
    static let dotRingWidth: CGFloat = 1.5
    /// Between what is near the end of a row: “Loading…”, the mark, the dot and the number. The ring
    /// has room in it.
    static let gapBeforeNumber: CGFloat = 4
    /// The space for the folder symbol, and for the mark.
    static let symbolSize: CGFloat = 16

    /// What stands at the end of a row takes this much, with the gaps between its parts.
    @MainActor
    static func roomAtEnd(hasMark: Bool, hasDot: Bool, count: Int?) -> CGFloat {
        var room: CGFloat = 0
        if hasMark { room = symbolSize }
        if hasDot { room += (room > 0 ? gapBeforeNumber : 0) + dotSize }
        if let count { room += (room > 0 ? gapBeforeNumber : 0) + CountStyle.width(of: count) }
        return room
    }
}
