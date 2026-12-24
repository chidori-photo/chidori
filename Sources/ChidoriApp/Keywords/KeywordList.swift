import Observation
import ChidoriDomain

/// One keyword in the Keyword List, as deep as it is nested.
struct KeywordListRow: Identifiable, Equatable {
    /// Not the keyword's plain ID, which the keywords of the selection above the list have
    /// too. The panel couldn't tell which of the two to scroll to.
    struct ID: Hashable {
        let keywordID: Int64
        /// Another number makes SwiftUI take the row for a new one.
        let generation: Int
    }

    let id: ID
    let name: String
    /// The name after those of the keywords it is in, as in `Italy > Rome`.
    let path: String
    let depth: Int
    /// Whether the keywords inside it are shown, or nil if it can't be opened.
    let isOpen: Bool?

    var keywordID: Int64 { id.keywordID }
}

/// How many of the selected photos have a keyword. Each has a shape of its own, so that it
/// isn't told by color.
enum KeywordMark: Equatable {
    case onAll, onSome, onNone

    /// The name of an SF Symbol, one of the system's icons.
    var symbol: String {
        switch self {
        case .onAll: "checkmark.square"
        case .onSome: "minus.square"
        case .onNone: "square"
        }
    }
}

/// Which of the photos that the panel is about have each keyword.
struct KeywordMarks: Equatable {
    let photoCount: Int
    /// By keyword ID. Keywords that no photo has are left out.
    let counts: [Int64: Int]

    func mark(of keywordID: Int64) -> KeywordMark {
        switch counts[keywordID] ?? 0 {
        case 0: .onNone
        case photoCount: .onAll
        default: .onSome
        }
    }

    /// What VoiceOver reads for the mark.
    func text(of keywordID: Int64) -> String {
        let count = counts[keywordID] ?? 0
        guard photoCount > 1 else {
            return count == 0 ? "Not added" : "Added"
        }
        return switch mark(of: keywordID) {
        case .onAll: "On all \(photoCount.formatted()) photos and videos"
        case .onSome: "On \(count.formatted()) of \(photoCount.formatted()) photos and videos"
        case .onNone: "On none of \(photoCount.formatted()) photos and videos"
        }
    }
}

/// A keyword to delete with all that are inside it, and what that affects.
struct KeywordDeletion: Equatable {
    let keywordID: Int64
    /// The name after those of the keywords it is in, because others can have the same name.
    let path: String
    let size: KeywordDeletionSize

    var title: String { "Delete “\(path)”?" }
    var button: String { size.keywordCount == 1 ? "Delete Keyword" : "Delete \(size.keywordCount.formatted()) Keywords" }

    var message: String {
        let isOne = size.keywordCount == 1
        let keywords = isOne ? "1 keyword" : "\(size.keywordCount.formatted()) keywords, this one and those inside it,"
        let photos = size.photoCount == 0
            ? "This deletes \(isOne ? keywords : String(keywords.dropLast())). No photo or video has \(isOne ? "it" : "them")."
            : "This deletes \(keywords) and takes \(isOne ? "it" : "them") away from \(KeywordText.photos(size.photoCount))."
        return "\(photos) You can undo it until you quit chidori."
    }
}

/// The Keyword List: all keywords as a tree, and the text that narrows it.
///
/// The rows are worked out only when the keywords, the text or what is open changes. The
/// marks are apart from them, so selecting another photo redraws the marks in view and
/// doesn't touch the tree.
@MainActor
@Observable
final class KeywordListState {
    private(set) var rows: [KeywordListRow] = []
    /// Nil while it isn't known what the photos have, or if there are none.
    var marks: KeywordMarks?
    /// The keyword that Return and the arrow keys are about.
    var highlighted: Int64?
    /// Only keywords with this in their name are shown, with those they are in.
    var text = "" {
        didSet {
            if text != oldValue {
                highlighted = nil
                let count = rows.count
                updateRows()
                if abs(rows.count - count) > 500 {
                    // To put many rows between the ones that stay, SwiftUI takes up to five times
                    // as long as to replace them all. The panel scrolls to the field anyway.
                    generation += 1
                    oldestGeneration = generation
                    keptRow = nil
                    updateRows()
                }
            }
        }
    }
    var couldNotRead = false
    /// Goes up when the user asks for the field, so that the panel scrolls to it.
    var fieldRequest = 0
    @ObservationIgnored let field = KeywordFieldFocus()

    /// The keyword that the user is asked about before it is deleted.
    var deletion: KeywordDeletion?
    /// How many of these questions wait for an earlier change.
    @ObservationIgnored var waitingQuestionCount = 0
    /// Whether the user has asked to delete a keyword and hasn't answered yet. Return is meant
    /// for the question then, also before the dialog is there.
    var isAsking: Bool { waitingQuestionCount > 0 || deletion != nil }
    /// The keyword whose name is being edited in its row. It stays until the user presses
    /// Return or Escape, also while something else has the keyboard.
    var renamedID: Int64?
    /// What the user typed as its name.
    var newName = "" {
        didSet {
            if newName != oldValue {
                renameProblem = nil
            }
        }
    }
    /// Why the keyword can't have that name.
    var renameProblem: String?
    @ObservationIgnored let nameField = KeywordFieldFocus()
    /// Whether the keyboard goes back to the field above the list afterwards.
    @ObservationIgnored var renamesFromField = false

