import SwiftUI
import ChidoriDomain

/// The keyword that the user chose for ⇧K.
struct ChosenKeyword {
    /// What the user chose. Undo can delete a new keyword again after ⇧K created it. Then
    /// this still says which one it was.
    let choice: KeywordChoice
    /// Its ID, once it exists.
    var id: Int64?

    init(_ choice: KeywordChoice) {
        self.choice = choice
        if case .existing(let id) = choice {
            self.id = id
        }
    }

    /// Nil if it is gone and wasn't a new one when it was chosen.
    func option(in tree: KeywordTree) -> KeywordOption? {
        if let id, tree.keyword(id: id) != nil {
            return KeywordOption(.existing(id), in: tree)
        }
        guard case .new(_, let parentID) = choice, parentID.map({ tree.keyword(id: $0) != nil }) ?? true else {
            return nil
        }
        // It can exist again, with another ID.
        return KeywordOption(tree.id(of: choice).map(KeywordChoice.existing) ?? choice, in: tree)
    }
}

/// One keyword that a key adds or removes, as Lightroom Classic's keyword shortcut does.
extension AppModel {
    var chosenKeyword: KeywordOption? {
        keywordTree.flatMap { chosenKeywordSetting?.option(in: $0) }
    }

    /// Asks for the keyword in the field that adds keywords otherwise.
    func startChoosingKeyword() {
        if let questions = keywordEntry.questions, questions.photos != nil {
            sayNotChanged(added: questions.text.text, .notPicked(questions.names))
        }
        keywordEntry.startChoosing()
        showKeywordField()
    }

    /// Ends the question for the keyword. The keyboard goes back to the photos, because
    /// that is where the key works.
    ///
    /// - Parameter text: What goes back into the field if that doesn't work.
    func chooseKeyword(_ choices: [KeywordChoice], text: KeywordEntry.Typed? = nil) {
        // Canceled while the text was looked up.
        guard keywordEntry.isChoosing else {
            return
        }
        guard choices.count == 1, let choice = choices.first else {
            if let text {
                _ = keywordEntry.putBack(text, isForChoosing: true)
            }
            keywordEntry.problem = KeywordText.chooseOne
            announceKeywords(KeywordText.chooseOne)
            return
        }
        chosenKeywordSetting = ChosenKeyword(choice)
        keywordError = nil
        keywordEntry.stopChoosing()
        panels?.focusPhotos()
        announceKeywords(chosenKeyword.map { KeywordText.chosen($0) })
    }

    /// Gives the chosen keyword to the photos that are selected now, or takes it away if
    /// all of them have it.
    func toggleChosenKeyword() {
        guard let chosen = chosenKeywordSetting, chosenKeyword != nil else {
            setKeywordError(.noChosenKeyword)
            return
        }
        toggleKeyword(orSay: .noChosenKeyword) { chosen.option(in: $0)?.choice }
    }

    /// Gives a keyword to the photos that are selected now, or takes it away if all of them
    /// have it.
    ///
    /// - Parameter error: What to say if there is no such keyword anymore.
    /// - Parameter choice: Finds it among all keywords.
    func toggleKeyword(orSay error: KeywordActionError, _ choice: @escaping (KeywordTree) -> KeywordChoice?) {
        guard let photos = takePhotosToKeyword() else {
            return
        }
        // Whether it exists and all have it depends on the changes before.
        afterEarlierChanges { model in
            guard let keywords = model.environment?.photoKeywords else {
                return
            }
            let itemIDs = photos.itemIDs
            let read = try? await Task.detached(priority: .userInitiated) {
                (tree: try keywords.all(), counts: try keywords.counts(ofSelection: itemIDs))
            }.value
            guard let read else {
                model.noteThatNothingChanged()
                model.setKeywordError(.failed)
                return
            }
            model.keywordTree = read.tree
            guard let choice = choice(read.tree) else {
                model.noteThatNothingChanged()
                model.setKeywordError(error)
                return
            }
            if case .existing(let id) = choice, read.counts[id] == photos.count {
                await model.confirmOrChange(.remove(id), of: photos)
            } else {
                await model.confirmOrChange(.add([choice]), of: photos)
            }
        }
    }
}

/// The keyword for ⇧K, and a button to choose it.
struct ChosenKeywordRow: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(KeywordText.chooseFieldName)
                .font(.callout)
                .accessibilityAddTraits(.isHeader)
            if let chosen = model.chosenKeyword {
                Button {
                    model.toggleChosenKeyword()
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if chosen.isNew {
                            NewKeywordMark()
                        }
                        KeywordPathView(names: chosen.names)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("⇧K")
                    }
                    .keywordRow(isHighlighted: false)
                }
                .buttonStyle(.plain)
                .disabled(!model.canChangePhotos)
                .accessibilityLabel("Add or Remove \(chosen.path)")
                .help("Add \(chosen.path), or remove it if all have it (Shift-K)")
            }
            Button("Choose…") { model.startChoosingKeyword() }
                .controlSize(.small)
                .accessibilityLabel("Choose Keyword for Shift-K")
                .help("Choose the keyword that Shift-K adds or removes (Option-Shift-Command-K)")
        }
    }
}

/// The same in the menu bar.
struct ChosenKeywordMenuItems: View {
    let model: AppModel

    var body: some View {
        Button(model.chosenKeyword.map { "Add or Remove “\($0.names.last ?? "")”" } ?? "Add or Remove the Chosen Keyword") {
            SelectionMenuItems.unlessTyping(in: model.panels?.window, isCharacter: true) {
                // Holding the key down would add and remove it in turn.
                if !NSApplication.shared.isKeyHeldDown {
                    model.toggleChosenKeyword()
                }
            }
        }
        .keyboardShortcut("k", modifiers: .shift)
        Button("Choose Keyword for Shift-K…") {
            SelectionMenuItems.unlessElsewhere(than: model.panels?.window) { model.startChoosingKeyword() }
        }
        .keyboardShortcut("k", modifiers: [.option, .shift, .command])
        .disabled(!model.hasLibrary)
    }
}
