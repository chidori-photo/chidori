import Foundation
import Observation
import ChidoriDomain

/// One keyword in the Keyword List, as deep as it is nested.
struct KeywordListRow: Equatable {
    let keywordID: Int64
    let name: String
    /// The name after those of the keywords it is in, as in `Italy > Rome`.
    let path: String
    let depth: Int
    /// Whether the keywords inside it are shown, or nil if it can't be opened.
    let isOpen: Bool?
}

/// How many of the selected photos have a keyword. Its checkbox shows it.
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
/// `OutlineTreeView` draws it from `nodes` and `memory`. The marks and numbers are apart from them, so
/// selecting another photo only changes the boxes in view.
@MainActor
@Observable
final class KeywordListState {
    /// All keywords, or while a text narrows the list those that fit, with those they are in.
    private(set) var nodes: [OutlineNodeSnapshot<Int64>] = []
    /// Which keywords are open, also while the list is hidden.
    @ObservationIgnored let memory: OutlineMemory<Int64>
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
    var photoCounts: [Int64: Int] = [:]
    /// The keyword that Return and the arrow keys are about.
    var highlighted: Int64?
    /// Only keywords with this in their name are shown, with those they are in.
    var text = "" {
        didSet {
            if text != oldValue {
                highlighted = nil
                updateNodes()
            }
        }
    }
    var couldNotRead = false
    /// Goes up when the user asks for the field, so that the list scrolls to it.
    var fieldRequest = 0
    /// The keyword that the list was asked to scroll to last. Not with a click, which is on a row
    /// in view.
    private(set) var revealed: OutlineReveal<Int64>?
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

    /// Nil until the keywords have been read.
    private(set) var tree: KeywordTree?
    /// The keywords directly inside each one, or at the top, in the order of Finder.
    @ObservationIgnored private var children: [Int64?: [Keyword]] = [:]
    /// `nodes` while no text narrows the list.
    @ObservationIgnored private var allNodes: [OutlineNodeSnapshot<Int64>] = []
    /// Those that a text leaves in the list, or nil without one.
    private var shownIDs: Set<Int64>?
    /// Goes up when other rows are in the list, or a keyword was opened or closed.
    private(set) var rowsRevision = 0
    /// The rows as they were worked out last, and for which revision.
    @ObservationIgnored private var knownRows: (revision: Int, rows: [KeywordListRow])?

    /// - Parameter defaults: Where it is saved which keywords are open, or nil to keep that in memory.
    init(defaults: UserDefaults?) {
        memory = OutlineMemory(savedIn: defaults, as: "openKeywords", opensTopLevel: false)
        memory.onChange = { [weak self] in self?.rowsChanged() }
    }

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

    /// The rows of the whole list, from top to bottom. Only what goes from one to the next needs them all.
    var rows: [KeywordListRow] {
        if let knownRows, knownRows.revision == rowsRevision {
            return knownRows.rows
        }
        var rows: [KeywordListRow] = []
        func add(_ nodes: [OutlineNodeSnapshot<Int64>], path: String, depth: Int) {
            for node in nodes {
                let row = KeywordListRow(
                    keywordID: node.id, name: node.title, path: path + node.title, depth: depth,
                    isOpen: isNarrowed || node.children.isEmpty ? nil : memory.openIDs.contains(node.id))
                rows.append(row)
                if isNarrowed || row.isOpen == true {
                    add(node.children, path: "\(row.path) > ", depth: depth + 1)
                }
            }
        }
        add(nodes, path: "", depth: 0)
        knownRows = (rowsRevision, rows)
        return rows
    }

    /// Whether a text narrows the list. Everything that fits is shown then, and nothing can be opened or
    /// closed.
    var isNarrowed: Bool { shownIDs != nil }

    /// The row of a keyword, or nil if it has none, for example because the one around it is closed.
    func row(of keywordID: Int64) -> KeywordListRow? {
        guard hasRow(keywordID), let path = tree?.path(of: keywordID), let keyword = path.last else {
            return nil
        }
        return KeywordListRow(
            keywordID: keywordID, name: keyword.name.text, path: path.map(\.name.text).joined(separator: " > "),
            depth: path.count - 1,
            isOpen: isNarrowed || children[keywordID] == nil ? nil : memory.openIDs.contains(keywordID))
    }

    func hasRow(_ keywordID: Int64) -> Bool {
        // The memory isn't observable, so this makes SwiftUI ask again when something was opened or closed.
        _ = rowsRevision
        guard let path = tree?.path(of: keywordID), !path.isEmpty else {
            return false
        }
        return shownIDs?.contains(keywordID) ?? path.dropLast().allSatisfy { memory.openIDs.contains($0.id) }
    }

    var highlightedRow: KeywordListRow? { highlighted.flatMap(row) }

    /// Asks the list to scroll to a keyword.
    func reveal(_ keywordID: Int64) {
        revealed = OutlineReveal(id: keywordID, number: (revealed?.number ?? 0) + 1, needsSelection: false)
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

    /// Shows these keywords.
    func show(_ tree: KeywordTree?) {
        if let tree, moving != nil {
            moving?.show(tree)
        }
        guard tree != self.tree else {
            return
        }
        children = Dictionary(grouping: tree?.keywords ?? [], by: \.parentID).mapValues { siblings in
            siblings.sorted { $0.name.text.localizedStandardCompare($1.name.text) == .orderedAscending }
        }
        if self.tree == nil, let tree {
            // Only once: until chidori quits, undo can bring back a deleted keyword, as it was.
            memory.forget(allBut: tree.keywords.map(\.id))
        }
        self.tree = tree
        allNodes = OutlineNodeSnapshot.makeTree(from: flatRows { _ in true }, reusing: allNodes)
        updateNodes()
    }

    /// Opens or closes a keyword for a key. What is open inside it stays so.
    func setOpen(_ isOpen: Bool, _ keywordID: Int64) {
        memory.change([keywordID], isOpen: isOpen)
    }

    /// Makes sure that a keyword has a row: opens those it is in, and empties the field above
    /// the list if the text there leaves it out.
    func showRow(of keywordID: Int64) {
        guard let tree, !hasRow(keywordID) else {
            return
        }
        text = ""
        memory.change(tree.path(of: keywordID).dropLast().map(\.id), isOpen: true)
    }

    private func updateNodes() {
        shownIDs = tree.flatMap { tree in
            tree.keywords(containing: text).map { found in Set(found.flatMap { tree.path(of: $0.id).map(\.id) }) }
        }
        nodes = shownIDs.map { ids in OutlineNodeSnapshot.makeTree(from: flatRows(where: ids.contains)) } ?? allNodes
        rowsChanged()
    }

    /// Those with the same keyword around them are in the order of Finder.
    private func flatRows(where isShown: (Int64) -> Bool) -> [OutlineFlatRow<Int64>] {
        children.values.flatMap { siblings in
            siblings.filter { isShown($0.id) }.map {
                OutlineFlatRow(id: $0.id, parentID: $0.parentID, title: $0.name.text, detail: nil)
            }
        }
    }

    private func rowsChanged() {
        rowsRevision += 1
        // No key may be about a keyword that nobody sees.
        if let highlighted, !hasRow(highlighted) {
            self.highlighted = nil
        }
    }
}
