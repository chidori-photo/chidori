import SwiftUI
import ChidoriDomain

/// The field for adding keywords, with what it offers and asks below it.
struct KeywordField: View {
    let model: AppModel

    private var isChoosing: Bool { model.keywordEntry.isChoosing }

    var body: some View {
        // Choosing the keyword for ⇧K changes no file.
        let isOff = !isChoosing && model.cannotGetKeywords
        VStack(alignment: .leading, spacing: 6) {
            if isChoosing {
                // The field looks the same, but Return does something else.
                Text(KeywordText.chooseHelp)
                    .font(.role(.explanation))
            }
            KeywordTextField(
                text: model.keywordEntry.text,
                label: isChoosing ? KeywordText.chooseFieldName : KeywordText.fieldName,
                help: isOff ? KeywordText.cantGetKeywords : isChoosing ? KeywordText.chooseHelp : KeywordText.fieldHelp,
                focus: model.keywordField,
                isEnabled: !isOff,
                onChange: { model.typeKeywords($0) },
                onMove: { model.moveInKeywordOptions(forward: $0) },
                onReturn: {
                    model.takeKeywordText()
                    model.keywordField.show(model.keywordEntry.text)
                },
                onDelete: { model.removeHighlightedKeyword() },
                onEscape: { escape() },
                // The next time, other photos can be selected.
                onLeave: { model.keywordEntry.highlightedKeyword = nil },
                onTurnedOff: { model.leaveKeywordFieldThatIsOff() }
            )
            // Return is about the text then.
            .scrollsIntoView(model.keywordEntry.highlighted == nil && model.keywordQuestions?.highlighted == nil)
            if isOff {
                // What was typed stays, but nothing is offered for it.
                Text(KeywordText.cantGetKeywords)
                    .font(.role(.explanation))
            } else {
                answers
            }
        }
        .lineLimit(nil)
        // Otherwise the list can make a long question too low, and cut off the end of a place.
        .fixedSize(horizontal: false, vertical: true)
    }

    /// What the text can't be, what has to be asked about it, or what is offered for it.
    @ViewBuilder
    private var answers: some View {
        if let problem = model.keywordEntry.problem {
            KeywordProblem(text: problem)
        }
        if let questions = model.keywordQuestions {
            KeywordQuestionList(questions: questions) {
                let isChoosing = isChoosing
                model.pickKeyword($0, for: $1)
                if !isChoosing || model.keywordQuestions != nil {
                    model.keywordField.takeKeyboard()
                }
            } onCancel: {
                model.cancelKeywordQuestions()
                model.keywordField.takeKeyboard()
            }
            .keywordArea()
        } else if let suggestions = model.keywordSuggestions,
                  !suggestions.isEmpty || model.goneSuggestionText != nil {
            VStack(alignment: .leading, spacing: 6) {
                if !suggestions.new.isEmpty {
                    NewKeywords(options: suggestions.new)
                }
                // Otherwise the user would wonder why it isn't offered.
                if let text = model.goneSuggestionText {
                    KeywordPlaceText(text)
                        .font(.role(.explanation))
                } else if !suggestions.present.isEmpty {
                    KeywordPlaceText(KeywordText.alreadyThere(
                        suggestions.present.map(\.path), on: model.keywordPhotoCount) + ".")
                        .font(.role(.explanation))
                }
                if !suggestions.options.isEmpty {
                    KeywordOptionList(
                        model: model, options: suggestions.options, highlighted: model.keywordEntry.highlighted
                    ) {
                        let isChoosing = isChoosing
                        model.addKeywordText(taking: $0, for: $1)
                        if !isChoosing {
                            model.keywordField.takeKeyboard()
                        }
                    }
                }
                if suggestions.hiddenCount > 0 {
                    Text(KeywordText.hidden(suggestions.hiddenCount))
                        .font(.role(.explanation))
                        .monospacedDigit()
                }
            }
            .keywordArea()
        }
    }

    /// Goes back one step: from the question to the text, and from there to the photos.
    private func escape() {
        if model.keywordQuestions != nil {
            model.cancelKeywordQuestions()
        } else {
            model.keywordEntry.showsSuggestions = false
            model.keywordEntry.stopChoosing()
            model.panels?.focusPhotos()
        }
    }
}

