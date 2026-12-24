import Foundation
import ChidoriDomain
import ChidoriServices

/// Why keywords couldn't be changed.
///
/// A message stays while later changes are made. So it says nothing about keywords in
/// general, only about its own.
enum KeywordActionError: Error, Equatable, Sendable {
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
    case failed
    /// These texts weren't added, the last one for this reason. They are named even if one
    /// is in the field again, because the next letter can replace it there.
    indirect case notAdded([String], KeywordActionError)

    var userMessage: String {
        switch self {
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
        case .failed:
            "The catalog couldn't be read or changed. Try again."
        case .notAdded(let texts, let reason):
            "\(KeywordText.quoted(texts)) \(texts.count == 1 ? "wasn't" : "weren't") added. \(reason.userMessage)"
        }
    }
}

/// Something that VoiceOver says about keywords. Its number makes the same text news
/// again.
struct KeywordAnnouncement: Equatable {
    let number: Int
    let text: String
}

/// Keywords for many photos, which the user is asked about first.
struct KeywordsToConfirm {
    let choices: [KeywordChoice]
    /// Without the keywords they are in.
    let names: [String]
    let photos: PhotosToKeyword
    /// What the user typed for them.
    let text: KeywordEntry.Typed

    func isSame(as other: KeywordsToConfirm) -> Bool {
        choices == other.choices && photos.itemIDs == other.photos.itemIDs
    }

