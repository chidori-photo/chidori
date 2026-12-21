import CoreGraphics
import Foundation


/// One presentation node in a shared outline tree.
///
/// The kit is deliberately independent of domain types: callers adapt folder,
/// keyword or other rows into immutable snapshots, and stable `id` values let
/// the controller preserve expansion and selection across reloads.
struct OutlineNodeSnapshot<ID: Hashable & Sendable>: Equatable {
    let id: ID
    let title: String
    let detail: String?
    let children: [OutlineNodeSnapshot<ID>]

    init(id: ID, title: String, detail: String?, children: [OutlineNodeSnapshot<ID>]) {
        self.id = id
        self.title = title
        self.detail = detail
        self.children = children
    }

    /// Plain VoiceOver text for one row: title plus optional state/detail.
    var accessibilityLabel: String {
        guard let detail, !detail.isEmpty else {
            return title
        }
        return "\(title), \(detail)"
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
    let title: String
    let detail: String?

    init(id: ID, parentID: ID?, title: String, detail: String?) {
        self.id = id
        self.parentID = parentID
        self.title = title
        self.detail = detail
    }
}

extension OutlineNodeSnapshot {
    static func makeTree(from rows: [OutlineFlatRow<ID>]) -> [OutlineNodeSnapshot<ID>] {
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
            return OutlineNodeSnapshot(
                id: row.id,
                title: row.title,
                detail: row.detail,
                children: children
            )
        }
        return roots.compactMap(build)
    }
}

/// Shared metrics for outline rows so folder and keyword trees stay consistent.
enum OutlinePresentationMetrics {
    static let rowHeight: CGFloat = 28
    static let indentationPerLevel: CGFloat = 12
}
