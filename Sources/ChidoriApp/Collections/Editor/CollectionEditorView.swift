import SwiftUI
import ChidoriDomain

/// The sheet for a new or an old smart collection: its name, its rules as a list, and Save.
///
/// `⌘Return` saves from anywhere. Return alone belongs to the rules, where it goes into a row.
struct CollectionEditorView: View {
    /// The widest rule has room for its controls, however far in it is.
    static let minWidth: CGFloat = 806
    nonisolated static let saveKey = KeyboardShortcut(.return, modifiers: .command)

    let model: AppModel
    @Bindable var editor: CollectionEditor

    private var tree: CollectionTree? { model.collections.tree }

    var body: some View {
        let why = editor.whyNotSaved(in: tree)
        let waits = editor.saving == .waiting ? EditorText.waits : nil
        let matches = model.matchText(for: editor, above: editor.failure ?? waits ?? why)
        VStack(alignment: .leading, spacing: 10) {
            Text(EditorText.title(isNew: editor.collection == nil))
                .font(.role(.heading))
                .accessibilityAddTraits(.isHeader)
            if editor.replacesRules {
                Label(EditorText.replaces, systemImage: MessageKind.note.symbol)
                    .font(.role(.explanation))
                    .fixedSize(horizontal: false, vertical: true)
            }
            nameField
                .disabled(editor.isSaving)
            RuleList(model: model, editor: editor) { model.cancelEditing(editor) }
                .disabled(editor.isSaving)
            Text(matches)
                .font(.callout)
                .monospacedDigit()
                .lineLimit(1)
                .help(matches)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                // The reason stands beside the button that is off. It may take two lines, for which
                // there is always room.
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if editor.failure != nil {
                        Image(systemName: MessageKind.problem.symbol)
                            .accessibilityHidden(true)
                    }
                    Text(editor.failure ?? waits ?? why ?? "")
                        .lineLimit(2)
                        .accessibilityLabel(editor.failure.map(MessageKind.problem.spoken) ?? waits ?? why ?? "")
                        .accessibilityHidden(editor.failure == nil && waits == nil && why == nil)
                }
                .font(.role(.explanation))
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                Button("Cancel", role: .cancel) { model.cancelEditing(editor) }
                    .keyboardShortcut(.cancelAction)
                    .disabled(editor.saving == .writing)
                Button("Save") { model.saveEditedCollection() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(Self.saveKey)
                    .disabled(why != nil || editor.isSaving)
                    .help(why ?? "Save (⌘Return)")
                    .accessibilityHint(why ?? "")
            }
        }
        .padding()
        // The smallest window has 960 by 500 points.
        .frame(minWidth: Self.minWidth, minHeight: 360, idealHeight: 440)
        .letsQuit()
        // Indexing and other changes go on behind the sheet.
        .task(id: NamedByRules(editor.draft.targets, in: model)) { await model.updateRuleContext(of: editor) }
        .confirmationDialog(EditorText.discardQuestion, isPresented: $editor.isAskingToDiscard) {
            Button(EditorText.discard, role: .destructive) { model.closeEditor(editor) }
            Button(EditorText.keepEditing, role: .cancel) {}
        }
        // VoiceOver doesn't notice text that appears elsewhere.
        .onChange(of: editor.failureCount) {
            if let failure = editor.failure { Announcement.post(MessageKind.problem.spoken(failure)) }
        }
        .onChange(of: editor.saving) { _, saving in
            if saving == .waiting { Announcement.post(EditorText.waits) }
        }
        .onChange(of: editor.matches.newsCount) { Announcement.post(model.spokenMatches(of: editor)) }
        .onChange(of: editor.shownNameProblem(in: tree)) { _, problem in
            if let problem { Announcement.post(problem) }
        }
    }

    private var nameField: some View {
        let problem = editor.shownNameProblem(in: tree)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Name")
                    .accessibilityHidden(true)
                TextField("Name", text: $editor.name)
                    .labelsHidden()
                    .accessibilityLabel("Name")
                    .accessibilityHint(problem ?? "")
                    .onKeyPress(keys: [.tab]) { press in
                        // Caps Lock counts as a modifier too, but changes nothing here.
                        press.modifiers.isDisjoint(with: [.shift, .command, .control, .option])
                            && editor.goToFirstPath() ? .handled : .ignored
                    }
                let places = model.collections.places
                // Without collection folders, there is no choice.
                if places.count > 1 {
                    Text("In")
                        .accessibilityHidden(true)
                    CollectionPlaceMenu(places: places, folderID: $editor.folderID)
                        .frame(maxWidth: 260)
                }
            }
            // Always takes up its line, so that the rules don't move while typing.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if problem != nil {
                    Image(systemName: MessageKind.problem.symbol)
                        .accessibilityHidden(true)
                }
                Text(problem ?? " ")
                    .accessibilityHidden(problem == nil)
            }
            .font(.role(.explanation))
        }
    }
}

