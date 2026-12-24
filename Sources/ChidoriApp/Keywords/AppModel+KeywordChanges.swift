import Foundation
import ChidoriDomain
import ChidoriServices

/// Why keywords couldn't be changed.
///
/// A message stays while later changes are made. So it says nothing about keywords in
/// general, only about its own.
enum KeywordActionError: Error, Equatable, Sendable {
    case nothingSelected
    case itemMoved
    /// The same for one or more of several photos.
    case itemsMoved
    /// So many are selected.
    case tooManyItems(Int)
    case keywordNotFound
    /// These names exist in several places, but chidori couldn't ask about them, or the
    /// question ended without an answer. The user went on, or a refresh deselected a photo.
    case notPicked([String])
    /// These need a question of their own, but another one was still open.
    case questionWasOpen([String])
    /// chidori asks before changing so many photos, but others are selected by now.
    case selectionChanged
    /// With a filter, one change locks the next (`canChangePhotos`).
    case stillChanging
    /// ⇧K was pressed, but no keyword is chosen for it.
    case noChosenKeyword
    case failed
    /// These texts weren't added and these keywords not removed, the last one for this
    /// reason. A text is named even if it is in the field again, because the next letter
    /// can replace it there.
    indirect case notChanged(added: [String], removed: [String], KeywordActionError)

    var userMessage: String {
        switch self {
        case .nothingSelected:
            KeywordText.selectFirst
        case .itemMoved:
            "That photo or video has moved or changed. Check it and try again."
        case .itemsMoved:
            "Some of the photos and videos have moved or changed. Check the selection and try again."
        case .tooManyItems(let count):
            "\(count.formatted()) photos and videos are selected, but chidori changes the keywords of at most \(AppModel.labelLimit.formatted()) at once. None were changed. Select fewer."
        case .keywordNotFound:
            "That keyword no longer exists."
        case .notPicked(let names):
            names.count == 1
                ? "\(KeywordText.quoted(names)) exists in several places, and none was picked. Add it again."
                : "\(KeywordText.quoted(names)) exist in several places, and not all were picked. Add them again."
        case .questionWasOpen(let names):
            "The question before was still open, so nothing happened with \(KeywordText.list(names)). Do it again."
        case .selectionChanged:
            "The selection changed before you confirmed. Check it and try again."
        case .stillChanging:
            "chidori was still looking for the photos that fit the filter. Try again."
        case .noChosenKeyword:
            "No keyword is chosen for Shift-K. Choose one with Option-Shift-Command-K."
        case .failed:
            "The catalog couldn't be read or changed. Try again."
        case .notChanged(let added, let removed, let reason):
            [(added, "added"), (removed, "removed")].filter { !$0.0.isEmpty }.map { names, verb in
                "\(KeywordText.quoted(names)) \(names.count == 1 ? "wasn't" : "weren't") \(verb). "
            }.joined() + reason.userMessage
        }
    }
}

/// Something that VoiceOver says about keywords. Its number makes the same text news
/// again.
struct KeywordAnnouncement: Equatable {
    let number: Int
    let text: String
}

/// What the user can do to the keywords of photos.
enum KeywordEdit: Equatable, Sendable {
    case add([KeywordChoice])
    case remove(Int64)
}

/// A change for many photos, which the user is asked about first.
struct KeywordsToConfirm {
    let edit: KeywordEdit
    /// Without the keywords they are in.
    let names: [String]
    let photos: PhotosToKeyword
    /// What the user typed for them.
    let text: KeywordEntry.Typed

    func isSame(as other: KeywordsToConfirm) -> Bool {
        edit == other.edit && photos.itemIDs == other.photos.itemIDs
    }

    var title: String {
        switch edit {
        case .add: "Add \(KeywordText.list(names)) to \(KeywordText.photos(photos.count))?"
        case .remove: "Remove \(KeywordText.list(names)) from \(KeywordText.photos(photos.count))?"
        }
    }

    var button: String {
        switch edit {
        case .add: names.count == 1 ? "Add Keyword" : "Add Keywords"
        case .remove: "Remove Keyword"
        }
    }

    var message: String {
        switch edit {
        case .add: "They keep the keywords they have now."
        case .remove: "Their other keywords stay, and so does the keyword itself."
        }
    }
}