/// What is wrong with a text, below its field.
struct KeywordProblem: View {
    let text: String

    var body: some View {
        // Not a `Label`, whose symbol is too pale in the list of a sidebar.
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.triangle")
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(nil)
        }
        .font(.role(.explanation))
    }
}

/// A text with places of keywords, such as `Italy > Rome`. If it needs several lines, none of
/// them begins with the sign between two names.
struct KeywordPlaceText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    /// Puts a space before each sign at which macOS never breaks a line.
    static func keepingSigns(_ text: String) -> String {
        text.replacing(" > ", with: "\u{A0}> ")
    }

    var body: some View {
        Text(Self.keepingSigns(text))
            .accessibilityLabel(text)
    }
}

/// Keywords for the selected photos, to choose with the mouse or with the arrow keys of the field above.
private struct KeywordOptionList: View {
    let model: AppModel
    let options: [KeywordOption]
    /// The one that Return takes.
    let highlighted: KeywordOption?
    let onChoose: (KeywordOption, PhotosMeant) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(options) { option in
                let isHighlighted = option == highlighted
                PhotoButton(model: model) {
                    onChoose(option, $0)
                } label: {
                    KeywordChoiceLabel(path: option.path, isNew: option.isNew, takesReturn: isHighlighted)
                }
                .keywordChoice(isHighlighted: isHighlighted, spoken: KeywordText.spoken(option))
            }
        }
    }
}

/// One keyword to choose for something else than the selected photos.
struct KeywordChoiceButton: View {
    let path: String
    let isHighlighted: Bool
    /// Whether Return chooses it.
    let takesReturn: Bool
    let spoken: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            KeywordChoiceLabel(path: path, isNew: false, takesReturn: takesReturn)
        }
        .keywordChoice(isHighlighted: isHighlighted, spoken: spoken)
    }
}

private struct KeywordChoiceLabel: View {
    let path: String
    let isNew: Bool
    let takesReturn: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if isNew {
                NewKeywordMark()
            }
            KeywordPlaceText(path)
            Spacer(minLength: 0)
            if takesReturn {
                // Not only the color shows which one it is.
                Image(systemName: "return")
            }
        }
    }
}

/// The look of a row that adds a keyword or answers a question. It gets darker or lighter
/// under the pointer, so that it shows that it can be clicked.
private struct KeywordChoiceStyle: ButtonStyle {
    let isHighlighted: Bool
    /// Whether it has a shape of its own all the time, as an answer has.
    var hasShape = false

    func makeBody(configuration: Configuration) -> some View {
        Row(style: self, configuration: configuration)
    }

    /// A style is shared by its buttons. Only a view can remember something for each of them.
    private struct Row: View {
        let style: KeywordChoiceStyle
        let configuration: Configuration
        @State private var isUnderPointer = false

        var body: some View {
            configuration.label
                .keywordRow(isHighlighted: style.isHighlighted, fill: fill)
                .onHover { isUnderPointer = $0 }
        }

        private var fill: Color {
            if configuration.isPressed || isUnderPointer {
                Color(nsColor: .systemFill)
            } else {
                style.hasShape ? Color(nsColor: .secondarySystemFill) : .clear
            }
        }
    }
}

extension View {
    fileprivate func keywordChoice(isHighlighted: Bool, spoken: String) -> some View {
        buttonStyle(KeywordChoiceStyle(isHighlighted: isHighlighted))
            .scrollsIntoView(isHighlighted)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }

    /// The look of a row that the arrow keys can choose. Its text begins at the left edge of the
    /// panel's texts, and its background a little before that.
    ///
    /// - Parameter fill: The background while it isn't highlighted.
    func keywordRow(isHighlighted: Bool, verticalPadding: CGFloat = 3, fill: Color = .clear) -> some View {
        padding(.horizontal, 6)
            .padding(.vertical, verticalPadding)
            .foregroundStyle(isHighlighted ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
            .background(
                isHighlighted ? Color(nsColor: .selectedContentBackgroundColor) : fill,
                in: .rect(cornerRadius: 4)
            )
            .contentShape(.rect)
            .padding(.horizontal, -6)
    }

    /// The area for what the field offers and asks, one tone apart from the panel. It keeps
    /// that apart from the keywords of the photos below it. The texts in it begin at the same
    /// edge as the others, and the rows have 4 points around their backgrounds.
    fileprivate func keywordArea() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .background(Color(nsColor: .tertiarySystemFill), in: .rect(cornerRadius: 8))
            .padding(.horizontal, -10)
    }
}