    /// The newest one of a row.
    @ObservationIgnored private var generation = 0
    /// What rows have that aren't in `generations`.
    @ObservationIgnored private var oldestGeneration = 0
    /// Of the keywords that moved. Those inside them moved too, and have at least the same.
    @ObservationIgnored private var generations: [Int64: Int] = [:]
    /// The row whose name was being typed when a keyword around it moved. It stays the same.
    @ObservationIgnored private var keptRow: KeywordListRow.ID?
    @ObservationIgnored private var openIDs: Set<Int64> = []
    /// Nil until the keywords have been read.
    private(set) var tree: KeywordTree?
    /// The keywords directly inside each one, or at the top, in the order of Finder.
    @ObservationIgnored private var children: [Int64?: [Keyword]] = [:]

    var highlightedRow: KeywordListRow? {
        highlighted.flatMap { id in rows.first { $0.keywordID == id } }
    }

    /// What VoiceOver reads after the path: the mark, and whether the keyword is open.
    func spokenState(of row: KeywordListRow) -> String {
        [marks?.text(of: row.keywordID), row.isOpen.map { $0 ? "open" : "closed" }]
            .compactMap { $0 }.joined(separator: ", ")
    }

    func show(_ tree: KeywordTree?) {
        guard tree != self.tree else {
            return
        }
        let (oldTree, oldChildren) = (self.tree, children)
        self.tree = tree
        children = Dictionary(grouping: tree?.keywords ?? [], by: \.parentID).mapValues { siblings in
            siblings.sorted { $0.name.text.localizedStandardCompare($1.name.text) == .orderedAscending }
        }
        if let oldTree, let tree {
            replaceMovedRows(from: oldTree, oldChildren, to: tree)
        }
        updateRows()
    }

    /// Makes the rows of keywords that moved new ones, so that SwiftUI never moves a row.
    /// AppKit takes the view of a row that moved while it was out of view away a moment later.
    /// If the panel has scrolled to its new place by then, an empty row stays.
    ///
    /// The other rows stay the same, because a new one loses the keyboard. That includes the one
    /// in which a name is being typed, unless its own keyword moved.
    private func replaceMovedRows(
        from old: KeywordTree, _ oldChildren: [Int64?: [Keyword]], to new: KeywordTree
    ) {
        let moved = new.keywords.filter { keyword in
            guard let before = old.keyword(id: keyword.id), before != keyword else {
                return false
            }
            guard before.parentID == keyword.parentID else {
                return true
            }
            /// The ones before it that are in both trees.
            func previous(in children: [Int64?: [Keyword]], alsoIn other: KeywordTree) -> [Int64] {
                (children[keyword.parentID] ?? []).prefix { $0.id != keyword.id }.map(\.id)
                    .filter { other.keyword(id: $0)?.parentID == keyword.parentID }
            }
            return previous(in: oldChildren, alsoIn: new) != previous(in: children, alsoIn: old)
        }
        guard !moved.isEmpty else {
            return
        }
        keptRow = moved.contains { $0.id == renamedID } ? nil : rows.first { $0.keywordID == renamedID }?.id
        generation += 1
        for keyword in moved {
            generations[keyword.id] = generation
        }
    }

    func setOpen(_ isOpen: Bool, _ keywordID: Int64) {
        if isOpen {
            openIDs.insert(keywordID)
        } else {
            openIDs.remove(keywordID)
        }
        updateRows()
    }

    private func updateRows() {
        // While a text narrows the list, everything that fits is shown and nothing can be
        // opened or closed. What was open before is open again afterwards.
        var shown: Set<Int64>?
        if let tree, let found = tree.keywords(containing: text) {
            shown = Set(found.flatMap { tree.path(of: $0.id).map(\.id) })
        }
        var rows: [KeywordListRow] = []
        func add(inside parentID: Int64?, path: String, depth: Int, generation: Int) {
            for keyword in children[parentID] ?? [] where shown?.contains(keyword.id) ?? true {
                let name = keyword.name.text
                let path = depth == 0 ? name : "\(path) > \(name)"
                let isOpen = openIDs.contains(keyword.id)
                let generation = max(generation, generations[keyword.id] ?? 0)
                let id = keptRow.flatMap { $0.keywordID == keyword.id ? $0 : nil }
                    ?? .init(keywordID: keyword.id, generation: generation)
                rows.append(KeywordListRow(
                    id: id, name: name, path: path, depth: depth,
                    isOpen: shown != nil || children[keyword.id] == nil ? nil : isOpen
                ))
                if shown != nil || isOpen {
                    add(inside: keyword.id, path: path, depth: depth + 1, generation: generation)
                }
            }
        }
        add(inside: nil, path: "", depth: 0, generation: oldestGeneration)
        self.rows = rows
        if highlighted != nil, highlightedRow == nil {
            highlighted = nil
        }
    }
}
