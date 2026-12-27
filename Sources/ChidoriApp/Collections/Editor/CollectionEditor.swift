import Foundation
import Observation
import ChidoriDomain

/// What the sheet for a new or an old smart collection shows. Nothing of it is saved before the
/// user chooses Save.
@MainActor
@Observable
final class CollectionEditor: Identifiable {
    /// Nil for a new one.
    let collection: CollectionReference?
    /// The rules couldn't be read, so these are new ones that take their place.
    let replacesRules: Bool
    let today: CaptureDay

    var name: String {
        didSet {
            guard name != oldValue else { return }
            nameProblem = nil
            failure = nil
        }
    }
    private(set) var draft: RuleDraft
    private(set) var context: RuleContext
    /// The groups whose rules aren't shown.
    private(set) var closed: Set<Int> = []
    /// The row that the keys are about.
    var selectedRow = 0
    /// What the catalog said about the name when saving.
    var nameProblem: String?
    /// Why the last attempt to save failed.
    var failure: String?
    /// How far Save is. While it waits for earlier changes, the user can still take it back.
    enum Saving {
        case no, waiting, writing
    }
    var saving = Saving.no
    var isSaving: Bool { saving != .no }
    /// Whether the user is asked if the changes can go.
    var isAskingToDiscard = false
    /// Which rows have the keyboard.
    @ObservationIgnored let focus = RuleFocus()

    @ObservationIgnored private let nameBefore: String
    @ObservationIgnored private let draftBefore: RuleDraft

    /// - Parameter rules: Nil for a new smart collection, or if its rules couldn't be read.
    init(_ collection: CollectionReference?, rules: RuleTree?, context: RuleContext, today: CaptureDay) {
        self.collection = collection
        replacesRules = collection != nil && rules == nil
        self.context = context
        self.today = today
        let draft = rules.map { RuleDraft($0) } ?? RuleDraft()
        nameBefore = collection?.name?.text ?? ""
        draftBefore = draft
        name = nameBefore
        self.draft = draft
        selectedRow = lines.dropFirst().first?.id ?? 0
    }

    var lines: [RuleDraft.Line] { draft.lines(closed: closed) }
    var selectedLine: RuleDraft.Line? { lines.first { $0.id == selectedRow } }
    var hasChanges: Bool { name != nameBefore || draft != draftBefore }

    // MARK: - Saving

    /// Below the name. An empty one isn't a mistake yet, so only `whyNotSaved` tells about it.
    func shownNameProblem(in tree: CollectionTree?) -> String? {
        nameProblem ?? (name.isEmpty ? nil : CollectionText.problem(withName: name, of: collection, in: tree))
    }

    var ruleProblem: RuleProblem? {
        do {
            _ = try draft.rules(in: context)
            return nil
        } catch {
            return error
        }
    }

    /// Why Save is off, or nil if it isn't.
    func whyNotSaved(in tree: CollectionTree?) -> String? {
        if name.isEmpty { return CollectionText.enterName }
        if shownNameProblem(in: tree) != nil { return CollectionText.changeName }
        return ruleProblem.map { EditorText.problem($0.reason) }
    }

    // MARK: - Changing the rules

    func setRule(_ rule: DraftRule, of id: Int) {
        failure = nil
        draft.setRule(rule, of: id)
    }

    func setGroupKind(_ kind: RuleDraft.GroupKind, of id: Int) {
        failure = nil
        draft.setKind(kind, of: id)
    }

    /// Selects the new row, so that the keys go on there.
    func add(group: Bool, to groupID: Int) {
        failure = nil
        if let new = draft.add(group: group, to: groupID) {
            closed.remove(groupID)
            selectedRow = new
        }
    }

    func remove(_ id: Int) {
        failure = nil
        if let next = draft.remove(id) { selectedRow = next }
    }

    func setClosed(_ isClosed: Bool, _ id: Int) {
        if isClosed {
            closed.insert(id)
            if selectedLine == nil { selectedRow = id }
        } else {
            closed.remove(id)
        }
    }

    /// Something that the rules name was changed or deleted meanwhile.
    func show(_ context: RuleContext) { self.context = context }

    // MARK: - Keys

    /// What the arrow keys do in the list, as in the folder tree.
    enum Step {
        case up, down, into, out
    }

    /// - Returns: Whether there was something to go to, or to open or close.
    @discardableResult
    func step(_ step: Step) -> Bool {
        false
    }
}