    var title: String {
        "Add \(KeywordText.list(names)) to \(KeywordText.photos(photos.count))?"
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
    /// that the user no longer means. The text stays.
    func endKeywordQuestionsForOtherPhotos() {
        if let questions = keywordEntry.questions, questions.photos.itemIDs != itemsForKeywords {
            keywordEntry.questions = nil
            keywordEntry.highlighted = nil
            sayNotAdded(questions.text, .notPicked(questions.names))
        }
    }

    /// The options that the arrow keys go through.
    private var keywordOptions: [KeywordOption] {
        keywordQuestions.map { $0.current?.options ?? [] } ?? keywordSuggestions?.options ?? []
    }

    /// Goes to the next or the previous option. Before the first one is the text as
    /// typed.
    ///
    /// - Returns: Whether there are any.
    func moveInKeywordOptions(forward: Bool) -> Bool {
        let options = keywordOptions
        guard !options.isEmpty else {
            return false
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
        } else {
            addKeywordText(taking: option)
        }
    }

    /// Answers one of the questions, and adds the keywords once all are answered.
    func pickKeyword(_ option: KeywordOption, for questionID: Int) {
        guard var questions = keywordQuestions, canChangePhotos else {
            return
        }
        questions.pick(option, for: questionID)
        keywordEntry.questions = questions
        keywordEntry.highlighted = nil
        if let choices = questions.choices {
            let (photos, text) = (questions.photos, questions.text)
            keywordEntry.empty()
            afterEarlierChanges { await $0.confirmOrAdd(choices, to: photos, text: text) }
        } else if let next = questions.current {
            announceKeywords(KeywordText.question(next.typed))
        }
    }

    /// Adds what is in the field to the photos that are selected now, and empties it, so
    /// that the user can type on at once.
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
        guard canChangePhotos else {
            // The selected photo may be about to disappear, and the user may mean the next
            // one. The text stays, but what is typed next replaces it.
            sayNotAdded(KeywordEntry.Typed(text: keywordEntry.text), .stillChanging)
            keywordField.selectText()
            return
        }
        guard let photos = takePhotosToKeyword() else {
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

    /// The photos that the user means now, or nil after saying why there are none.
    private func takePhotosToKeyword() -> PhotosToKeyword? {
        // About something the user did before. Not when a change succeeds, because that can
        // be another one than the message is about.
        keywordError = nil
        let count = itemsForKeywords.count
        guard count > 0 else {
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
        _ typed: String, _ option: KeywordOption?, to photos: PhotosToKeyword, text: KeywordEntry.Typed
    ) async {
        guard let keywords = environment?.photoKeywords else {
            return
        }
        let found = try? await Task.detached(priority: .userInitiated) {
            (tree: try keywords.all(), matches: try keywords.matches(typed: typed))
        }.value
        guard let found else {
            failToAdd(text, to: photos, .failed)
            return
        }
        keywordTree = found.tree
        let matches = found.matches + (option.map { [.one($0.choice)] } ?? [])
        if let questions = KeywordQuestions(matches, text: text, photos: photos, tree: found.tree) {
            noteThatNothingChanged()
            guard photos.itemIDs == itemsForKeywords, let first = questions.current,
                  keywordEntry.putBack(text) else {
                sayNotAdded(text, .notPicked(questions.names))
                return
            }
            keywordEntry.questions = questions
            announceKeywords(KeywordText.question(first.typed))
            return
        }
        let choices = matches.compactMap { if case .one(let choice) = $0 { choice } else { nil } }
        await confirmOrAdd(choices, to: photos, text: text)
    }

    /// Adds the keywords, but asks first if they go to many photos, as for a label.
    private func confirmOrAdd(_ choices: [KeywordChoice], to photos: PhotosToKeyword, text: KeywordEntry.Typed) async {
        let names = keywordNames(of: choices)
        if asksBeforeChanging(photos.count, hasUnseen: photos.hasUnseen) {
            guard photos.itemIDs == selection.itemIDs else {
                failToAdd(text, to: photos, .selectionChanged)
                return
            }
            let change = KeywordsToConfirm(choices: choices, names: names, photos: photos, text: text)
            if let open = keywordsToConfirm {
                // Pressing Return twice asks the same twice.
                if !open.isSame(as: change) {
                    failToAdd(text, to: photos, .questionWasOpen(names))
                }
            } else {
                noteThatNothingChanged()
                // It stays there if the user cancels.
                putBack(text, for: photos)
                keywordsToConfirm = change
            }
        } else {
            await addKeywords(choices, names: names, to: photos, text: text)
        }
    }

    /// Adds the keywords that the user was asked about, to the photos that the question
    /// was about. As for a label, only if they are still the selected ones, but Loupe view
    /// may be open by now.
    func confirmKeywords(_ confirmed: KeywordsToConfirm) {
        guard confirmed.photos.itemIDs == selection.itemIDs else {
            failToAdd(confirmed.text, to: confirmed.photos, .selectionChanged)
            return
        }
        guard canChangePhotos else {
            failToAdd(confirmed.text, to: confirmed.photos, .stillChanging)
            return
        }
        if keywordEntry.text == confirmed.text.text {
            keywordEntry.empty()
        }
        afterEarlierChanges {
            await $0.addKeywords(
                confirmed.choices, names: confirmed.names, to: confirmed.photos, text: confirmed.text
            )
        }
    }

    // MARK: - Changing

    /// - Parameter text: What goes back into the field if the photos can't get them.
    private func addKeywords(
        _ choices: [KeywordChoice], names: [String], to photos: PhotosToKeyword, text: KeywordEntry.Typed
    ) async {
        let change: KeywordChange
        switch await changeKeywords(of: photos, { try $0.addKeywords(choices, to: $1) }) {
        case .success(let made): change = made
        case .failure(let error):
            failToAdd(text, to: photos, error)
            return
        }
        announceKeywords(KeywordText.added(names, change: change, to: photos.count))
        if !change.photos.isEmpty, let indexer = environment?.indexer {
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
        of photos: PhotosToKeyword,
        _ change: @Sendable (isolated UndoableChanges, [MediaItem]) throws -> KeywordChange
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
                return try change($0, items)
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
    private func noteThatNothingChanged() { failedChangeCount += 1 }

    /// Puts a text back into the field if it can, and says why it wasn't added.
    private func failToAdd(_ text: KeywordEntry.Typed, to photos: PhotosToKeyword, _ error: KeywordActionError) {
        noteThatNothingChanged()
        putBack(text, for: photos)
        sayNotAdded(text, error)
    }

    /// Several changes can fail after each other, and there is only one message. So it
    /// still names the texts from before, until the next Return.
    private func sayNotAdded(_ text: KeywordEntry.Typed, _ error: KeywordActionError) {
        var texts: [String] = []
        if case .notAdded(let earlier, _) = keywordError {
            texts = earlier.filter { $0 != text.text }
        }
        setKeywordError(.notAdded(texts + [text.text], error))
    }

    // MARK: - What VoiceOver and the window say

    private func keywordNames(of choices: [KeywordChoice]) -> [String] {
        guard let keywordTree else {
            return []
        }
        return choices.compactMap { KeywordOption($0, in: keywordTree).names.last }
    }

    private func setKeywordError(_ error: KeywordActionError) {
        keywordError = error
        announceKeywords(error.userMessage)
    }

    private func announceKeywords(_ text: String?) {
        if let text {
            keywordAnnouncement = KeywordAnnouncement(
                number: (keywordAnnouncement?.number ?? 0) + 1, text: text
            )
        }
    }
}

/// What the user can do to the keywords of photos.
enum KeywordEdit: Equatable, Sendable {
    case add([KeywordChoice])
    case remove(Int64)
}

extension KeywordsToConfirm {
    var button: String { "" }
}

/// The keywords of the selection can't be changed yet.
extension AppModel {
    var highlightedKeyword: SelectionKeywords.Entry? { nil }

    func changeSelectedKeyword(_ edit: KeywordEdit) {}
    func removeHighlightedKeyword() -> Bool { false }
}