/// What the rules name, as the window knows it now. Indexing changes the list of folders several
/// times a second for hours, but this only if one of these is moved, goes missing or comes back.
private struct NamedByRules: Equatable {
    private struct Named: Equatable {
        let path: String
        var isMissing = false
    }

    /// Without those that the window doesn't know.
    private var named: [RuleTarget: Named] = [:]

    /// Reads only the lists that the rules need, so that SwiftUI doesn't ask again when another changes.
    @MainActor
    init(_ targets: Set<RuleTarget>, in model: AppModel) {
        for target in targets {
            named[target] = switch target {
            case .keyword(let id): Named(path: FilterText.keyword(id, in: model.keywordTree))
            case .folder(let id):
                model.folderList.known([id]).first.map { Named(path: $0.path.displayPath, isMissing: $0.isMissing) }
            case .collection(let id):
                model.collections.collection(id).map { Named(path: model.collections.path(of: $0)) }
            }
        }
    }
}

/// The rules as one list, whose keys are those of the folder tree.
private struct RuleList: View {
    let model: AppModel
    let editor: CollectionEditor
    let onEscape: () -> Void

    @State private var hasKeyboard = false
    @Environment(\.appearsActive) private var isInFront

    var body: some View {
        let lines = editor.lines
        let indent = Self.indent(deepest: lines.map(\.depth).max() ?? 0)
        let dragged = editor.drag.row.map(editor.draft.ids) ?? []
        ScrollViewReader { scrolling in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(lines) { line in
                        RuleRow(model: model, editor: editor, line: line, level: indent)
                            .overlay { frame(line) }
                            .opacity(dragged.contains(line.id) ? 0.4 : 1)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.rows)) } action: {
                                editor.drag.frames[line.id] = $0
                            }
                            // A click beside the controls. They handle their own.
                            .contentShape(.rect)
                            .onTapGesture { select(line.id) }
                    }
                }
                .coordinateSpace(.named(Self.rows))
                .background { RuleDragArea(drag: editor.drag) }
                .overlay(alignment: .topLeading) { dropLine(indent) }
                .padding(8)
            }
            .onChange(of: editor.moveCount) {
                scrolling.scrollTo(editor.selectedRow)
                if let line = editor.selectedLine { Announcement.post(EditorText.moved(line)) }
            }
            .onChange(of: editor.selectedRow) { _, row in
                scrolling.scrollTo(row)
                // The list keeps the keyboard, so VoiceOver doesn't go to the row by itself.
                if hasKeyboard { Announcement.post(spoken) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RuleListKeys(
                spoken: spoken, focus: editor.focus, onKey: take,
                actions: { [editor] in editor.actions(for: editor.selectedRow) }
            ) { hasKeyboard = $0 }
        }
        .background(Color(nsColor: .tertiarySystemFill), in: .rect(cornerRadius: 8))
    }

    /// The coordinates of the rows inside what scrolls.
    private nonisolated static let rows = "rows"

    /// Where the row that is dragged would go. In the color of text, because blue is for what is
    /// selected.
    @ViewBuilder
    private func dropLine(_ indent: CGFloat) -> some View {
        if case .line(let above, let depth) = editor.drag.target?.mark, let row = editor.drag.frames[above] {
            Capsule()
                .fill(.primary)
                .frame(height: 2)
                .padding(.leading, 6 + CGFloat(depth) * indent)
                // The rows are 2 points apart.
                .offset(y: row.maxY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// How much further in each level is. The narrowest sheet has room for this many points beside
    /// the longest row and a permanent scroll bar, so many levels share them instead of pushing
    /// the buttons out.
    private static func indent(deepest: Int) -> CGFloat { min(20, 72 / CGFloat(max(deepest, 1))) }

    private var spoken: String {
        editor.selectedLine.map {
            EditorText.spoken($0, isClosed: editor.closed.contains($0.id), in: editor.context, labels: model.labelText)
        } ?? ""
    }

    /// Blue only while the keys go to the list, as everywhere. Otherwise it is as clear as around
    /// the chosen label in the filter, also while another window is in front.
    @ViewBuilder
    private func frame(_ line: RuleDraft.Line) -> some View {
        if editor.drag.target?.mark == .group(line.id) {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.primary, lineWidth: 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else if line.id == editor.selectedRow {
            let isBlue = hasKeyboard && isInFront
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isBlue ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(0.75)), lineWidth: isBlue ? 2 : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func select(_ row: Int) {
        editor.selectedRow = row
        editor.focus.returnToList()
    }

    private func take(_ key: RuleListView.Key) {
        switch key {
        case .step(let step): editor.step(step)
        case .move(let step): editor.move(step, editor.selectedRow)
        case .enter: editor.focus.enter(editor.selectedRow)
        case .remove: editor.remove(editor.selectedRow)
        case .escape: onEscape()
        }
    }
}

/// One rule, or the line that begins a group.
private struct RuleRow: View {
    let model: AppModel
    let editor: CollectionEditor
    let line: RuleDraft.Line
    /// How much further in each level is.
    let level: CGFloat

    private var id: Int { line.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                handle
                switch line.row.content {
                case .group(let kind, let rows): group(kind, rows.count)
                case .rule(let rule): RuleParts(model: model, editor: editor, id: id, rule: rule)
                }
                removeButton
            }
            .frame(height: 24)
            if case .rule(let rule) = line.row.content, let hint = EditorText.hint(rule, in: editor.context) {
                Text(hint)
                    .font(.role(.small))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 40)
                    .accessibilityLabel(hint == EditorText.countsAsOne ? EditorText.countsAsOneSpoken : hint)
            }
        }
        .padding(.vertical, 3)
        .padding(.trailing, 6)
        .padding(.leading, 6 + CGFloat(line.depth) * level)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spoken)
    }

    private var spoken: String {
        EditorText.spoken(line, isClosed: isClosed, in: editor.context, labels: model.labelText)
    }

    /// The outermost group has none, but its room stays.
    @ViewBuilder
    private var handle: some View {
        if line.parent == nil {
            Color.clear.frame(width: 14, height: 22)
        } else {
            RuleHandle(
                label: EditorText.handle(spoken), place: place(RulePlace.handleColumn), level: level, editor: editor)
                .frame(width: 14, height: 22)
        }
    }

    private var isClosed: Bool { editor.closed.contains(id) }

    private func place(_ column: Int) -> RulePlace { RulePlace(focus: editor.focus, row: id, column: column) }

    @ViewBuilder
    private func group(_ kind: RuleDraft.GroupKind, _ count: Int) -> some View {
        Button {
            editor.setClosed(!isClosed, id)
        } label: {
            Image(systemName: isClosed ? "chevron.right" : "chevron.down")
                .imageScale(.small)
                .frame(width: 14, height: 20)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isClosed ? "Open Group" : "Close Group")
        let kinds = RuleDraft.GroupKind.allCases
        RuleMenu(
            label: "How the rules count together",
            choices: kinds.map { .init(title: EditorText.name($0)) }, chosen: kinds.firstIndex(of: kind),
            place: place(0)
        ) { editor.setGroupKind(kinds[$0], of: id) }
            .frame(width: 110)
        Text(isClosed ? "\(EditorText.theseFit) (\(count))" : EditorText.theseFit)
            .monospacedDigit()
            .accessibilityHidden(true)
        Spacer(minLength: 0)
        addButton(EditorText.addRule, "plus", isGroup: false, column: 1)
        addButton(EditorText.addGroup, "plus.square.on.square", isGroup: true, column: 2)
    }

    private func addButton(_ title: String, _ symbol: String, isGroup: Bool, column: Int) -> some View {
        let isEnabled = editor.draft.canAdd(group: isGroup, to: id)
        return RuleButton(
            label: title, look: .symbol(symbol), help: isEnabled ? title : EditorText.full,
            place: place(column)
        ) {
            editor.add(group: isGroup, to: id)
            editor.focus.returnToList()
        }
        .disabled(!isEnabled)
        .frame(width: 22, height: 22)
    }

    /// The outermost group has none, but its room stays, so that the buttons stand in columns.
    @ViewBuilder
    private var removeButton: some View {
        if line.parent == nil {
            Color.clear.frame(width: 22, height: 22)
        } else {
            let isGroup = if case .group = line.row.content { true } else { false }
            let title = isGroup ? EditorText.removeGroup : EditorText.removeRule
            let isEnabled = editor.draft.canRemove(id)
            RuleButton(
                label: title, look: .symbol("minus"), help: isEnabled ? title : EditorText.lastRule,
                place: place(9)
            ) {
                editor.remove(id)
                editor.focus.returnToList()
            }
            .disabled(!isEnabled)
            .frame(width: 22, height: 22)
        }
    }
}