/// Stands before a keyword that doesn't exist yet.
struct NewKeywordMark: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "plus")
            Text("New:")
        }
        .fixedSize()
    }
}

/// What Return would create.
private struct NewKeywords: View {
    let options: [KeywordOption]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(options) { option in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    NewKeywordMark()
                    KeywordPlaceText(option.path)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(KeywordText.spoken(option))
            }
        }
    }
}

/// What the user has to answer about the names in the text, with the answers to pick from.
private struct KeywordQuestionList: View {
    let questions: KeywordQuestions
    let onPick: (KeywordQuestions.Option, KeywordQuestion.ID) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(questions.questions) { question in
                VStack(alignment: .leading, spacing: 6) {
                    KeywordPlaceText(question.text)
                        .font(.role(.explanation))
                    if let picked = question.picked {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Image(systemName: "checkmark")
                            KeywordAnswerView(option: picked)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Picked \(KeywordText.spoken(picked))")
                    } else {
                        answers(to: question)
                    }
                }
            }
            Button("Cancel", action: onCancel)
                .controlSize(.small)
                .accessibilityLabel("Cancel Picking Keywords")
        }
    }

    private func answers(to question: KeywordQuestions.Question) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(question.options) { option in
                let isHighlighted = question.id == questions.current?.id && option == questions.highlighted
                Button {
                    onPick(option, question.id)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        KeywordAnswerView(option: option)
                        Spacer(minLength: 0)
                        if isHighlighted {
                            // Not only the color shows which one it is.
                            Image(systemName: "return")
                        }
                    }
                }
                .buttonStyle(KeywordChoiceStyle(isHighlighted: isHighlighted, hasShape: true))
                .scrollsIntoView(isHighlighted)
                .accessibilityLabel(KeywordText.spoken(option))
                .accessibilityAddTraits(isHighlighted ? .isSelected : [])
            }
            if question.hiddenCount > 0 {
                Text(KeywordText.notOffered(question.hiddenCount))
                    .font(.role(.explanation))
                    .monospacedDigit()
            }
        }
    }
}

/// One answer to a question about a keyword.
private struct KeywordAnswerView: View {
    let option: KeywordQuestions.Option

    var body: some View {
        if let target = option.target {
            VStack(alignment: .leading, spacing: 1) {
                KeywordPlaceText("Move \(option.keyword.path) into \(KeywordText.newKeyword(target))\(target.path)")
                Text(KeywordText.comesAlong(option.size))
                    .font(.role(.explanation))
                    .monospacedDigit()
            }
            // Wraps, so that long names can be read.
            .lineLimit(nil)
        } else if case .create = option.answer {
            KeywordPlaceText("\(KeywordText.createAnother(option)): \(option.keyword.path)")
                .lineLimit(nil)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if option.keyword.isNew {
                    NewKeywordMark()
                }
                KeywordPlaceText(option.keyword.path)
            }
        }
    }
}

/// The menu bar's items for keywords, as a view so that tests can make a menu of it.
struct KeywordMenuItems: View {
    let model: AppModel

    var body: some View {
        items.disabled(model.isWindowClosed)
    }

    @ViewBuilder
    private var items: some View {
        Button(KeywordText.addTitle(for: 1)) {
            SelectionMenuItems.unlessElsewhere(than: model.panels?.window) { model.goToKeywordField() }
        }
        .keyboardShortcut("k", modifiers: .command)
        .disabled(!model.hasLibrary)
        KeywordsOfActivePhotoItem(model: model, photos: model.photosInMenuBar)
        ChosenKeywordMenuItems(model: model)
        Divider()
        KeywordListMenuItems(model: model)
        RecentKeywordMenuItems(model: model)
    }
}

