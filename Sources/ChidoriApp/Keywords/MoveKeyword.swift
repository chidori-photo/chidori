import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Where a keyword can be put: into another one, or at the top level.
struct KeywordTarget: Identifiable, Equatable {
    /// Nil for the top level.
    let parentID: Int64?
    /// As in `Italy > Rome`.
    let path: String

    var id: Int64? { parentID }
}

/// What the sheet of Move Keyword… is about: the keyword, and the places to choose from. They
/// come from the keywords in memory.
struct KeywordMoving: Identifiable {
    let keywordID: Int64
    private(set) var tree: KeywordTree
    private(set) var text = ""
    /// The top level, unless the keyword is there, and then the keywords that fit the text.
    /// Those that the keyword can't go into are there too, or the user would look for them.
    private(set) var targets: [KeywordTarget] = []
    /// How many other keywords fit the text.
    private(set) var hiddenCount = 0
    /// The one that Return and the button take.
    var highlighted: KeywordTarget? {
        didSet {
            updateProblem()
        }
    }
    /// Why the keyword can't go there.
    private(set) var problem: String?

    var id: Int64 { keywordID }
    var finds: Bool { targets.contains { $0.parentID != nil } }
    var hasText: Bool { !text.allSatisfy(\.isWhitespace) }

    init(_ keywordID: Int64, in tree: KeywordTree) {
        self.keywordID = keywordID
        self.tree = tree
        updateTargets()
    }

    /// Highlights the first keyword that fits, also if the keyword can't go there. With another
    /// one, Return could take a place that the user didn't mean.
    mutating func type(_ text: String) {
        self.text = text
        updateTargets()
        highlighted = targets.first { $0.parentID != nil }
    }

    /// Other changes can finish while the user is choosing.
    mutating func show(_ tree: KeywordTree) {
        self.tree = tree
        updateTargets()
        highlighted = highlighted.flatMap { chosen in targets.first { $0.id == chosen.id } }
    }

    private mutating func updateTargets() {
        let found = tree.suggestions(for: text)
        let isAtTheTop = tree.keyword(id: keywordID)?.parentID == nil
        targets = (isAtTheTop ? [] : [KeywordTarget(parentID: nil, path: KeywordText.topLevel)])
            + found.prefix(KeywordSuggestions.limit).map {
                KeywordTarget(parentID: $0.id, path: FilterText.keyword($0.id, in: tree))
            }
        hiddenCount = max(found.count - KeywordSuggestions.limit, 0)
    }

    private mutating func updateProblem() {
        problem = highlighted.flatMap { KeywordText.whyNotMove(keywordID, into: $0.parentID, in: tree) }
    }

    /// What VoiceOver says about the highlighted place.
    var spoken: String? {
        guard let highlighted, let index = targets.firstIndex(of: highlighted) else {
            return hasText && !finds ? KeywordText.noneFound : nil
        }
        return ["\(highlighted.path), \(index + 1) of \(targets.count)", problem].compactMap(\.self).joined(separator: ". ")
    }
}

extension KeywordText {
    static let topLevel = "Top Level"
    static let moveFieldName = "Find the Keyword to Move It Into"
    static let moveHelp = "The arrow keys go through the places. Return moves the keyword, Escape cancels."
    static let choosePlace = "Choose where the keyword goes first."

    /// What the sheet says below its title.
    static func moveNote(_ keywordID: Int64, in tree: KeywordTree) -> String {
        let parent = tree.path(of: keywordID).dropLast().map(\.name.text).joined(separator: " > ")
        return "It is \(parent.isEmpty ? "at the top level" : "in “\(parent)”") now. "
            + "Photos keep it, and the keywords inside it go with it."
    }

    /// Why a keyword can't go into another one, or to the top level for nil. Nil if it can, as
    /// far as the window knows. The catalog decides it with the same rules.
    static func whyNotMove(_ keywordID: Int64, into parentID: Int64?, in tree: KeywordTree) -> String? {
        guard let keyword = tree.keyword(id: keywordID) else {
            return KeywordActionError.keywordNotFound.userMessage
        }
        guard keyword.parentID != parentID else {
            return "It is there already."
        }
        do throws(CatalogError) {
            try KeywordTree.checkMove(of: keyword, into: parentID, among: tree.keywords.map(KeywordTree.Place.init))
            return nil
        } catch {
            return moveProblem(error, into: parentID.flatMap { tree.keyword(id: $0)?.name.text })
        }
    }

    /// - Parameter parent: The name of the keyword that it should go into.
    static func moveProblem(_ error: CatalogError, into parent: String?) -> String {
        switch error {
        case .invalidKeywordTree: "A keyword can't go into itself or a keyword inside it."
        case .keywordNameTaken:
            "Another keyword \(parent.map { "in “\($0)”" } ?? "at the top level") has this name. Rename one of them first."
        default: KeywordActionError(catalogProblem: error).userMessage
        }
    }

