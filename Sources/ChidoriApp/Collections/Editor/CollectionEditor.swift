import Foundation
import Observation
import ChidoriDomain

/// What a new smart collection begins with instead of an empty name and any rule: those for a folder,
/// or those of another smart collection.
struct CollectionStart {
    var name = ""
    let draft: RuleDraft

    /// The rule finds what is in any folder with this name, also after the folder moved. The name goes
    /// in as it is, so if a rule can't have it, the editor says why.
    init(for folder: Folder) {
        name = folder.displayName
        draft = RuleDraft(DraftRule(.path("/\(folder.displayName)/")))
    }

    init(like rules: RuleTree) { draft = RuleDraft(rules) }
}

/// What the sheet for a new or an old smart collection shows. Nothing of it is saved before the
/// user chooses Save.
@MainActor
@Observable
final class CollectionEditor: Identifiable {
    /// Nil for a new one. An earlier change can still move it while the sheet is open.
    private(set) var collection: CollectionReference?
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
    /// The collection folder that it is or will be in, or nil for the top level.
    var folderID: Int64? {
        get { destination.map(\.folderID) ?? placeBefore }
        set {
            guard newValue != folderID else { return }
            destination = newValue == placeBefore ? nil : CollectionDestination(folderID: newValue)
            nameProblem = nil
            failure = nil
        }
    }
    /// Where the user wants it instead. Nil if it stays where it is, which an earlier change can
    /// still decide.
    private(set) var destination: CollectionDestination?
    /// Where it is, or where a new one goes without a choice.
    private var placeBefore: Int64?
    private(set) var draft: RuleDraft {
        didSet {
            countMatches()
            // The rows aren't where they were.
            drag.end()
        }
    }
    private(set) var context: RuleContext {
        didSet { countMatches() }
    }
    /// How many photos fit the rules.
    let matches = MatchCounter()
    /// The groups whose rules aren't shown.
    private(set) var closed: Set<Int> = [] {
        // As above.
        didSet { drag.end() }
    }
    /// The row that the keys are about.
    var selectedRow = 0
    /// What the catalog said about the name when saving.
    var nameProblem: String?
    /// Why the last attempt to save or to move a rule failed.
    var failure: String? {
        didSet { if failure != nil { failureCount += 1 } }
    }
    /// Goes up with each failure, for VoiceOver: the same one can come again.
    private(set) var failureCount = 0
    /// How far Save is. While it waits for earlier changes, the user can still take it back.
    enum Saving {
        case no, waiting, writing
    }
    private(set) var saving = Saving.no
    var isSaving: Bool { saving != .no }
    /// Whether the user is asked if the changes can go.
    var isAskingToDiscard = false {
        didSet {
            if !isAskingToDiscard {
                afterAnswer?.resume()
                afterAnswer = nil
            }
        }
    }
    /// Quitting waits here until the question is gone.
    @ObservationIgnored private var afterAnswer: CheckedContinuation<Void, Never>?
    /// Counts what the user chose to save, because one that was taken back still has its turn
    /// among the changes.
    @ObservationIgnored private var saveNumber = 0
    /// The number of the newest look at what the rules name, so that an older one that ends later
    /// changes nothing.
    @ObservationIgnored var lastLookUp = 0
    /// The row that the user is dragging.
    @ObservationIgnored let drag = RuleDrag()
    /// Goes up with each move, for VoiceOver.
    private(set) var moveCount = 0
    /// Which rows have the keyboard.
    @ObservationIgnored let focus = RuleFocus()

    /// Whether it began with the rules for a folder or of another one, where mostly the name and one
    /// text are left to type.
    @ObservationIgnored private let hasStart: Bool
    @ObservationIgnored private let nameBefore: String
    @ObservationIgnored private let draftBefore: RuleDraft

