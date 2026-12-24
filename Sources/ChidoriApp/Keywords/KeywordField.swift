import SwiftUI
import ChidoriDomain

/// The field for adding keywords, with what it offers and asks below it.
struct KeywordField: View {
    let model: AppModel

    private var isChoosing: Bool { model.keywordEntry.isChoosing }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isChoosing {
                // The field looks the same, but Return does something else.
                Text(KeywordText.chooseHelp)
                    .font(.callout)
            }
            KeywordTextField(
                text: model.keywordEntry.text,
                label: isChoosing ? KeywordText.chooseFieldName : KeywordText.fieldName,
                help: isChoosing ? KeywordText.chooseHelp : KeywordText.fieldHelp,
                focus: model.keywordField,
                onChange: { model.typeKeywords($0) },
                onMove: { model.moveInKeywordOptions(forward: $0) },
                onReturn: {
                    model.takeKeywordText()
                    model.keywordField.show(model.keywordEntry.text)
                },
                onDelete: { model.removeHighlightedKeyword() },
                onEscape: { escape() },
                // The next time, other photos can be selected.
                onLeave: { model.keywordEntry.highlightedKeyword = nil }
            )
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
            } else if let suggestions = model.keywordSuggestions {
                if !suggestions.new.isEmpty {
                    NewKeywords(options: suggestions.new)
                }
                KeywordOptionList(options: suggestions.options, highlighted: model.keywordEntry.highlighted) {
                    let isChoosing = isChoosing
                    model.addKeywordText(taking: $0)
                    if !isChoosing {
                        model.keywordField.takeKeyboard()
                    }
                }
                if suggestions.hiddenCount > 0 {
                    Text(KeywordText.hidden(suggestions.hiddenCount))
                        .font(.callout)
                        .monospacedDigit()
                }
            }
        }
        .lineLimit(nil)
        // Otherwise the list can make a long question too low, and cut off the end of a place.
        .fixedSize(horizontal: false, vertical: true)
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
        .font(.callout)
    }
}

/// The name of a keyword after those it is in, as in `Italy > Rome`. Its own name stands
/// out by its weight.
struct KeywordPathView: View {
    let names: [String]

    /// The name as a part of a longer text.
    static func text(_ names: [String]) -> Text {
        let parents = names.dropLast().map { "\($0) > " }.joined()
        return Text("\(Text(verbatim: parents))\(Text(verbatim: names.last ?? "").fontWeight(.semibold))")
    }

    var body: some View {
        Self.text(names)
            // Wraps, so that a deep path can be read. A sidebar's list would allow one line.
            .lineLimit(nil)
    }
}

/// Keywords to choose from, with the mouse or with the arrow keys of a field above.
struct KeywordOptionList: View {
    let options: [KeywordOption]
    /// The one that Return takes.
    let highlighted: KeywordOption?
    let onChoose: (KeywordOption) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(options) { option in
                Button {
                    onChoose(option)
                } label: {
                    row(option, isHighlighted: option == highlighted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(KeywordText.spoken(option))
                .accessibilityAddTraits(option == highlighted ? .isSelected : [])
            }
        }
    }

    private func row(_ option: KeywordOption, isHighlighted: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if option.isNew {
                NewKeywordMark()
            }
            KeywordPathView(names: option.names)
            Spacer(minLength: 0)
            if isHighlighted {
                // Not only the color shows which one it is.
                Image(systemName: "return")
            }
        }
        .keywordRow(isHighlighted: isHighlighted)
    }
}

extension View {
    /// The look of a row that the arrow keys can choose.
    func keywordRow(isHighlighted: Bool, verticalPadding: CGFloat = 3) -> some View {
        padding(.horizontal, 6)
            .padding(.vertical, verticalPadding)
            .foregroundStyle(isHighlighted ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
            .background(
                isHighlighted ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
                in: .rect(cornerRadius: 4)
            )
            .contentShape(.rect)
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
                    KeywordPathView(names: option.names)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(KeywordText.spoken(option))
            }
        }
        .padding(.horizontal, 6)
    }
}