    /// - Parameters:
    ///   - parent: Nil for the top level.
    ///   - highlighted: What is said about the keyword that is highlighted afterwards.
    static func moved(_ name: String, into parent: String?, highlighted: String?) -> String {
        said("Moved “\(name)” \(parent.map { "into “\($0)”" } ?? "to the top level")", highlighted)
    }
}

extension AppModel {
    /// Asks where to put a keyword, in a sheet.
    func startMovingKeyword(_ keywordID: Int64) {
        guard let tree = keywordTree, let name = tree.keyword(id: keywordID)?.name.text else {
            return
        }
        guard keywordsToConfirm == nil, !keywordList.isAsking else {
            setKeywordError(.questionWasOpen([name]))
            return
        }
        // The menu can be that of a keyword in the filter's popover, which is a window of its own.
        filtering.isChoosingKeywords = false
        keywordList.moving = KeywordMoving(keywordID, in: tree)
        // That of the sheet before can still be there.
        keywordList.targetField = KeywordFieldFocus()
        keywordList.targetField.takeKeyboard()
    }

    func typeKeywordTarget(_ text: String) {
        let before = keywordList.moving?.spoken
        keywordList.moving?.type(text)
        if let spoken = keywordList.moving?.spoken, spoken != before {
            announceKeywords(spoken)
        }
    }

    /// Goes to the next or the previous place. The keyboard stays in the field, so VoiceOver
    /// doesn't notice.
    func moveInKeywordTargets(forward: Bool) {
        guard let moving = keywordList.moving, !moving.targets.isEmpty else {
            return
        }
        let current = moving.highlighted.flatMap(moving.targets.firstIndex) ?? -1
        let index = min(max(current + (forward ? 1 : -1), 0), moving.targets.count - 1)
        keywordList.moving?.highlighted = moving.targets[index]
        announceKeywords(keywordList.moving?.spoken)
    }

    /// What Return and the button of the sheet do. A place that the keyword can't get leaves it
    /// open, with the reason.
    func takeKeywordTarget() {
        guard let moving = keywordList.moving else {
            return
        }
        guard let target = moving.highlighted, moving.problem == nil else {
            announceKeywords(moving.problem ?? KeywordText.choosePlace)
            return
        }
        keywordList.moving = nil
        moveKeyword(moving.keywordID, into: target.parentID)
    }

    /// Puts a keyword with everything inside it into another one, or at the top level for nil,
    /// and shows it there in the Keyword List. No photo gains or loses a keyword.
    ///
    /// It needs no sheet: dragging does the same (#537), and can ask `KeywordText.whyNotMove`
    /// before that.
    func moveKeyword(_ keywordID: Int64, into parentID: Int64?) {
        guard let environment else {
            return
        }
        // At once, so that the keyboard isn't taken from what the user does until it is done.
        goToKeyword(keywordID) { _ in }
        afterEarlierChanges { model in
            let name = KeywordText.titleName(of: keywordID, in: model.keywordTree) ?? ""
            model.keepChosenKeyword()
            do {
                let change = try await model.changePhotos(using: environment) {
                    try $0.moveKeyword(keywordID, into: parentID)
                }
                // Asked before the list has the new place, where the keyword can be out of sight.
                let isWaitedFor = model.keywordList.isAbout(keywordID)
                model.keywordRevision += 1
                await model.readKeywordTree()
                guard !change.isEmpty else {
                    model.reportEmptyChange("Nothing changed, because “\(name)” is there already")
                    return
                }
                let parent = parentID.flatMap { KeywordText.titleName(of: $0, in: model.keywordTree) }
                // By now, the keyboard can be elsewhere, or the arrow keys on another keyword.
                let list = model.keywordList
                if isWaitedFor, list.field.isWaiting || list.field.hasKeyboard,
                   list.highlighted.map({ $0 == keywordID }) ?? true {
                    model.goToKeyword(keywordID) {
                        model.announceKeywords(KeywordText.moved(name, into: parent, highlighted: $0))
                    }
                } else {
                    model.announceKeywords(KeywordText.moved(name, into: parent, highlighted: nil))
                }
                await model.filterAfterChange(.keywords)
            } catch CatalogError.keywordNotFound {
                model.keywordRevision += 1
                model.setKeywordError(.keywordNotFound)
            } catch {
                let parent = parentID.flatMap { model.keywordTree?.keyword(id: $0)?.name.text }
                model.setKeywordError(.notMoved(
                    name, reason: KeywordText.moveProblem(error as? CatalogError ?? .storageFailure, into: parent)))
            }
        }
    }

