import Observation
import ChidoriDomain

/// One keyword in the Keyword List, as deep as it is nested.
struct KeywordListRow: Identifiable, Equatable {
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

/// How many of the selected photos have a keyword. `KeywordCheckbox` shows it.
enum KeywordMark: Equatable {
    case onAll, onSome, onNone
    /// None of the photos has it, but some have a keyword inside it.
    case onlyInside
}

/// Which of the photos that the panel is about have each keyword.
struct KeywordMarks: Equatable {
    /// On how many of the photos the keywords inside another one are.
    private struct Inside: Equatable {
        /// Of the one that most photos have. At least so many have any.
        var largest = 0
        /// Of all of them together. No more photos have any, but a photo can have several.
        var sum = 0
    }

    /// What "all" means (`SelectionKeywords.total`).
    let photoCount: Int
    /// Whether any of them can get keywords. If not, only a checked box can be clicked.
    let canAdd: Bool
    /// By keyword ID. Keywords that no photo has are left out.
    let counts: [Int64: Int]
    /// By the ID of the keyword around them. Those without any on the photos are left out.
    private let inside: [Int64: Inside]

    /// Goes up from each keyword that the photos have. They have few, but there can be
    /// thousands in the tree.
    init(photoCount: Int, canAdd: Bool, counts: [Int64: Int], tree: KeywordTree?) {
        self.photoCount = photoCount
        self.canAdd = canAdd
        self.counts = counts
        var inside: [Int64: Inside] = [:]
        for (id, count) in counts {
            var next = tree?.keyword(id: id)?.parentID
            while let parentID = next {
                // `default` stands in for what isn't there yet, so this adds it or changes it.
                inside[parentID, default: Inside()].largest = max(inside[parentID]?.largest ?? 0, count)
                inside[parentID, default: Inside()].sum += count
                next = tree?.keyword(id: parentID)?.parentID
            }
        }
        self.inside = inside
    }

    func mark(of keywordID: Int64) -> KeywordMark {
        switch counts[keywordID] ?? 0 {
        case 0: inside[keywordID] == nil ? .onNone : .onlyInside
        case photoCount: .onAll
        default: .onSome
        }
    }

    /// Whether a click on the box can do anything: take the keyword away, or add it.
    func canChange(_ keywordID: Int64) -> Bool { canAdd || mark(of: keywordID) == .onAll }

    /// The mark in words. The state of a checkbox says it too, but without the number.
    func text(of keywordID: Int64) -> String {
        let count = counts[keywordID] ?? 0
        let mark = mark(of: keywordID)
        guard photoCount > 1 else {
            return switch mark {
            case .onAll, .onSome: "Added"
            case .onlyInside: "Not added, but a keyword inside it is"
            case .onNone: "Not added"
            }
        }
        let all = "\(photoCount.formatted()) \(canAdd ? "photos and videos" : "files")"
        return switch mark {
        case .onAll: "On all \(all)"
        case .onSome: "On \(count.formatted()) of \(all)"
        case .onlyInside: "On none of \(all), but \(textOfInside(keywordID))"
        case .onNone: "On none of \(all)"
        }
    }

    /// Says how many photos have a keyword inside this one only if the counts leave no doubt.
    /// Otherwise the catalog would have to be asked.
    private func textOfInside(_ keywordID: Int64) -> String {
        guard let inside = inside[keywordID], inside.largest == min(inside.sum, photoCount) else {
            return "keywords inside it are"
        }
        return switch inside.largest {
        case photoCount: "all of them have a keyword inside it"
        case 1: "1 of them has a keyword inside it"
        case let count: "\(count.formatted()) of them have a keyword inside it"
        }
    }