/// Changing the keywords of photos, all through `changeKeywords`.
extension AppModel {
    // MARK: - The field

    /// What the field offers for its text, or nil while it offers nothing.
    var keywordSuggestions: KeywordSuggestions? {
        guard keywordEntry.showsSuggestions, let keywordTree else {
            return nil
        }
        return KeywordSuggestions(for: keywordEntry.text, in: keywordTree)
    }

    /// Takes over what the user typed. VoiceOver says how many suggestions there are, but
    /// not after each letter.
    func typeKeywords(_ text: String) {
        let before = keywordSuggestions.map(KeywordText.count)
        keywordEntry.text = text
        if let count = keywordSuggestions.map(KeywordText.count), count != before {
            announceKeywords(count)
        }
    }

    /// The names to pick a keyword for.
    var keywordQuestions: KeywordQuestions? { keywordEntry.questions }

    /// Ends the questions once other photos are selected, because they are about photos
    /// that the user no longer means. The text stays. The keyword that the arrow keys chose
    /// was one of those photos, too.
    func endKeywordQuestionsForOtherPhotos() {
        if let highlighted = keywordEntry.highlightedKeyword, highlighted.itemIDs != itemsForKeywords {
            keywordEntry.highlightedKeyword = nil
        }
        if let questions = keywordEntry.questions, let photos = questions.photos, photos.itemIDs != itemsForKeywords {
            keywordEntry.questions = nil
            keywordEntry.highlighted = nil
            sayNotChanged(added: questions.text.text, .notPicked(questions.names))
        }
    }

    /// The options that the arrow keys go through.
    private var keywordOptions: [KeywordOption] {
        keywordQuestions.map { $0.current?.options ?? [] } ?? keywordSuggestions?.options ?? []
    }

    /// Goes to the next or the previous option. Before the first one is the text as
    /// typed. Without a text, it goes through the keywords of the selection.
    ///
    /// - Returns: Whether there are any.
    func moveInKeywordOptions(forward: Bool) -> Bool {
        let options = keywordOptions
        guard !options.isEmpty else {
            return moveInSelectedKeywords(forward: forward)
        }
        let current = keywordEntry.highlighted.flatMap { options.firstIndex(of: $0) } ?? -1
        let index = min(current + (forward ? 1 : -1), options.count - 1)
        guard index >= 0 else {
            keywordEntry.highlighted = nil
            return true
        }
        keywordEntry.highlighted = options[index]
        // The keyboard stays in the field, so VoiceOver doesn't notice.
        announceKeywords("\(KeywordText.spoken(options[index])), \(index + 1) of \(options.count)")
        return true
    }

    /// What Return does: picks the option that the arrow keys chose, or adds the text.
    func takeKeywordText() {
        let option = keywordEntry.highlighted
        if let question = keywordQuestions?.current {
            option.map { pickKeyword($0, for: question.id) }
        } else if let entry = highlightedKeyword {
            if keywordEntry.isChoosing {
                chooseKeyword([.existing(entry.id)])
            } else if entry.count < itemsForKeywords.count {
                changeSelectedKeyword(.add([.existing(entry.id)]))
            }
        } else {
            addKeywordText(taking: option)
        }
    }

    /// Answers one of the questions, and adds the keywords once all are answered.
    func pickKeyword(_ option: KeywordOption, for questionID: Int) {
        guard var questions = keywordQuestions, questions.photos == nil || canChangePhotos else {
            return
        }
        questions.pick(option, for: questionID)
        keywordEntry.questions = questions
        keywordEntry.highlighted = nil
        if let choices = questions.choices {
            let (photos, text) = (questions.photos, questions.text)
            guard let photos else {
                keywordEntry.questions = nil
                chooseKeyword(choices)
                return
            }
            keywordEntry.empty()
            afterEarlierChanges { await $0.confirmOrChange(.add(choices), of: photos, text: text) }
        } else if let next = questions.current {
            announceKeywords(KeywordText.question(next.typed))
        }
    }