/// What the user has to answer about the names in the text, with the answers to pick from.
private struct KeywordQuestionList: View {
    let questions: KeywordQuestions
    let onPick: (KeywordQuestions.Option, KeywordQuestion.ID) -> Void
    let onCancel: () -> Void

    var body: some View {
        ForEach(questions.questions) { question in
            VStack(alignment: .leading, spacing: 3) {
                Text(question.text)
                    .font(.callout)
                if let picked = question.picked {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "checkmark")
                        KeywordAnswerView(option: picked)
                    }
                    .padding(.horizontal, 6)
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

    private func answers(to question: KeywordQuestions.Question) -> some View {
        VStack(alignment: .leading, spacing: 0) {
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
                    .keywordRow(isHighlighted: isHighlighted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(KeywordText.spoken(option))
                .accessibilityAddTraits(isHighlighted ? .isSelected : [])
            }
            if question.hiddenCount > 0 {
                Text(KeywordText.notOffered(question.hiddenCount))
                    .font(.callout)
                    .monospacedDigit()
                    .padding(.top, 3)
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
                Text("Move \(path(option.keyword)) into \(KeywordText.newKeyword(target))\(path(target))")
                Text(KeywordText.comesAlong(option.size))
                    .font(.callout)
                    .monospacedDigit()
            }
            // Wraps, so that long names can be read.
            .lineLimit(nil)
        } else if case .create = option.answer {
            Text("\(KeywordText.createAnother(option)): \(path(option.keyword))")
                .lineLimit(nil)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if option.keyword.isNew {
                    NewKeywordMark()
                }
                KeywordPathView(names: option.keyword.names)
            }
        }
    }

    private func path(_ keyword: KeywordOption) -> Text { KeywordPathView.text(keyword.names) }
}

/// The menu bar's items for keywords, as a view so that tests can make a menu of it.
struct KeywordMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("Add Keywords…") {
            SelectionMenuItems.unlessElsewhere(than: model.panels?.window) { model.goToKeywordField() }
        }
        .keyboardShortcut("k", modifiers: .command)
        .disabled(!model.hasLibrary)
        KeywordListMenuItems(model: model)
        ChosenKeywordMenuItems(model: model)
        RecentKeywordMenuItems(model: model)
    }
}

/// Lightroom Classic's key for editing keywords goes to the Keyword List, and renames the
/// keyword that the arrow keys chose there. One item, because an item shows its key.
private struct KeywordListMenuItems: View {
    let model: AppModel

    var body: some View {
        let row = model.keywordList.highlightedRow
        Button(row.map { "Rename “\($0.name)”…" } ?? "Go to Keyword List") {
            SelectionMenuItems.unlessElsewhere(than: model.panels?.window) {
                // Not the one that the item names. An arrow key pressed right before can have
                // gone on from it.
                if let row = model.keywordList.highlightedRow {
                    model.startRenamingKeyword(row.keywordID)
                } else {
                    model.goToKeywordList()
                }
            }
        }
        .keyboardShortcut("k", modifiers: [.shift, .command])
        .disabled(!model.hasLibrary)
        if let row {
            // Not there otherwise. A menu takes the key of a disabled item too, and ⌘⌫ deletes
            // text in other fields.
            Button("Delete “\(row.name)”…") {
                SelectionMenuItems.unlessElsewhere(than: model.panels?.window) {
                    // As above, not the one that the item names.
                    model.keywordList.highlighted.map(model.askToDeleteKeyword)
                }
            }
            .keyboardShortcut(.delete, modifiers: .command)
        }
    }
}

extension View {
    /// Asks before keywords go to many photos.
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
    model.addKeywordText()
    return RightPanel(model: model)
        .frame(width: 240, height: 500)
}

#Preview("A problem") {
    let model = PreviewFixtures.makeModel()
    model.keywordEntry.text = "Italy >"
    model.addKeywordText()
    return RightPanel(model: model)
        .frame(width: 240, height: 400)
}
#endif