    /// - Parameters:
    ///   - folderID: Where it is or will be, or nil for the top level.
    ///   - start: What a new one begins with, or nil for any rule. It is no change that Cancel asks about.
    ///   - rules: Nil for a new smart collection, or if its rules couldn't be read.
    init(
        _ collection: CollectionReference?, inFolder folderID: Int64? = nil, startingWith start: CollectionStart? = nil,
        rules: RuleTree?, context: RuleContext, today: CaptureDay
    ) {
        self.collection = collection
        placeBefore = folderID
        replacesRules = collection != nil && rules == nil
        self.context = context
        self.today = today
        let draft = start?.draft ?? rules.map { RuleDraft($0) } ?? RuleDraft()
        hasStart = start != nil
        nameBefore = start?.name ?? collection?.name?.text ?? ""
        draftBefore = draft
        name = nameBefore
        self.draft = draft
        selectedRow = lines.dropFirst().first?.id ?? 0
    }

    var lines: [RuleDraft.Line] { draft.lines(closed: closed) }
    var selectedLine: RuleDraft.Line? { lines.first { $0.id == selectedRow } }
    var hasChanges: Bool { name != nameBefore || destination != nil || draft != draftBefore }

    // MARK: - Saving

    /// Below the name. An empty one isn't a mistake yet, so only `whyNotSaved` tells about it.
    func shownNameProblem(in tree: CollectionTree?) -> String? {
        nameProblem ?? (isNameEmpty ? nil : CollectionText.problem(
            withName: name, of: collection.map(CollectionEntry.collection), inFolder: folderID, in: tree))
    }

    /// Also with nothing but spaces.
    private var isNameEmpty: Bool { (try? CollectionName(name)) == nil }

    var ruleProblem: RuleProblem? {
        do {
            _ = try draft.rules(in: context)
            return nil
        } catch {
            return error
        }
    }

    /// Counts the photos that fit from now on.
    func startCounting(_ search: @escaping (RuleTree) async -> MatchCounter.Answer) {
        matches.start(with: try? draft.rules(in: context), search)
    }

    private func countMatches() { matches.rulesChanged(to: try? draft.rules(in: context)) }

    /// Why Save is off, or nil if it isn't.
    func whyNotSaved(in tree: CollectionTree?) -> String? {
        if isNameEmpty { return CollectionText.enterName }
        if shownNameProblem(in: tree) != nil { return CollectionText.changeName }
        return ruleProblem.map { EditorText.problem($0.reason) }
    }

    /// The user chose Save.
    ///
    /// - Parameter hasToWait: Other changes come first.
    /// - Returns: What `beginWriting` needs.
    func beginSaving(hasToWait: Bool) -> Int {
        failure = nil
        drag.end()
        saving = hasToWait ? .waiting : .writing
        saveNumber += 1
        return saveNumber
    }

    /// - Returns: False if the user has taken it back. Nothing may be saved then.
    func beginWriting(_ number: Int) -> Bool {
        guard isSaving, number == saveNumber else { return false }
        saving = .writing
        return true
    }

    /// - Returns: False if it is being written, which can't be stopped and is over in a moment.
    func takeBackSaving() -> Bool {
        guard saving != .writing else { return false }
        saving = .no
        return true
    }

    func savingFailed() { saving = .no }

    /// Asks whether the changes can go, and returns once that question is gone.
    func askToDiscard() async {
        isAskingToDiscard = true
        await withCheckedContinuation { afterAnswer = $0 }
    }

    // MARK: - Changing the rules

    /// - Returns: False while they are being saved, because the sheet then closes without the change.
    private func beginChange() -> Bool {
        guard !isSaving else { return false }
        failure = nil
        return true
    }

    func setRule(_ rule: DraftRule, of id: Int) {
        guard beginChange() else { return }
        draft.setRule(rule, of: id)
    }

    func choose(_ folder: Folder, includesSubfolders: Bool, isNegated: Bool, for id: Int) {
        context.add(folder)
        setRule(DraftRule(.folder(folder.id, includesSubfolders: includesSubfolders), isNegated: isNegated), of: id)
    }