    /// Adds what is in the field to the photos that are selected now, or chooses it for ⇧K,
    /// and empties the field, so that the user can type on at once.
    ///
    /// - Parameter option: Stands for the last part of the text, if the user chose it.
    ///   Until the text changes, it also does the next time.
    func addKeywordText(taking option: KeywordOption? = nil) {
        let option = option ?? keywordEntry.taken
        let typed = option == nil ? keywordEntry.text : KeywordPath.splittingLastPart(of: keywordEntry.text).before
        do {
            guard try !KeywordPath.list(in: typed).isEmpty || option != nil else {
                return
            }
        } catch {
            keywordEntry.problem = KeywordText.problem(error as? KeywordTextError)
            announceKeywords(keywordEntry.problem)
            return
        }
        guard keywordEntry.isChoosing || canChangePhotos else {
            // The selected photo may be about to disappear, and the user may mean the next
            // one. The text stays, but what is typed next replaces it.
            sayNotChanged(added: keywordEntry.text, .stillChanging)
            keywordField.selectText()
            return
        }
        let photos = keywordEntry.isChoosing ? nil : takePhotosToKeyword()
        guard photos != nil || keywordEntry.isChoosing else {
            return
        }
        if let option {
            keywordEntry.take(option, after: typed)
        }
        let text = keywordEntry.empty()
        // A name can mean what the change before creates.
        afterEarlierChanges {
            await $0.findAndAdd(typed, option, to: photos, text: text)
        }
    }

    /// The photos that the user means now, or nil after saying why there are none, or that
    /// one change still locks the next. A key has no other sign that it did nothing.
    func takePhotosToKeyword() -> PhotosToKeyword? {
        guard canChangePhotos else {
            setKeywordError(.stillChanging)
            return nil
        }
        // About something the user did before. Not when a change succeeds, because that can
        // be another one than the message is about.
        keywordError = nil
        let count = itemsForKeywords.count
        guard count > 0 else {
            guard showsKeywording else {
                setKeywordError(.nothingSelected)
                return nil
            }
            keywordEntry.problem = KeywordText.selectFirst
            announceKeywords(KeywordText.selectFirst)
            return nil
        }
        guard count <= Self.labelLimit else {
            setKeywordError(.tooManyItems(count))
            return nil
        }
        return photosToKeyword
    }

    private func findAndAdd(
        _ typed: String, _ option: KeywordOption?, to photos: PhotosToKeyword?, text: KeywordEntry.Typed
    ) async {
        guard let keywords = environment?.photoKeywords else {
            return
        }
        let found = try? await Task.detached(priority: .userInitiated) {
            (tree: try keywords.all(), matches: try keywords.matches(typed: typed))
        }.value
        guard let found else {
            if let photos {
                failToAdd(text, to: photos, .failed)
            } else {
                _ = keywordEntry.putBack(text, isForChoosing: true)
                setKeywordError(.failed)
            }
            return
        }
        keywordTree = found.tree
        let matches = found.matches + (option.map { [.one($0.choice)] } ?? [])
        if let questions = KeywordQuestions(matches, text: text, photos: photos, tree: found.tree) {
            if photos != nil {
                noteThatNothingChanged()
            }
            guard keywordEntry.isChoosing == (photos == nil),
                  photos.map({ $0.itemIDs == itemsForKeywords }) ?? true, let first = questions.current,
                  keywordEntry.putBack(text, isForChoosing: photos == nil) else {
                if photos != nil {
                    sayNotChanged(added: text.text, .notPicked(questions.names))
                }
                return
            }
            keywordEntry.questions = questions
            announceKeywords(KeywordText.question(first.typed))
            return
        }
        let choices = matches.compactMap { if case .one(let choice) = $0 { choice } else { nil } }
        if let photos {
            await confirmOrChange(.add(choices), of: photos, text: text)
        } else {
            chooseKeyword(choices, text: text)
        }
    }

    // MARK: - The keywords of the selection

    /// Takes a keyword away from the photos that are selected now, or gives it to all of
    /// them if only some have it.
    func changeSelectedKeyword(_ edit: KeywordEdit) {
        if let photos = takePhotosToKeyword() {
            afterEarlierChanges { await $0.confirmOrChange(edit, of: photos) }
        }
    }

    /// The keyword of the selection that the arrow keys chose in the empty field.
    var highlightedKeyword: SelectionKeywords.Entry? {
        // Typing clears it, and so does selecting other photos.
        keywordEntry.highlightedKeyword.flatMap { chosen in shownKeywords?.entries?.first { $0.id == chosen.id } }
    }