/// The menus and the value of a rule.
private struct RuleParts: View {
    let model: AppModel
    let editor: CollectionEditor
    let id: Int
    let rule: DraftRule

    @State private var isChoosingKeyword = false
    @State private var isChoosingFolder = false

    var body: some View {
        // The place of the arrow that closes a group. A triangle there says that something is wrong.
        Image(systemName: MessageKind.problem.symbol)
            .opacity(editor.context.marks(rule) ? 1 : 0)
            .frame(width: 14)
            .accessibilityHidden(true)
        if let kind = rule.kind {
            let kinds = RuleKind.allCases
            RuleMenu(
                label: "What the rule is about", choices: kinds.map { .init(title: EditorText.name($0), group: EditorText.name($0.group)) },
                chosen: kinds.firstIndex(of: kind), place: place(0)
            ) { index in
                // Choosing the same again keeps the value.
                if kinds[index] != kind { set(DraftRule(kinds[index], today: editor.today)) }
            }
            .frame(width: 176)
            let relations = EditorText.relations(of: rule)
            RuleMenu(
                label: "How it is meant", choices: relations.map { .init(title: $0.name) },
                chosen: relations.firstIndex { $0.rule == rule }, place: place(1)
            ) { set(relations[$0].rule) }
                .frame(width: 130)
            HStack(spacing: 6) { value }
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(EditorText.value(of: rule, in: editor.context, labels: model.labelText))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(EditorText.value(of: rule, in: editor.context, labels: model.labelText))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func place(_ column: Int) -> RulePlace { RulePlace(focus: editor.focus, row: id, column: column) }

    private func set(_ rule: DraftRule) { editor.setRule(rule, of: id) }

    private func set(_ value: DraftRule.Value) { set(DraftRule(value, isNegated: rule.isNegated)) }

    @ViewBuilder
    private var value: some View {
        switch rule.value {
        case .label(let label):
            let labels = ColorLabelText.choices
            RuleMenu(
                label: "Color label",
                choices: labels.map { label in
                    let text = model.labelText.ruleText(for: label)
                    return .init(title: text, image: label?.swatch(called: text))
                },
                chosen: labels.firstIndex(of: label), place: place(2)
            ) { set(.label(labels[$0])) }
                .frame(width: 130)
        case .rating(let rating):
            let ratings = EditorText.ratings
            RuleMenu(
                label: FilterText.ratingName, choices: ratings.map { .init(title: FilterText.rating($0)) },
                chosen: ratings.firstIndex(of: rating), place: place(2)
            ) { set(.rating(ratings[$0])) }
                .frame(width: 150)
        case .kind(let kind):
            let kinds = MediaKind.allCases
            RuleMenu(
                label: "Kind of file", choices: kinds.map { .init(title: EditorText.name($0)) },
                chosen: kinds.firstIndex(of: kind), place: place(2)
            ) { set(.kind(kinds[$0])) }
                .frame(width: 130)
        case .keyword(let keywordID, let includesNested):
            keyword(keywordID, includesNested)
        case .noKeyword:
            EmptyView()
        case .numberOfKeywords(let numbers):
            self.numbers(numbers)
        case .captured(let dates):
            days(dates)
        case .path(let text):
            RuleTextField(label: "Text in the path", text: text, place: place(2)) { set(.path($0)) }
        case .folder(let folderID, let includesSubfolders):
            folder(folderID, includesSubfolders)
        case .collection(let chosen):
            RuleCollectionMenu(
                title: chosen == nil ? EditorText.choose : EditorText.collection(chosen, in: editor.context),
                choices: CollectionChoice.choices(in: model.collections.nodes, context: editor.context),
                noChoice: editor.context.collections == nil ? CollectionText.couldNotRead : EditorText.noOtherCollections,
                chosen: chosen, place: place(2)
            ) { set(.collection($0)) }
                .frame(maxWidth: 260)
        case .fixed:
            EmptyView()
        }
    }

    @ViewBuilder
    private func keyword(_ keywordID: Int64?, _ includesNested: Bool) -> some View {
        let isKnown = keywordID.map(editor.context.hasKeyword) == true
        if let keywordID, !isKnown {
            Text(FilterText.keyword(keywordID, in: editor.context.keywords))
                .fixedSize()
        }
        let path = isKnown ? keywordID.map { FilterText.keyword($0, in: editor.context.keywords) } : nil
        RuleButton(
            label: path.map { "Keyword: \($0)" } ?? "Choose a Keyword", look: .title(path ?? EditorText.choose),
            help: path ?? "", place: place(2)
        ) { isChoosingKeyword = true }
            .frame(maxWidth: 260)
            .fixedSize(horizontal: path == nil, vertical: false)
            .popover(isPresented: $isChoosingKeyword, arrowEdge: .bottom) {
                KeywordFinder(keywords: editor.context.keywords, fieldName: "Keyword for the rule") { chosen in
                    set(.keyword(chosen, includesNested: includesNested))
                    isChoosingKeyword = false
                } onClose: {
                    isChoosingKeyword = false
                }
                .padding(12)
                .frame(width: 320, alignment: .leading)
            }
        RuleButton(
            label: EditorText.nested, look: .checkBox(EditorText.nested, isOn: includesNested),
            help: EditorText.nestedHelp, place: place(3)
        ) { set(.keyword(keywordID, includesNested: !includesNested)) }
            .fixedSize()
    }

    @ViewBuilder
    private func folder(_ folderID: Int64?, _ includesSubfolders: Bool) -> some View {
        let known = folderID.flatMap(editor.context.folder)
        if folderID != nil, known == nil {
            Text(EditorText.folder(folderID, in: editor.context))
                .fixedSize()
        }
        let path = known?.path.displayPath
        RuleButton(
            label: path.map { "Folder: \($0)" } ?? "Choose a Folder", look: .title(path ?? EditorText.choose),
            help: path ?? "", place: place(2)
        ) { isChoosingFolder = true }
            .frame(maxWidth: 260)
            .fixedSize(horizontal: known == nil, vertical: false)
            .popover(isPresented: $isChoosingFolder, arrowEdge: .bottom) {
                FolderChoiceTree(list: model.folderList, labels: model.labelText, chosen: folderID) { chosen in
                    if let chosen { editor.choose(chosen, includesSubfolders: includesSubfolders, isNegated: rule.isNegated, for: id) }
                    isChoosingFolder = false
                }
            }
        RuleButton(
            label: EditorText.subfolders, look: .checkBox(EditorText.subfolders, isOn: includesSubfolders),
            help: FolderSortText.includesSubfolders, place: place(3)
        ) { set(.folder(folderID, includesSubfolders: !includesSubfolders)) }
            .fixedSize()
    }

    @ViewBuilder
    private func numbers(_ numbers: DraftNumbers) -> some View {
        let isBetween = numbers.form == .between
        RuleTextField(label: isBetween ? "First number" : "Number", text: numbers.first, place: place(2)) { typed in
            var numbers = numbers
            numbers.first = typed
            set(.numberOfKeywords(numbers))
        }
        .frame(width: Self.numberWidth)
        if isBetween {
            Text("and")
                .accessibilityHidden(true)
            RuleTextField(label: "Second number", text: numbers.last, place: place(3)) { typed in
                var numbers = numbers
                numbers.last = typed
                set(.numberOfKeywords(numbers))
            }
            .frame(width: Self.numberWidth)
        }
    }

    /// Room for the largest number.
    private static let numberWidth: CGFloat = 60

    @ViewBuilder
    private func days(_ dates: DraftDates) -> some View {
        RuleDatePicker(
            label: dates.form == .between ? "First day" : "Day", day: dates.first, place: place(2)
        ) { day in
            var dates = dates
            dates.first = day
            set(.captured(dates))
        }
        .fixedSize()
        if dates.form == .between {
            Text("and")
                .accessibilityHidden(true)
            RuleDatePicker(label: "Last day", day: dates.last, place: place(3)) { day in
                var dates = dates
                dates.last = day
                set(.captured(dates))
            }
            .fixedSize()
        }
    }
}

#if DEBUG
#Preview("New") {
    if let editor = try? PreviewFixtures.makeEditor(of: nil) {
        CollectionEditorView(model: PreviewFixtures.makeCollectionsModel(), editor: editor)
    }
}

#Preview("Rules of every kind") {
    if let editor = try? PreviewFixtures.makeEditor(of: PreviewFixtures.ruleOfEveryKind()) {
        CollectionEditorView(model: PreviewFixtures.makeCollectionsModel(), editor: editor)
    }
}
#endif