    /// Shows a keyword in the list, highlights it, and gives the keyboard to the field above. The
    /// list scrolls only if the keyword is out of view.
    ///
    /// - Parameter action: Gets what VoiceOver says about it.
    private func goToKeyword(_ keywordID: Int64, then action: @escaping (String?) -> Void) {
        if !showsRightPanel {
            toggleRightPanel()
        }
        if !expandsKeywordList {
            expandsKeywordList = true
        }
        let list = keywordList
        list.showRow(of: keywordID)
        if list.field.takeKeyboard(rowsBelow: list.rows.count, inListOf: keywordField) {
            action(highlightKeyword(keywordID))
        } else {
            // The panel was hidden, or its section closed.
            list.fieldRequest += 1
            list.field.takeKeyboard { [self] in action(highlightKeyword(keywordID)) }
        }
    }

    /// ⇧K stays about the same keyword. One that was new when it was chosen is found by its path,
    /// which is about to change.
    private func keepChosenKeyword() {
        if chosenKeywordSetting?.id == nil, case .existing(let id)? = chosenKeyword?.choice {
            chosenKeywordSetting?.id = id
        }
    }
}

extension KeywordListState {
    /// Whether the keys are about this keyword, or will be once the field is there.
    func isAbout(_ keywordID: Int64) -> Bool {
        field.isWaiting || field.hasKeyboard && highlighted == keywordID
    }
}

/// Asks where a keyword goes: a field to find another keyword, and the places below it.
struct MoveKeywordView: View {
    let model: AppModel
    let moving: KeywordMoving

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Move “\(KeywordText.titleName(of: moving.keywordID, in: moving.tree) ?? "")”")
                .font(.role(.heading))
                .accessibilityAddTraits(.isHeader)
            KeywordPlaceText(KeywordText.moveNote(moving.keywordID, in: moving.tree))
                .font(.role(.explanation))
                .fixedSize(horizontal: false, vertical: true)
            KeywordTextField(
                text: moving.text,
                label: KeywordText.moveFieldName,
                help: KeywordText.moveHelp,
                focus: model.keywordList.targetField,
                isSearch: true,
                onChange: { model.typeKeywordTarget($0) },
                onMove: {
                    model.moveInKeywordTargets(forward: $0)
                    return true
                },
                onReturn: {
                    if !NSApplication.shared.isKeyHeldDown {
                        model.takeKeywordTarget()
                    }
                },
                onDelete: { false },
                onEscape: { model.keywordList.moving = nil },
                onLeave: {}
            )
            KeywordTargetList(moving: moving) { model.keywordList.moving?.highlighted = $0 }
            // Always takes up its room, so that the buttons don't move while typing.
            KeywordProblem(text: moving.problem ?? " ")
                .opacity(moving.problem == nil ? 0 : 1)
                .accessibilityHidden(moving.problem == nil)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.keywordList.moving = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Move") { model.takeKeywordTarget() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(moving.highlighted == nil || moving.problem != nil)
            }
        }
        .padding()
        .frame(width: 400)
    }
}

/// The places to choose from. Always equally high.
private struct KeywordTargetList: View {
    let moving: KeywordMoving
    let onChoose: (KeywordTarget) -> Void

    var body: some View {
        ScrollViewReader { scrolling in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(moving.targets) { target in
                        let isHighlighted = target == moving.highlighted
                        KeywordChoiceButton(
                            path: target.path, isHighlighted: isHighlighted,
                            takesReturn: isHighlighted && moving.problem == nil, spoken: target.path
                        ) { onChoose(target) }
                    }
                    if let hint {
                        Text(hint)
                            .font(.role(.explanation))
                            .monospacedDigit()
                            .padding(.vertical, 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 7)
                .padding(.horizontal, 10)
            }
            .onChange(of: moving.highlighted) { _, target in
                if let target {
                    scrolling.scrollTo(target.id)
                }
            }
        }
        // Nine places and the line below them.
        .frame(height: 234)
        .background(Color(nsColor: .tertiarySystemFill), in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Places")
    }

    private var hint: String? {
        if moving.hiddenCount > 0 {
            return KeywordText.hidden(moving.hiddenCount)
        }
        return moving.hasText && !moving.finds ? KeywordText.noneFound : nil
    }
}

extension View {
    /// Asks where a keyword goes.
    func movesKeywords(model: AppModel) -> some View {
        sheet(item: Binding(
            get: { model.keywordList.moving },
            set: { model.keywordList.moving = $0 }
        )) { moving in
            MoveKeywordView(model: model, moving: moving)
        }
    }
}

#if DEBUG
#Preview("Moving a keyword") {
    let model = PreviewFixtures.makeModel()
    model.keywordTree = try? model.environment?.photoKeywords.all()
    model.startMovingKeyword(3)
    model.typeKeywordTarget("i")
    return model.keywordList.moving.map { MoveKeywordView(model: model, moving: $0) }
}
#endif