    /// With an empty field, the arrow keys go through the keywords of the selection.
    private func moveInSelectedKeywords(forward: Bool) -> Bool {
        guard keywordEntry.text.isEmpty, let entries = shownKeywords?.entries, !entries.isEmpty else {
            return false
        }
        let id = highlightedKeyword?.id
        let index = (entries.firstIndex { $0.id == id } ?? -1) + (forward ? 1 : -1)
        guard index >= 0 else {
            keywordEntry.highlightedKeyword = nil
            return true
        }
        let entry = entries[min(index, entries.count - 1)]
        keywordEntry.highlightedKeyword = (entry.id, itemsForKeywords)
        announceKeywords(KeywordText.spoken(entry, of: itemsForKeywords.count))
        return true
    }

    /// What the delete key does in the empty field.
    ///
    /// - Returns: Whether a keyword was chosen to be removed.
    func removeHighlightedKeyword() -> Bool {
        guard let entry = highlightedKeyword, !keywordEntry.isChoosing else {
            return false
        }
        guard canChangePhotos else {
            // It stays chosen, so that Delete can be pressed again.
            setKeywordError(.stillChanging)
            return false
        }
        // Another press shouldn't remove the next one as well.
        keywordEntry.highlightedKeyword = nil
        changeSelectedKeyword(.remove(entry.id))
        return true
    }

    // MARK: - Changing

    /// Changes the keywords, but asks first if that reaches many photos, as for a label.
    func confirmOrChange(_ edit: KeywordEdit, of photos: PhotosToKeyword, text: KeywordEntry.Typed = .init()) async {
        let names = keywordNames(of: edit)
        let change = KeywordsToConfirm(edit: edit, names: names, photos: photos, text: text)
        if asksBeforeChanging(photos.count, hasUnseen: photos.hasUnseen) {
            guard photos.itemIDs == selection.itemIDs else {
                failToMake(change, .selectionChanged)
                return
            }
            if let open = keywordsToConfirm {
                // Pressing Return twice asks the same twice.
                if !open.isSame(as: change) {
                    failToMake(change, .questionWasOpen(names))
                }
            } else {
                noteThatNothingChanged()
                // It stays there if the user cancels.
                putBack(text, for: photos)
                keywordsToConfirm = change
            }
        } else {
            await make(change)
        }
    }

    /// Makes the change that the user was asked about, to the photos that the question
    /// was about. As for a label, only if they are still the selected ones, but Loupe view
    /// may be open by now.
    func confirmKeywords(_ confirmed: KeywordsToConfirm) {
        guard confirmed.photos.itemIDs == selection.itemIDs else {
            failToMake(confirmed, .selectionChanged)
            return
        }
        guard canChangePhotos else {
            failToMake(confirmed, .stillChanging)
            return
        }
        keywordEntry.remove(confirmed.text)
        afterEarlierChanges { await $0.make(confirmed) }
    }

    private func make(_ confirmed: KeywordsToConfirm) async {
        let change: KeywordChange
        switch await changeKeywords(of: confirmed.photos, confirmed.edit) {
        case .success(let made): change = made
        case .failure(let error):
            failToMake(confirmed, error)
            return
        }
        if let tree = keywordTree, !change.newKeywords.isEmpty {
            // Known at once, also while the panel is hidden.
            keywordTree = (try? KeywordTree(tree.keywords + change.newKeywords)) ?? tree
        }
        if case .add(let choices) = confirmed.edit {
            noteUse(of: choices)
            if let chosen = chosenKeywordSetting, choices.contains(chosen.choice),
               let id = keywordTree?.id(of: chosen.choice) {
                // It exists now, and keeps its ID if it is renamed.
                chosenKeywordSetting?.id = id
            }
        }
        let text = KeywordText.changed(confirmed.names, change: change, of: confirmed.photos.count)
        announceKeywords(text)
        if !showsKeywording {
            keywordNotice = "\(text)."
        }
        if change.kind == .added, !change.photos.isEmpty, let indexer = environment?.indexer {
            // Only with a fingerprint do keywords follow a photo that moves. A task of
            // its own, so that the next change doesn't wait for the indexer.
            Task { await indexer.readFingerprints(ofItems: change.photos.map(\.itemID)) }
        }
        await filterAfterChange(.keywords)
    }