/// What can be done with the Keyword List, and with the keyword that is highlighted there.
private struct KeywordListMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("Go to Keyword List") {
            SelectionMenuItems.unlessElsewhere(than: model.panels?.window) { model.goToKeywordList() }
        }
        .keyboardShortcut("k", modifiers: [.shift, .command])
        .disabled(!model.hasLibrary)
        let row = model.keywordList.highlightedRow
        let name = row.flatMap { KeywordText.titleName(of: $0.keywordID, in: model.keywordList.tree) }
        Button(name.map(KeywordText.rename) ?? "Rename Keyword…") {
            // Not the one that the item names. An arrow key pressed right before can have
            // gone on from it.
            if let row = model.keywordList.highlightedRow {
                model.startRenamingKeyword(row.keywordID)
            }
        }
        .disabled(row == nil)
        Button(name.map(KeywordText.moveTitle) ?? "Move Keyword…") {
            if let row = model.keywordList.highlightedRow {
                model.startMovingKeyword(row.keywordID)
            }
        }
        .disabled(row == nil)
        Button(name.map(KeywordText.delete) ?? "Delete Keyword…") {
            deleteHighlighted()
        }
        // While it is gray, ⌘⌫ belongs to the text fields.
        .keyboardShortcut(row == nil ? nil : KeyboardShortcut(.delete, modifiers: .command))
        .disabled(row == nil)
        OutlineClosingItems { model.closingKeywords() }
    }

    /// SwiftUI brings an item of the menu bar up to date only when macOS asks for it, such as
    /// when the menu opens. Until then, it can have its key although nothing is highlighted
    /// anymore. So the key goes on to the text then, and also from another window. The other way
    /// around, `KeywordTextField` knows ⌘⌫ itself.
    private func deleteHighlighted() {
        let id = model.keywordList.highlighted
        // Without ⌘, it is the Return key that chose the item in the open menu.
        if let event = NSApp.currentEvent, event.type == .keyDown, event.modifierFlags.contains(.command),
           id == nil || event.window !== model.panels?.window {
            SelectionMenuItems.handOn(event)
        } else if let id {
            // As above, not the one that the item names.
            model.askToDeleteKeyword(id)
        }
    }
}

extension View {
    /// Asks before a keyword is taken away from many photos.
    func confirmsKeywords(model: AppModel) -> some View {
        confirmationDialog(
            model.keywordsToConfirm?.title ?? "",
            isPresented: Binding(
                get: { model.keywordsToConfirm != nil },
                set: { if !$0 { model.keywordsToConfirm = nil } }
            ),
            presenting: model.keywordsToConfirm
        ) { keywords in
            Button(keywords.button) {
                model.confirmKeywords(keywords)
            }
        } message: { keywords in
            Text(keywords.message)
        }
    }

    /// Asks before a keyword is deleted.
    func confirmsKeywordDeletion(model: AppModel) -> some View {
        confirmationDialog(
            model.keywordList.deletion?.title ?? "",
            isPresented: Binding(
                get: { model.keywordList.deletion != nil },
                set: { if !$0 { model.keywordList.deletion = nil } }
            ),
            presenting: model.keywordList.deletion
        ) { deletion in
            Button(deletion.button, role: .destructive) {
                model.deleteKeyword(deletion)
            }
        } message: { deletion in
            Text(deletion.message)
        }
    }
}

#if DEBUG
#Preview("Suggestions") {
    let model = PreviewFixtures.makeModel()
    model.showsRightPanel = true
    model.keywordTree = try? model.environment?.photoKeywords.all()
    model.keywordEntry.text = "Lisbon, m"
    _ = model.moveInKeywordOptions(forward: true)
    return RightPanel(model: model)
        .frame(width: 240, height: 400)
}

#Preview("A question") {
    let model = PreviewFixtures.makeModel()
    model.keywordEntry.text = "Travel > Rome, Travel > Family"
    model.addKeywordText(for: model.photosNow)
    return RightPanel(model: model)
        .frame(width: 240, height: 500)
}

#Preview("A problem") {
    let model = PreviewFixtures.makeModel()
    model.keywordEntry.text = "Italy >"
    model.addKeywordText(for: model.photosNow)
    return RightPanel(model: model)
        .frame(width: 240, height: 400)
}
#endif
