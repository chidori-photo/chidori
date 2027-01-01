import SwiftUI
import ChidoriDomain

/// The keyword that the user chose for ⇧K, or one that he added and Repeat adds again.
struct ChosenKeyword {
    /// What the user chose. Undo can delete a new keyword again after it was added. Then
    /// this still says which one it was.
    let choice: KeywordChoice
    /// Its ID, once it exists.
    var id: Int64?
    /// The keywords that had one of its names when it was chosen, so the user knows of them.
    private let known: Set<Int64>

    init(_ choice: KeywordChoice, in tree: KeywordTree? = nil) {
        self.choice = choice
        known = if case .new(let path, _) = choice, let tree {
            Set(path.names.flatMap(tree.keywords(named:)).map(\.id))
        } else {
            []
        }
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

    /// The first name that it would create although another keyword has it since it was chosen,
    /// or nil.
    func nameElsewhere(in tree: KeywordTree) -> KeywordName? {
        guard case .new(let path, var parentID)? = option(in: tree)?.choice else {
            return nil
        }
        // Those that exist by now are used as they are.
        var names = path.names[...]
        while let name = names.first, let next = tree.keywords(named: name).first(where: { $0.parentID == parentID }) {
            parentID = next.id
            names.removeFirst()
        }
        return names.first { tree.keywords(named: $0).contains { !known.contains($0.id) } }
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
            sayNotChanged(added: questions.text.entry.text, .notPicked(questions.names))
        }
        keywordEntry.startChoosing()
        showKeywordField()
    }

    /// Ends the question for the keyword. The keyboard goes back to the photos, because
    /// that is where the key works.
    ///
    /// What was asked about it doesn't have to be compared again, because this changes nothing in
    /// the catalog, and the panel shows which one it is.
    func chooseKeyword(_ questions: KeywordQuestions) {
        // Canceled while the text was looked up.
        guard keywordEntry.isChoosing, case .add(let choices, _) = questions.edit else {
            return
        }
        guard choices.count == 1, let choice = choices.first else {
            // It isn't there anymore, unless there was a question.
            _ = keywordEntry.putBack(questions.text.entry, isForChoosing: true)
            keywordEntry.problem = KeywordText.chooseOne
            announceKeywords(KeywordText.chooseOne)
            return
        }
        chooseKeyword(choice, in: questions.tree)
    }

    /// - Parameter tree: The keywords that the user knew of.
    func chooseKeyword(_ choice: KeywordChoice, in tree: KeywordTree? = nil) {
        chosenKeywordSetting = ChosenKeyword(choice, in: tree)
        keywordError = nil
        keywordEntry.stopChoosing()
        panels?.focusPhotos()
        announceKeywords(chosenKeyword.map { KeywordText.chosen($0) })
    }

    /// Gives the chosen keyword to these photos, or takes it away if all of them have it.
    func toggleChosenKeyword(of photos: PhotosMeant) {
        guard let chosen = chosenKeywordSetting, chosenKeyword != nil else {
            setKeywordError(.noChosenKeyword)
            return
        }
        guard let photos = takePhotosToKeyword(photos, orRefuse: { setKeywordError($0) }) else {
            return
        }
        let asked = lastChange.startAdding()
        // Whether it exists and all have it depends on the changes before.
        afterEarlierChanges { model in
            defer { asked.end() }
            guard let keywords = model.environment?.photoKeywords else {
                return
            }
            let itemIDs = photos.itemIDs
            let revision = model.keywordRevision
            let read: (tree: KeywordTree, counts: KeywordCounts)
            do {
                read = try await Task.detached(priority: .userInitiated) {
                    (tree: try keywords.all(), counts: try keywords.counts(ofSelection: itemIDs))
                }.value
            } catch {
                await model.noteDamage(in: error)
                model.noteThatNothingChanged()
                model.setKeywordError(KeywordActionError(catalogProblem: error))
                return
            }
            model.keepKeywordTree(read.tree, from: revision)
            guard let option = chosen.option(in: read.tree) else {
                model.noteThatNothingChanged()
                model.setKeywordError(.noChosenKeyword)
                return
            }
            guard chosen.nameElsewhere(in: read.tree) == nil else {
                await model.askAboutChosenKeyword(chosen)
                return
            }
            // The same as `SelectionKeywords.total`: only files that can get it count.
            let total = photos.count - read.counts.otherCount
            if case .existing(let id) = option.choice, read.counts.onPhotos[id] == total {
                await model.confirmOrChange(.remove(id), of: photos)
            } else {
                asked.set([chosen])
                await model.confirmOrChange(
                    .add([option.choice]), of: photos, chosen: option.isNew ? chosen : nil, asked: asked,
                    keepsNumbers: true)
            }
        }
    }

    /// Says that ⇧K would create a second keyword with a name, and asks what the user means, in
    /// the field that chooses it. No photo gets one before ⇧K is pressed again.
    func askAboutChosenKeyword(_ chosen: ChosenKeyword) async {
        noteThatNothingChanged()
        await readKeywordTree(force: false)
        guard let tree = keywordTree else {
            return
        }
        let option = KeywordOption(chosen.choice, in: tree)
        let name = option.names.last ?? ""
        let error = KeywordActionError.chosenExistsElsewhere(chosen.nameElsewhere(in: tree)?.text ?? name)
        startChoosingKeyword()
        sayNotChanged(added: name, error)
        // Something else that the user is typing there stays, and nothing is asked.
        await findAndAdd(TypedKeywordText(
            paths: [], chosen: option, entry: .init(text: option.path), photos: nil, asksAboutChosen: true
        ), after: keywordError?.userMessage)
    }
}

/// The keyword for ⇧K, and a button to choose another. Before one is chosen, only the menu
/// offers it, so that this takes no room.
struct ChosenKeywordRow: View {
    let model: AppModel

    var body: some View {
        if let chosen = model.chosenKeyword {
            VStack(alignment: .leading, spacing: 3) {
                Text(KeywordText.chooseFieldName)
                    .font(.role(.explanation))
                    .accessibilityAddTraits(.isHeader)
                PhotoButton(model: model) {
                    model.toggleChosenKeyword(of: $0)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if chosen.isNew {
                            NewKeywordMark()
                        }
                        KeywordPlaceText(chosen.path)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("⇧K")
                    }
                    .keywordRow(isHighlighted: false)
                }
                .buttonStyle(.plain)
                .disabled(!model.enablesAddingKeywords)
                .accessibilityLabel("Add or Remove \(chosen.path)")
                .help(model.cannotGetKeywords
                    ? KeywordText.cantGetKeywords : "Add \(chosen.path), or remove it if all have it (Shift-K)")
                Button("Choose…") { model.startChoosingKeyword() }
                    .controlSize(.small)
                    .accessibilityLabel("Choose Keyword for Shift-K")
                    .help("Choose the keyword that Shift-K adds or removes (Option-Shift-Command-K)")
            }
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
                    model.toggleChosenKeyword(of: model.photosOfMenuItem)
                }
            }
        }
        .keyboardShortcut(model.keyInWindow("k", .shift))
        Button("Choose Keyword for Shift-K…") {
            SelectionMenuItems.unlessElsewhere(than: model.panels?.window) { model.startChoosingKeyword() }
        }
        .keyboardShortcut("k", modifiers: [.option, .shift, .command])
        .disabled(!model.hasLibrary)
    }
}