    func setGroupKind(_ kind: RuleDraft.GroupKind, of id: Int) {
        guard beginChange() else { return }
        draft.setKind(kind, of: id)
    }

    /// Selects the new row, so that the keys go on there.
    func add(group: Bool, to groupID: Int) {
        guard beginChange() else { return }
        if let new = draft.add(group: group, to: groupID) {
            closed.remove(groupID)
            selectedRow = new
        }
    }

    func remove(_ id: Int) {
        guard beginChange() else { return }
        if let next = draft.remove(id) { selectedRow = next }
    }

    /// Moves a row, which stays the one that the keys are about. A closed group opens for it.
    func move(_ id: Int, to place: RuleDraft.Place) {
        guard beginChange() else { return }
        switch draft.moving(id, to: place) {
        case .moved(let new):
            draft = new
            closed.remove(place.groupID)
            selectedRow = id
            moveCount += 1
        case .tooDeep: failure = EditorText.tooDeep
        case .nowhere: break
        }
    }

    /// The same with the keys. Without such a place, nothing happens.
    func move(_ step: RuleDraft.MoveStep, _ id: Int) {
        if let place = draft.place(step, from: id) { move(id, to: place) }
    }

    /// What the handle of a row offers, and the list for the chosen row.
    func actions(for id: Int) -> [RuleAction] {
        guard !isSaving, let line = lines.first(where: { $0.id == id }), line.parent != nil else { return [] }
        let isGroup = if case .group = line.row.content { true } else { false }
        return RuleDraft.MoveStep.allCases.map { step in
            RuleAction(
                title: EditorText.name(step),
                isPossible: draft.place(step, from: id).map { draft.canMove(id, to: $0) } == true,
                key: step.key
            ) { [weak self] in self?.move(step, id) }
        } + [RuleAction(
            title: isGroup ? EditorText.removeGroup : EditorText.removeRule, isPossible: draft.canRemove(id)
        ) { [weak self] in self?.remove(id) }]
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

    /// The smart collections in the sidebar changed. This doesn't look into the catalog.
    func show(_ collections: CollectionTree) {
        context.collections = collections
        guard let old = collection, let new = try? collections.collection(id: old.id) else { return }
        collection = new
        placeBefore = new.folderID
    }

    // MARK: - Keys

    /// Goes from the name to the text of the first rule for a path, and chooses that rule.
    ///
    /// - Returns: False if there is none, or if the sheet didn't begin with such rules. Tab then goes on
    ///   as in any sheet.
    func goToFirstPath() -> Bool {
        guard hasStart, let line = lines.first(where: { line in
            if case .rule(let rule) = line.row.content { rule.kind == .path } else { false }
        }), focus.enterText(of: line.id) else { return false }
        selectedRow = line.id
        return true
    }

    /// What the arrow keys do in the list, as in the folder tree.
    enum Step {
        case up, down, into, out
    }

    /// - Returns: Whether there was something to go to, or to open or close.
    @discardableResult
    func step(_ step: Step) -> Bool {
        let lines = lines
        guard let index = lines.firstIndex(where: { $0.id == selectedRow }) else {
            selectedRow = lines.first?.id ?? 0
            return true
        }
        let line = lines[index]
        let isGroup = if case .group = line.row.content { true } else { false }
        let isClosed = closed.contains(line.id)
        switch step {
        case .up where index > 0: selectedRow = lines[index - 1].id
        case .down where index + 1 < lines.count: selectedRow = lines[index + 1].id
        case .into where isGroup && isClosed: setClosed(false, line.id)
        case .into where isGroup: selectedRow = lines[index + 1].id
        case .out where isGroup && !isClosed && line.parent != nil: setClosed(true, line.id)
        case .out where line.parent != nil: selectedRow = line.parent?.id ?? selectedRow
        default: return false
        }
        return true
    }
}