    /// The tooltip of the box: what a click does, and before that what the mark for the
    /// keywords inside means, because no other app has taught it.
    func help(for row: KeywordListRow) -> String {
        mark(of: row.keywordID) == .onlyInside
            ? "\(text(of: row.keywordID)). Add \(row.path) (Return)"
            : "Add \(row.path), or remove it if all have it (Return)"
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
/// marks are apart from them, so selecting another photo redraws the boxes in view and
/// doesn't touch the tree.
@MainActor
@Observable
final class KeywordListState {
    private(set) var rows: [KeywordListRow] = []
    /// Nil while it isn't known what the photos have, or if there are none.
    private(set) var marks: KeywordMarks?
    /// Why there are no marks.
    private(set) var whyNoMarks = KeywordText.selectFirst
    /// What the boxes look like: the marks, or for a moment still those of the photos before. All
    /// boxes in view would flicker otherwise each time that the user goes to the next photo,
    /// because reading its keywords takes only a few milliseconds. A click is always about
    /// `marks`, and changes nothing until there are new ones.
    var boxMarks: KeywordMarks? { marks ?? marksBefore }
    private var marksBefore: KeywordMarks?
    @ObservationIgnored private var endOfMarksBefore: Task<Void, Never>?
    /// Tests replace it.
    @ObservationIgnored var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// How many photos and videos have each keyword or one inside it, by its ID. Before the
    /// first count, and after one that failed, there are none.
    var photoCounts: [Int64: Int] = [:] {
        didSet {
            if photoCounts != oldValue { sideways.fit(rows, counts: photoCounts, isAnyGone: false) }
        }
    }
    /// How far the names are scrolled sideways.
    @ObservationIgnored let sideways = KeywordListSideways()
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
                    updateRows()
                }
            }
        }
    }
    var couldNotRead = false
    /// Goes up when the user asks for the field, so that the panel scrolls to it.
    var fieldRequest = 0
    /// Goes up when the keyboard goes to a row, so that the panel scrolls to it. Not with a
    /// click, which is on a row in view.
    var highlightRequest = 0
    @ObservationIgnored let field = KeywordFieldFocus()

    /// The keyword that the user is asked about before it is deleted.
    var deletion: KeywordDeletion?
    /// How many of these questions wait for an earlier change.
    @ObservationIgnored var waitingQuestionCount = 0
    /// The keyword that the user is asked for a new place for.
    var moving: KeywordMoving?
    @ObservationIgnored var targetField = KeywordFieldFocus()
    /// Whether the user has asked to delete or move a keyword and hasn't answered yet. Return is
    /// meant for the question then, also before the dialog is there.
    var isAsking: Bool { waitingQuestionCount > 0 || deletion != nil || moving != nil }
    /// The keyword whose name is being edited in its row. It stays until the user presses
    /// Return or Escape, also while something else has the keyboard.
    var renamedID: Int64? {
        didSet {
            if renamedID != oldValue {
                showWaitingTree()
            }
        }
    }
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
    @ObservationIgnored private var openIDs: Set<Int64> = []
    /// Nil until the keywords have been read.
    private(set) var tree: KeywordTree?
    /// Newer keywords than `tree`, while they can't be shown. See `show`.
    @ObservationIgnored private var waitingTree: KeywordTree?
    /// The keywords directly inside each one, or at the top, in the order of Finder.
    @ObservationIgnored private var children: [Int64?: [Keyword]] = [:]

    func showMarks(_ marks: KeywordMarks) {
        forgetMarksBefore()
        if marks != self.marks {
            self.marks = marks
        }
    }

    /// - Parameters:
    ///   - why: What the boxes say about it.
    ///   - isReading: Whether other marks are about to come.
    func hideMarks(because why: String, isReading: Bool) {
        if !isReading {
            forgetMarksBefore()
        } else if let marks {
            // Only the first of several photos in a row gets here, so going on quickly doesn't
            // keep the marks of a photo that is long gone.
            marksBefore = marks
            endOfMarksBefore = Task { [weak self, wait] in
                // What takes less than a tenth of a second seems to happen at once.
                try? await wait(.milliseconds(100))
                if !Task.isCancelled {
                    self?.marksBefore = nil
                }
            }
        }
        if marks != nil {
            marks = nil
        }
        if why != whyNoMarks {
            whyNoMarks = why
        }
    }

    private func forgetMarksBefore() {
        endOfMarksBefore?.cancel()
        endOfMarksBefore = nil
        if marksBefore != nil {
            marksBefore = nil
        }
    }

    var highlightedRow: KeywordListRow? {
        highlighted.flatMap { id in rows.first { $0.keywordID == id } }
    }

    /// What VoiceOver says after the path for the highlighted row: how many photos have the
    /// keyword, the mark, and whether the keyword is open.
    func spokenState(of row: KeywordListRow) -> String {
        [
            photoCounts[row.keywordID].map(KeywordText.inLibrary), marks?.text(of: row.keywordID),
            row.isOpen.map { $0 ? "open" : "closed" },
        ].compactMap { $0 }.joined(separator: ", ")
    }

    /// The name of the box for VoiceOver, which reads its state, such as "mixed", after that. So
    /// it doesn't say again that a single photo has the keyword.
    func boxLabel(of row: KeywordListRow) -> String {
        let mark = boxMarks.flatMap { marks in
            marks.photoCount == 1 && marks.mark(of: row.keywordID) != .onlyInside ? nil : marks.text(of: row.keywordID)
        }
        return ([row.path, mark] + [
            photoCounts[row.keywordID].map(KeywordText.inLibrary), row.isOpen.map { $0 ? "open" : "closed" },
        ]).compactMap { $0 }.joined(separator: ", ")
    }

    /// Shows these keywords. A keyword that moved gets a new row, so that SwiftUI never moves
    /// one. AppKit takes the view of a row that moved while it was out of view away a moment
    /// later. If the row is in view by then, it stays empty.
    ///
    /// A new row loses the keyboard. If a name is being typed and a keyword around it moved,
    /// the list stays as it is until the user is done with the name.
    func show(_ tree: KeywordTree?) {
        if let tree, moving != nil {
            moving?.show(tree)
        }
        show(tree, whileTyping: nameField.hasKeyboard)
    }

    /// Call it once no name is being typed anymore.
    func showWaitingTree() {
        if let waitingTree {
            show(waitingTree, whileTyping: false)
        }
    }

    private func show(_ tree: KeywordTree?, whileTyping isTyping: Bool) {
        waitingTree = nil
        guard tree != self.tree else {
            return
        }
        let newChildren = Dictionary(grouping: tree?.keywords ?? [], by: \.parentID).mapValues { siblings in
            siblings.sorted { $0.name.text.localizedStandardCompare($1.name.text) == .orderedAscending }
        }
        if let old = self.tree, let tree {
            let moved = Self.movedKeywords(from: old, children, to: tree, newChildren)
            if isTyping, let renamedID, !moved.contains(renamedID),
               tree.path(of: renamedID).contains(where: { moved.contains($0.id) }) {
                waitingTree = tree
                return
            }
            if !moved.isEmpty {
                generation += 1
                for id in moved {
                    generations[id] = generation
                }
            }
        }
        self.tree = tree
        children = newChildren
        updateRows()
    }

    /// The keywords in another place among the others, or in another keyword. Those inside them
    /// are left out.
    private static func movedKeywords(
        from old: KeywordTree, _ oldChildren: [Int64?: [Keyword]],
        to new: KeywordTree, _ newChildren: [Int64?: [Keyword]]
    ) -> Set<Int64> {
        Set(new.keywords.filter { keyword in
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
            return previous(in: oldChildren, alsoIn: new) != previous(in: newChildren, alsoIn: old)
        }.map(\.id))
    }

    func setOpen(_ isOpen: Bool, _ keywordID: Int64) {
        if isOpen {
            openIDs.insert(keywordID)
        } else {
            openIDs.remove(keywordID)
        }
        updateRows()
    }

    /// Makes sure that a keyword has a row: opens those it is in, and empties the field above
    /// the list if the text there leaves it out.
    func showRow(of keywordID: Int64) {
        guard let tree, !rows.contains(where: { $0.keywordID == keywordID }) else {
            return
        }
        text = ""
        openIDs.formUnion(tree.path(of: keywordID).dropLast().map(\.id))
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
                rows.append(KeywordListRow(
                    id: .init(keywordID: keyword.id, generation: generation), name: name, path: path, depth: depth,
                    isOpen: shown != nil || children[keyword.id] == nil ? nil : isOpen
                ))
                if shown != nil || isOpen {
                    add(inside: keyword.id, path: path, depth: depth + 1, generation: generation)
                }
            }
        }
        add(inside: nil, path: "", depth: 0, generation: oldestGeneration)
        let shownIDs = Set(rows.map(\.keywordID))
        let isAnyGone = self.rows.contains { !shownIDs.contains($0.keywordID) }
        self.rows = rows
        sideways.fit(rows, counts: photoCounts, isAnyGone: isAnyGone)
        if highlighted != nil, highlightedRow == nil {
            highlighted = nil
        }
    }
}