    /// Changes the keywords of these photos, or of none. Every change of keywords goes
    /// through here.
    ///
    /// If one of the photos isn't as the user saw it, nothing is written. The window then
    /// shows the photos as they are now.
    ///
    /// - Returns: What changed, or why nothing did. The caller says that.
    private func changeKeywords(
        of photos: PhotosToKeyword, _ edit: KeywordEdit
    ) async -> Result<KeywordChange, KeywordActionError> {
        guard let environment else {
            return .failure(.failed)
        }
        let items = await photos.items()
        do {
            let changed = try await changePhotos(using: environment) {
                // In here, so that it counts as a change that failed.
                guard items.count == photos.count else {
                    throw CatalogError.mediaItemNotFound(0)
                }
                return switch edit {
                case .add(let choices): try $0.addKeywords(choices, to: items)
                case .remove(let id): try $0.removeKeyword(id, from: items)
                }
            }
            // The panel reads the keywords again.
            keywordRevision += 1
            return .success(changed)
        } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
            await readRefusedItems(photos, known: items, using: environment)
            return .failure(photos.count == 1 ? .itemMoved : .itemsMoved)
        } catch CatalogError.keywordNotFound {
            keywordRevision += 1
            return .failure(.keywordNotFound)
        } catch {
            return .failure(.failed)
        }
    }

    /// Puts a text back into the field if the user hasn't gone on.
    private func putBack(_ text: KeywordEntry.Typed, for photos: PhotosToKeyword) {
        // A refusal can have deselected some.
        if itemsForKeywords.isSubset(of: photos.itemIDs) {
            _ = keywordEntry.putBack(text)
        }
    }

    /// Pressing ⌘Z right after this meant it, and not the change before.
    func noteThatNothingChanged() { failedChangeCount += 1 }

    /// Puts a text back into the field if it can, and says why it wasn't added.
    private func failToAdd(_ text: KeywordEntry.Typed, to photos: PhotosToKeyword, _ error: KeywordActionError) {
        noteThatNothingChanged()
        putBack(text, for: photos)
        sayNotChanged(added: text.text, error)
    }

    /// The same for a change whose keywords are known. Only those from the field have a
    /// text.
    private func failToMake(_ change: KeywordsToConfirm, _ error: KeywordActionError) {
        if !change.text.text.isEmpty {
            failToAdd(change.text, to: change.photos, error)
            return
        }
        noteThatNothingChanged()
        let name = change.names.joined(separator: ", ")
        switch change.edit {
        case .add: sayNotChanged(added: name, error)
        case .remove: sayNotChanged(removed: name, error)
        }
    }

    /// Several changes can fail after each other, and there is only one message. So it
    /// still names what failed before, until the user makes the next change.
    func sayNotChanged(added: String? = nil, removed: String? = nil, _ error: KeywordActionError) {
        var (allAdded, allRemoved): ([String], [String]) = ([], [])
        if case .notChanged(let added, let removed, _) = keywordError {
            (allAdded, allRemoved) = (added, removed)
        }
        // The same one again is named once, as the last.
        if let added {
            allAdded = allAdded.filter { $0 != added } + [added]
        }
        if let removed {
            allRemoved = allRemoved.filter { $0 != removed } + [removed]
        }
        setKeywordError(.notChanged(added: allAdded, removed: allRemoved, error))
    }

    // MARK: - What VoiceOver and the window say

    private func keywordNames(of edit: KeywordEdit) -> [String] {
        guard let keywordTree else {
            return []
        }
        let choices = switch edit {
        case .add(let choices): choices
        case .remove(let id): [KeywordChoice.existing(id)]
        }
        return choices.compactMap { KeywordOption($0, in: keywordTree).names.last }
    }

    func setKeywordError(_ error: KeywordActionError) {
        keywordError = error
        keywordNotice = nil
        announceKeywords(error.userMessage)
    }

    func announceKeywords(_ text: String?) {
        if let text {
            keywordAnnouncement = KeywordAnnouncement(
                number: (keywordAnnouncement?.number ?? 0) + 1, text: text
            )
        }
    }
}
