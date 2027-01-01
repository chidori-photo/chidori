import Foundation
import ChidoriDomain
import ChidoriServices

/// Why keywords couldn't be changed.
///
/// A message stays while later changes are made. So it says nothing about keywords in
/// general, only about its own.
enum KeywordActionError: Error, Equatable, Sendable {
    case nothingSelected
    /// Only unsupported files are selected.
    case cantGetKeywords
    /// The keywords of the active photo were to go to the others, but there are none of either.
    case activeHasNoKeywords, onlyActiveSelected
    /// The boxes in the Keyword List are off until then.
    case marksNotRead
    case itemMoved
    /// The same for one or more of several photos.
    case itemsMoved
    /// So many are selected.
    case tooManyItems(Int)
    case keywordNotFound
    /// These need an answer, but chidori couldn't ask, or the question ended without one. The
    /// user went on, or a refresh deselected a photo.
    case notPicked([String])
    /// These need a question of their own, but another one was still open.
    case questionWasOpen([String])
    /// The user saw a box, a menu or a question about other photos than are selected by now.
    case selectionChanged
    /// What he saw there about the keywords is different by now, and there is nothing left to ask.
    case keywordsChanged
    /// After a refused change, the photos are read again first (`canChangePhotos`).
    case stillChanging
    /// ⇧K was pressed, but no keyword is chosen for it.
    case noChosenKeyword
    /// The one for ⇧K would be new, but another keyword has this name by now.
    case chosenExistsElsewhere(String)
    /// Repeat was pressed right after a key that then added no keyword.
    case nothingToRepeat
    /// Repeat would create a keyword, but another one has this name by now.
    case repeatedExistsElsewhere(String)
    /// A keyword stays where it is.
    case notMoved(String, reason: String)
    /// The Mac's disk has no room for the change.
    case macFull
    case catalogDamaged
    case failed
    /// These texts weren't added and these keywords not removed, the last one for this
    /// reason. A text is named even if it is in the field again, because the next letter
    /// can replace it there.
    indirect case notChanged(added: [String], removed: [String], KeywordActionError)

    /// Why the catalog couldn't be read or changed, for an error that says nothing about keywords.
    init(catalogProblem error: any Error) {
        self = switch error {
        case CatalogError.macFull: .macFull
        case CatalogError.damaged: .catalogDamaged
        default: .failed
        }
    }

    /// As for a label (`LabelActionError`). `notChanged` always is one, because it names what the
    /// user has to do again.
    var isFailure: Bool {
        switch self {
        case .nothingSelected, .tooManyItems, .stillChanging, .marksNotRead, .noChosenKeyword, .cantGetKeywords,
             .activeHasNoKeywords, .onlyActiveSelected:
            false
        default: true
        }
    }

    var userMessage: String { message(nil) }

    /// - Parameter moved: What to say instead if some of the photos have moved or changed. Nil if it isn't
    ///   known how many.
    func message(_ moved: String?) -> String {
        switch self {
        case .nothingSelected:
            KeywordText.selectFirst
        case .cantGetKeywords:
            KeywordText.cantGetKeywords
        case .activeHasNoKeywords:
            KeywordText.activeHasNone
        case .onlyActiveSelected:
            KeywordText.onlyActiveSelected
        case .marksNotRead:
            "chidori was still reading the keywords of the selected photos. Try again."
        case .itemMoved:
            "That photo or video has moved or changed. Check it and try again."
        case .itemsMoved:
            moved ?? "Some of the photos and videos have moved or changed. Check the selection and try again."
        case .tooManyItems(let count):
            "\(count.formatted()) photos and videos are selected, but chidori changes the keywords of at most \(AppModel.labelLimit.formatted()) at once. None were changed. Select fewer."
        case .keywordNotFound:
            "That keyword no longer exists."
        case .notPicked(let names):
            names.count == 1
                ? "The question about \(KeywordText.quoted(names)) wasn't answered. Add it again."
                : "Not all questions about \(KeywordText.quoted(names)) were answered. Add them again."
        case .questionWasOpen(let names):
            "The question before was still open, so nothing happened with \(KeywordText.list(names)). Do it again."
        case .selectionChanged:
            "The selection changed in the meantime. Check it and try again."
        case .keywordsChanged:
            "The keywords changed in the meantime. Check them and try again."
        case .stillChanging:
            "chidori was still looking for the photos that fit the filter. Try again."
        case .noChosenKeyword:
            "No keyword is chosen for Shift-K. Choose one with Option-Shift-Command-K."
        case .chosenExistsElsewhere(let name):
            "A keyword called “\(name)” exists somewhere else by now. Choose again what Shift-K adds."
        case .nothingToRepeat:
            "Nothing was repeated, because the change before added no keyword."
        case .repeatedExistsElsewhere(let name):
            "A keyword called “\(name)” exists somewhere else by now. Type what you want to add."
        case .notMoved(let name, let reason):
            "“\(name)” wasn't moved. \(reason)"
        case .macFull:
            CatalogText.macFull
        case .catalogDamaged:
            CatalogText.damaged
        case .failed:
            "The catalog couldn't be read or changed. Try again."
        case .notChanged(let added, let removed, let reason):
            [(added, "added"), (removed, "removed")].filter { !$0.0.isEmpty }.map { names, verb in
                "\(KeywordText.quoted(names)) \(names.count == 1 ? "wasn't" : "weren't") \(verb). "
            }.joined() + reason.message(moved)
        }
    }
}

/// What a change of keywords did, for the message about it.
struct KeywordNotice: Equatable {
    let kind: MessageKind
    let text: String
    /// The change that the message offers to undo (`UndoHistory.newestStep`), or nil if it doesn't.
    var undoStep: Int?
    /// Whether it says something that the panel with the keywords doesn't: that they went to many
    /// photos, or to some that weren't in view.
    var isAboutMany = false
}

/// What the user can do to the keywords of photos.
enum KeywordEdit: Equatable, Sendable {
    /// What is moved comes first. The photos get the others.
    case add([KeywordChoice], moving: [KeywordMove] = [])
    case remove(Int64)
}

/// A change of keywords. Taking one away from many photos is something the user is asked about first.
struct KeywordsToConfirm {
    let edit: KeywordEdit
    /// Without the keywords they are in.
    let names: [String]
    let photos: PhotosToChange
    /// How many of them can't get keywords, as far as the window knows.
    var otherCount = 0
    /// What the user typed for them.
    let text: KeywordEntry.Typed
    /// What the keywords were when the user typed them, and answered questions about them.
    var questions: KeywordQuestions?
    /// The one for ⇧K, if it would be new.
    var chosen: ChosenKeyword?
    /// What Repeat does again later.
    var asked: KeywordsToRepeat?
    /// What Repeat does again now, if one of them would be new.
    var repeated: [ChosenKeyword] = []
    /// Whether it was added with a key of its own, so that the numbers of the recent keywords
    /// must not change.
    var keepsNumbers = false

    private var moves: [KeywordQuestions.Option] { questions?.moves ?? [] }

    /// What was moved, for the message and VoiceOver.
    var moved: String? {
        moves.isEmpty ? nil : "Moved \(moves.map(KeywordText.move).formatted(.list(type: .and)))"
    }

    /// Whether the edit still does what the user chose. Asked in the actor that then makes the
    /// change, so that nothing comes in between.
    func isStillTrue(in keywords: PhotoKeywords) throws -> Bool {
        if let questions { return try questions.isStillTrue(in: keywords) }
        let new = repeated + [chosen].compactMap(\.self)
        guard !new.isEmpty else { return true }
        let tree = try keywords.all()
        return new.allSatisfy { $0.nameElsewhere(in: tree) == nil }
    }

    func isSame(as other: KeywordsToConfirm) -> Bool {
        edit == other.edit && photos.itemIDs == other.photos.itemIDs
    }

    // The question. Only removing has one.
    var title: String { "Remove \(KeywordText.list(names)) from \(KeywordText.photos(photos.count, others: otherCount))?" }
    var button: String { "Remove Keyword" }
    var message: String { "Their other keywords stay, and so does the keyword itself." }
}

/// Changing the keywords of photos, all through `changeKeywords`.
extension AppModel {
    // MARK: - The field

    /// What the field offers for its text, or nil while it offers nothing.
    var keywordSuggestions: KeywordSuggestions? {
        guard keywordEntry.showsSuggestions, let keywordTree else {
            return nil
        }
        return KeywordSuggestions(
            for: keywordEntry.text, in: keywordTree, marks: marksForSuggestions, isOutdated: hasOutdatedKeywords)
    }

    /// The keyword for ⇧K is for any photos, not for the selected ones.
    private var marksForSuggestions: KeywordMarks? { keywordEntry.isChoosing ? nil : keywordList.marks }

    /// Whether the keywords of the selection are from before the newest change.
    private var hasOutdatedKeywords: Bool { selectionKeywordsRevision != keywordRevision }

    /// The suggestion that the arrow keys chose, if it isn't offered anymore, such as after
    /// other photos were selected.
    private var goneSuggestion: KeywordOption? {
        keywordEntry.highlighted.flatMap { keywordSuggestions?.options.contains($0) == false ? $0 : nil }
    }

    /// Why that suggestion is gone, or nil if none is or it isn't known yet.
    var goneSuggestionText: String? {
        guard let gone = goneSuggestion else {
            return nil
        }
        if case .existing(let id) = gone.choice {
            if marksForSuggestions?.mark(of: id) == .onAll {
                return hasOutdatedKeywords
                    ? nil : KeywordText.alreadyThere([gone.path], on: keywordPhotoCount) + "."
            }
            if keywordTree?.keyword(id: id) == nil {
                return KeywordActionError.keywordNotFound.userMessage
            }
        }
        return KeywordText.suggestionsChanged
    }

    /// Takes over what the user typed. VoiceOver says how many suggestions there are and what
    /// the photos have already, but not after each letter.
    func typeKeywords(_ text: String) {
        let photoCount = keywordPhotoCount
        let before = keywordSuggestions.map { KeywordText.spoken($0, for: photoCount) }
        keywordEntry.text = text
        if let spoken = keywordSuggestions.map({ KeywordText.spoken($0, for: photoCount) }), spoken != before {
            announceKeywords(spoken)
        }
    }

    /// What the user has to answer about the names in the text.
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
            sayNotChanged(added: questions.text.entry.text, .notPicked(questions.names))
        }
    }

    /// Goes back to the text. "Answer again" makes no sense without the questions.
    func cancelKeywordQuestions() {
        keywordEntry.questions = nil
        keywordEntry.problem = nil
    }

    /// Goes to the next or the previous option. Before the first one is the text as
    /// typed. Without a text, it goes through the keywords of the selection.
    ///
    /// - Returns: Whether there are any.
    func moveInKeywordOptions(forward: Bool) -> Bool {
        if let questions = keywordQuestions {
            let options = questions.current?.options ?? []
            keywordEntry.questions?.highlighted = step(
                forward, from: questions.highlighted, in: options, spoken: KeywordText.spoken)
            return true
        }
        let options = keywordSuggestions?.options ?? []
        guard !options.isEmpty else {
            // It isn't offered anymore, and the user goes on.
            keywordEntry.highlighted = nil
            return moveInSelectedKeywords(forward: forward)
        }
        keywordEntry.highlighted = step(
            forward, from: keywordEntry.highlighted, in: options, spoken: KeywordText.spoken)
        return true
    }

    /// The next or the previous option, or nil before the first one.
    private func step<Option: Equatable>(
        _ forward: Bool, from current: Option?, in options: [Option], spoken: (Option) -> String
    ) -> Option? {
        let index = min((current.flatMap(options.firstIndex) ?? -1) + (forward ? 1 : -1), options.count - 1)
        guard index >= 0 else {
            return nil
        }
        // The keyboard stays in the field, so VoiceOver doesn't notice.
        announceKeywords("\(spoken(options[index])), \(index + 1) of \(options.count)")
        return options[index]
    }

    /// What Return does: picks the option that the arrow keys chose, or adds the text.
    func takeKeywordText() {
        if let questions = keywordQuestions {
            if let question = questions.current, let option = questions.highlighted {
                pickKeyword(option, for: question.id)
            }
        } else if let entry = highlightedKeyword {
            if keywordEntry.isChoosing {
                chooseKeyword(.existing(entry.id))
            } else if entry.count < keywordPhotoCount {
                changeKeyword(.add([.existing(entry.id)]), of: photosNow)
            }
        } else if goneSuggestion != nil {
            // The user meant that keyword. The text can be a part of its name, which would
            // become a keyword of its own.
            if let text = goneSuggestionText {
                announceKeywords(text)
            } else {
                setKeywordError(.marksNotRead)
            }
        } else {
            addKeywordText(taking: keywordEntry.highlighted, for: photosNow)
        }
    }

    /// Answers one of the questions, and adds the keywords once all are answered.
    func pickKeyword(_ option: KeywordQuestions.Option, for questionID: KeywordQuestion.ID) {
        guard var questions = keywordQuestions else {
            return
        }
        if questions.photos != nil {
            guard canChangePhotos else {
                // The question stays, so that it can be answered again.
                sayNotChanged(added: questions.text.entry.text, .stillChanging)
                return
            }
            keywordError = nil
        }
        questions.pick(option, for: questionID)
        keywordEntry.questions = questions
        keywordEntry.problem = nil
        if let next = questions.current {
            announceKeywords(next.spoken)
        } else {
            keywordEntry.questions = nil
            if questions.photos != nil {
                keywordEntry.empty()
                var asked: KeywordsToRepeat?
                if case .add(let choices, _)? = questions.edit {
                    asked = lastChange.noteAdding(choices, in: questions.tree)
                }
                afterEarlierChanges { [questions, asked] in await $0.add(questions, asked: asked) }
            } else {
                chooseKeyword(questions)
            }
        }
    }

    /// Adds what is in the field to these photos, or chooses it for ⇧K, and empties the field,
    /// so that the user can type on at once.
    ///
    /// - Parameter option: Stands for the last part of the text, if the user chose it.
    ///   Until the text changes, it also does the next time.
    func addKeywordText(taking option: KeywordOption? = nil, for photos: PhotosMeant) {
        // What the user clicked, or else what is in the field.
        let named = option?.path ?? keywordEntry.text
        let option = option ?? keywordEntry.taken
        let typed = option == nil ? keywordEntry.text : KeywordPath.splittingLastPart(of: keywordEntry.text).before
        let paths: [KeywordPath]
        do {
            paths = try KeywordPath.list(in: typed)
        } catch {
            keywordEntry.problem = KeywordText.problem(error as? KeywordTextError)
            announceKeywords(keywordEntry.problem)
            return
        }
        guard !paths.isEmpty || option != nil else {
            return
        }
        guard keywordEntry.isChoosing || !isLeavingFolder else {
            // The text stays for the photos of the folder that is opening.
            return
        }
        guard keywordEntry.isChoosing || canChangePhotos else {
            // After a refused change, another photo may be selected in a moment. The text stays,
            // but what is typed next replaces it.
            sayNotChanged(added: named, .stillChanging)
            keywordField.selectText()
            return
        }
        let photos = keywordEntry.isChoosing
            ? nil : takePhotosToKeyword(photos) { sayNotChanged(added: named, $0) }
        guard photos != nil || keywordEntry.isChoosing else {
            return
        }
        if let option {
            keywordEntry.take(option, after: typed)
        }
        let text = TypedKeywordText(paths: paths, chosen: option, entry: keywordEntry.empty(), photos: photos)
        let asked = photos == nil ? nil : lastChange.startAdding()
        // A name can mean what the change before creates.
        afterEarlierChanges {
            await $0.findAndAdd(text, asked: asked)
            asked?.end()
        }
    }

    /// While another folder opens, no message is needed: the photos are about to go.
    private func canChangePhotosOrSayWhy() -> Bool {
        if !canChangePhotos, !isLeavingFolder {
            setKeywordError(.stillChanging)
        }
        return canChangePhotos
    }

    /// These photos as the user saw them, or nil after saying why there are none, or that
    /// the photos of a refused change are still being read. A key has no other sign that it did nothing.
    /// Whether they can get a keyword isn't asked here, because the window can be behind. The
    /// catalog decides that when it saves the change.
    ///
    /// - Parameter refuse: Says that others are selected by now, and what wasn't changed.
    func takePhotosToKeyword(
        _ photos: PhotosMeant, orRefuse refuse: (KeywordActionError) -> Void
    ) -> PhotosToChange? {
        guard canChangePhotosOrSayWhy() else {
            return nil
        }
        // About something the user did before. Not when a change succeeds, because that can
        // be another one than the message is about.
        keywordError = nil
        let count = photos.count
        guard count > 0 else {
            guard showsKeywording else {
                setKeywordError(.nothingSelected)
                return nil
            }
            keywordEntry.problem = KeywordText.selectFirst
            announceKeywords(KeywordText.selectFirst)
            return nil
        }
        guard count <= labelLimit else {
            setKeywordError(.tooManyItems(count))
            return nil
        }
        guard let photos = photosToChange(photos) else {
            refuse(.selectionChanged)
            return nil
        }
        return photos
    }

    /// Finds out what a text means, and asks about what isn't clear.
    ///
    /// - Parameters:
    ///   - isAgain: Whether the user has answered already, but the keywords were others by then.
    ///   - problem: What VoiceOver says again before the question, which could break it off.
    ///   - asked: Gets what the text means, for Repeat.
    func findAndAdd(
        _ text: TypedKeywordText, isAgain: Bool = false, after problem: String? = nil, asked: KeywordsToRepeat? = nil
    ) async {
        guard let keywords = environment?.photoKeywords else {
            return
        }
        let photos = text.photos
        // From before the read: keywords that change during it aren't in the tree.
        let revision = keywordRevision
        let questions: KeywordQuestions
        do {
            questions = try await Task.detached(priority: .userInitiated) {
                try KeywordQuestions(text, from: keywords)
            }.value
        } catch {
            await noteDamage(in: error)
            let problem = KeywordActionError(catalogProblem: error)
            if let photos {
                failToAdd(text.entry, to: photos, problem)
            } else {
                _ = keywordEntry.putBack(text.entry, isForChoosing: true)
                setKeywordError(problem)
            }
            return
        }
        keepKeywordTree(questions.tree, from: revision)
        guard let first = questions.current else {
            if let photos, isAgain {
                // The answers were about something else, so it isn't clear what the user wants.
                failToAdd(text.entry, to: photos, .keywordsChanged)
            } else if photos != nil {
                if case .add(let choices, _)? = questions.edit {
                    asked?.set(choices, in: questions.tree)
                }
                await add(questions, asked: asked)
            } else if text.asksAboutChosen {
                // The other keyword is gone again, so there is nothing to ask.
                setKeywordError(.keywordsChanged)
            } else {
                chooseKeyword(questions)
            }
            return
        }
        if photos != nil {
            noteThatNothingChanged()
        }
        guard keywordEntry.isChoosing == (photos == nil),
              photos.map({ $0.itemIDs == itemsForKeywords }) ?? true,
              keywordEntry.putBack(text.entry, isForChoosing: photos == nil) else {
            if photos != nil {
                sayNotChanged(added: text.entry.text, isAgain ? .keywordsChanged : .notPicked(questions.names))
            }
            return
        }
        keywordEntry.questions = questions
        if isAgain {
            keywordEntry.problem = KeywordText.askedAgain
        }
        let question = isAgain ? "\(KeywordText.askedAgain) \(first.spoken)" : first.spoken
        if let problem {
            sayProblem("\(problem) \(question)", about: .keywords)
        } else {
            announceKeywords(question)
        }
    }

    /// Gives the photos what they get after all questions are answered.
    private func add(_ questions: KeywordQuestions, asked: KeywordsToRepeat?) async {
        if let photos = questions.photos, let edit = questions.edit {
            await confirmOrChange(
                edit, of: photos, text: questions.text.entry, questions: questions, asked: asked)
        }
    }

    // MARK: - The keywords of the selection

    /// Takes a keyword away from these photos, or gives it to all of them if only some have it.
    func changeKeyword(_ edit: KeywordEdit, of photos: PhotosMeant, keepsNumbers: Bool = false) {
        if let photos = takePhotosToKeyword(photos, orRefuse: { sayNotChanged(edit, keywordNames(of: edit), $0) }) {
            var asked: KeywordsToRepeat?
            if case .add(let choices, _) = edit {
                asked = lastChange.noteAdding(choices, in: keywordTree)
            }
            afterEarlierChanges { [asked] in
                await $0.confirmOrChange(edit, of: photos, asked: asked, keepsNumbers: keepsNumbers)
            }
        }
    }

    /// What the box of a keyword, Return and the context menu do: add the keyword or take it away,
    /// as the box or the title of the menu item said, to the photos that it was about.
    ///
    /// If either is different by now, nothing changes: the user meant what he saw. That is decided
    /// here and not when the change runs. The marks can be out of date until the panel has read
    /// the keywords again, so a second click can do the same again, but never the opposite.
    func changeKeyword(_ keywordID: Int64, isRemoving: Bool, of photos: PhotosMeant) {
        let edit: KeywordEdit = isRemoving ? .remove(keywordID) : .add([.existing(keywordID)])
        func refuse(_ error: KeywordActionError) {
            noteThatNothingChanged()
            sayNotChanged(edit, keywordNames(of: edit), error)
        }
        // Before the marks below, which are about what is selected now.
        guard areStillMeant(photos) else {
            refuse(.selectionChanged)
            return
        }
        guard photos.count > 0 else {
            // Not below the field for adding keywords, which can be out of view.
            setKeywordError(.nothingSelected)
            return
        }
        guard photos.count <= labelLimit else {
            setKeywordError(.tooManyItems(photos.count))
            return
        }
        guard let marks = keywordList.marks else {
            setKeywordError(shownKeywords.map { $0.problem ?? .failed } ?? .marksNotRead)
            return
        }
        guard isRemoving == (marks.mark(of: keywordID) == .onAll) else {
            refuse(.keywordsChanged)
            return
        }
        changeKeyword(edit, of: photos)
    }

    /// The keyword of the selection that the arrow keys chose in the empty field.
    var highlightedKeyword: SelectionKeywords.Entry? {
        // Typing clears it, and so does selecting other photos.
        keywordEntry.highlightedKeyword.flatMap { chosen in shownKeywords?.entries?.first { $0.id == chosen.id } }
    }

    /// With an empty field, the arrow keys go through the keywords of the selection.
    private func moveInSelectedKeywords(forward: Bool) -> Bool {
        guard keywordEntry.text.isEmpty, let shown = shownKeywords, let entries = shown.entries, !entries.isEmpty else {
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
        announceKeywords(KeywordText.spoken(entry, in: shown))
        return true
    }

    /// What the delete key does in the empty field.
    ///
    /// - Returns: Whether a keyword was chosen to be removed.
    func removeHighlightedKeyword() -> Bool {
        guard let entry = highlightedKeyword, !keywordEntry.isChoosing else {
            return false
        }
        guard canChangePhotosOrSayWhy() else {
            // It stays chosen, so that Delete can be pressed again.
            return false
        }
        // Another press shouldn't remove the next one as well.
        keywordEntry.highlightedKeyword = nil
        changeKeyword(.remove(entry.id), of: photosNow)
        return true
    }

    // MARK: - Changing

    /// Changes the keywords, but asks first if that takes one away from many photos, as for a label.
    /// Adding never asks, because it overwrites nothing: a message has the number of photos, and Undo.
    func confirmOrChange(
        _ edit: KeywordEdit, of photos: PhotosToChange, text: KeywordEntry.Typed = .init(),
        questions: KeywordQuestions? = nil, chosen: ChosenKeyword? = nil, asked: KeywordsToRepeat? = nil,
        repeated: [ChosenKeyword] = [], keepsNumbers: Bool = false
    ) async {
        let names = keywordNames(of: edit)
        var change = KeywordsToConfirm(
            edit: edit, names: names, photos: photos, text: text, questions: questions, chosen: chosen,
            asked: asked, repeated: repeated, keepsNumbers: keepsNumbers)
        if case .remove = edit, asksBeforeChanging(photos.count, hasUnseen: photos.hasUnseen) {
            // Before the comparison below: other photos can be selected meanwhile.
            change.otherCount = await photos.countOfThoseWithoutKeywords()
            guard photos.itemIDs == selection.itemIDs else {
                failToMake(change, .selectionChanged)
                return
            }
            if keywordList.deletion != nil || keywordList.moving != nil {
                failToMake(change, .questionWasOpen(names))
            } else if let open = keywordsToConfirm {
                // Pressing Return twice asks the same twice.
                if !open.isSame(as: change) {
                    failToMake(change, .questionWasOpen(names))
                }
            } else {
                noteThatNothingChanged()
                keywordsToConfirm = change
            }
        } else {
            await make(change)
        }
    }

    /// Makes a refused change to other photos, as the user asked for it. If the keywords are others by now, it
    /// asks or says so, as it would have done for the first ones.
    func changeKeywords(again change: RefusedKeywords, of photos: PhotosMeant) {
        guard let photos = takePhotosToKeyword(photos, orRefuse: {
            sayNotChanged(change.edit, change.names, $0)
        }) else {
            return
        }
        if !change.text.text.isEmpty, !keywordEntry.isChoosing, keywordEntry.text == change.text.text {
            // It came back because of the refusal.
            keywordEntry.empty()
        }
        if let asked = change.asked {
            lastChange.note(asked)
        }
        afterEarlierChanges {
            await $0.confirmOrChange(
                change.edit, of: photos, text: change.text, questions: change.questions?.about(photos),
                chosen: change.chosen, asked: change.asked, repeated: change.repeated,
                keepsNumbers: change.keepsNumbers)
        }
    }

    /// Makes the change that the user was asked about, to the photos that the question
    /// was about. As for a label, only if they are still the selected ones.
    func confirmKeywords(_ confirmed: KeywordsToConfirm) {
        guard confirmed.photos.itemIDs == selection.itemIDs else {
            failToMake(confirmed, .selectionChanged)
            return
        }
        guard canChangePhotos else {
            failToMake(confirmed, .stillChanging)
            return
        }
        afterEarlierChanges { await $0.make(confirmed) }
    }

    private func make(_ confirmed: KeywordsToConfirm) async {
        let made: (change: KeywordChange, step: Int?)
        switch await changeKeywords(confirmed) {
        case .success(let result): made = result
        case .failure(let failure) where failure.error == .keywordsChanged:
            if let text = confirmed.questions?.text {
                await findAndAdd(text, isAgain: true)
            } else if let chosen = confirmed.chosen {
                await askAboutChosenKeyword(chosen)
            } else {
                failToMake(confirmed, .keywordsChanged)
            }
            return
        case .failure(let failure):
            failToMake(
                confirmed, failure.error,
                refused: failure.photos.map { RefusedChange(change: .keywords(RefusedKeywords(confirmed)), photos: $0) })
            return
        }
        let change = made.change
        if let tree = keywordTree, !change.newKeywords.isEmpty || !change.moves.isEmpty {
            // Known at once, also while the panel is hidden.
            keywordTree = tree.changed(by: change)
        }
        if let keywordTree, let asked = confirmed.asked {
            lastChange.noteIDs(of: asked, in: keywordTree)
        }
        if case .add(let choices, _) = confirmed.edit {
            if !confirmed.keepsNumbers {
                noteUse(of: choices)
            }
            if let chosen = chosenKeywordSetting, choices.contains(chosen.choice),
               let id = keywordTree?.id(of: chosen.choice) {
                // It exists now, and keeps its ID if it is renamed.
                chosenKeywordSetting?.id = id
            }
        }
        let isAdding = change.kind == .added
        let unseenCount = isAdding ? change.photos.count { !confirmed.photos.inView.contains($0.itemID) } : 0
        let done = KeywordText.changed(
            confirmed.names, change: change, of: confirmed.photos.count, notInView: unseenCount)
        // The number of photos comes first, because the user may have forgotten how many were selected.
        let text = (change.photos.isEmpty ? [confirmed.moved, done] : [done, confirmed.moved])
            .compactMap(\.self).joined(separator: ". ")
        let hasLeftOut = change.leftOutCount > 0
        if change.isEmpty {
            reportEmptyChange(text, problem: hasLeftOut ? .keywords : nil)
        } else {
            let kind = hasLeftOut ? MessageKind.problem : .done
            if hasLeftOut {
                sayProblem(text, about: .keywords)
            } else {
                announceKeywords(text)
            }
            // The panel shows what the photos have, but neither this nor that files were left out.
            let isAboutMany = isAdding && asksBeforeChanging(confirmed.photos.count, hasUnseen: unseenCount > 0)
            if !showsKeywording || hasLeftOut || isAboutMany {
                keywordNotice = KeywordNotice(
                    kind: kind, text: "\(text).", undoStep: isAdding ? made.step : nil, isAboutMany: isAboutMany)
            }
        }
        await filterAfterChange(.keywords)
    }

    /// The question named other keywords, places or numbers of photos.
    private struct KeywordsChanged: Error {}

    private struct KeywordFailure: Error {
        let error: KeywordActionError
        /// What became of the photos, if some are others by now.
        var photos: RefusedPhotos?

        init(_ error: KeywordActionError, _ photos: RefusedPhotos? = nil) {
            (self.error, self.photos) = (error, photos)
        }
    }

    /// Changes the keywords of these photos, or of none. Every change of keywords goes
    /// through here.
    ///
    /// If one of the photos isn't as the user saw it, nothing is written. The window then
    /// shows the photos as they are now.
    ///
    /// If it would do something else by now than the user chose, nothing is written either
    /// (`KeywordsToConfirm.isStillTrue`).
    ///
    /// - Returns: What changed and the number of its step (`UndoHistory.newestStep`), or why nothing
    ///   did. The caller says that.
    private func changeKeywords(
        _ change: KeywordsToConfirm
    ) async -> Result<(change: KeywordChange, step: Int?), KeywordFailure> {
        let photos = change.photos
        guard let environment else {
            return .failure(.init(.failed))
        }
        let details = await photos.details()
        let keywords = environment.photoKeywords
        do {
            let (changed, step) = try await changePhotos(using: environment) {
                // In here, so that it counts as a change that failed.
                let items = try details.all()
                // So that no other change comes in between.
                guard try change.isStillTrue(in: keywords) else {
                    throw KeywordsChanged()
                }
                let changed = switch change.edit {
                case .add(let choices, let moves): try $0.addKeywords(choices, moving: moves, to: items)
                case .remove(let id): try $0.removeKeyword(id, from: items)
                }
                return (changed, $0.newestStep)
            }
            // The panel reads the keywords again.
            keywordRevision += 1
            await showKeywordBadges(of: changed, using: environment)
            return .success((change: changed, step: step))
        } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
            let read = await readAgain(photos, details, using: environment)
            return .failure(.init(photos.count == 1 ? .itemMoved : .itemsMoved, read))
        } catch CatalogError.noItemCanGetKeywords {
            // The window took one of them for a photo. Now it shows what they are.
            await unlessQuitting { await $0.readRefusedItems(photos, known: details.items, using: environment) }
            return .failure(.init(.cantGetKeywords))
        } catch is KeywordsChanged {
            keywordRevision += 1
            return .failure(.init(.keywordsChanged))
        } catch CatalogError.keywordNotFound {
            keywordRevision += 1
            return .failure(.init(.keywordNotFound))
        } catch {
            return .failure(.init(KeywordActionError(catalogProblem: error)))
        }
    }

    /// Puts a text back into the field if the user hasn't gone on.
    private func putBack(_ text: KeywordEntry.Typed, for photos: PhotosToChange) {
        // A refusal can have deselected some.
        if itemsForKeywords.isSubset(of: photos.itemIDs) {
            _ = keywordEntry.putBack(text)
        }
    }

    /// Pressing ⌘Z right after this meant it, and not the change before.
    func noteThatNothingChanged() { failedChangeCount += 1 }

    /// Puts a text back into the field if it can, and says why it wasn't added.
    private func failToAdd(
        _ text: KeywordEntry.Typed, to photos: PhotosToChange, _ error: KeywordActionError,
        refused: RefusedChange? = nil
    ) {
        noteThatNothingChanged()
        putBack(text, for: photos)
        sayNotChanged(added: text.text, error, refused: refused)
    }

    /// The same for a change whose keywords are known. Only those from the field have a
    /// text.
    private func failToMake(
        _ change: KeywordsToConfirm, _ error: KeywordActionError, refused: RefusedChange? = nil
    ) {
        if !change.text.text.isEmpty {
            failToAdd(change.text, to: change.photos, error, refused: refused)
            return
        }
        noteThatNothingChanged()
        sayNotChanged(change.edit, change.names, error, refused: refused)
    }

    private func sayNotChanged(
        _ edit: KeywordEdit, _ names: [String], _ error: KeywordActionError, refused: RefusedChange? = nil
    ) {
        let name = names.joined(separator: ", ")
        switch edit {
        case .add: sayNotChanged(added: name, error, refused: refused)
        case .remove: sayNotChanged(removed: name, error, refused: refused)
        }
    }

    /// Several changes can fail after each other, and there is only one message. So it
    /// still names what failed before, until the user makes the next change.
    ///
    /// - Parameter refused: As for a label (`setLabelError`).
    func sayNotChanged(
        added: String? = nil, removed: String? = nil, _ error: KeywordActionError, refused: RefusedChange? = nil
    ) {
        var (allAdded, allRemoved): ([String], [String]) = ([], [])
        if case .notChanged(let added, let removed, _) = quitting?.keywordError ?? keywordError {
            (allAdded, allRemoved) = (added, removed)
        }
        // The same one again is named once, as the last.
        if let added {
            allAdded = allAdded.filter { $0 != added } + [added]
        }
        if let removed {
            allRemoved = allRemoved.filter { $0 != removed } + [removed]
        }
        var refused = refused
        refused?.hasButton = allAdded.count + allRemoved.count == 1
        setKeywordError(.notChanged(added: allAdded, removed: allRemoved, error), refused: refused)
    }

    /// What Undo in the message does.
    func undoKeywords(in notice: KeywordNotice) {
        if let step = notice.undoStep {
            undo(only: step)
        }
    }

    /// Ends the message about the last change of keywords, unless it is about many photos. That one
    /// took the place of a question, so it stays until the next change, Undo or Dismiss.
    func endKeywordNoticeUnlessAboutMany() {
        if keywordNotice?.isAboutMany == false {
            keywordNotice = nil
        }
    }

    // MARK: - What VoiceOver and the window say

    private func keywordNames(of edit: KeywordEdit) -> [String] {
        let choices = switch edit {
        case .add(let choices, _): choices
        case .remove(let id): [KeywordChoice.existing(id)]
        }
        return choices.compactMap { choice in
            switch choice {
            case .existing(let id):
                return keywordTree?.keyword(id: id)?.name.text ?? keywordTreeReads.lastKnownNames[id]
            case .new:
                guard let keywordTree else { return nil }
                return KeywordOption(choice, in: keywordTree).names.last
            }
        }
    }

    func setKeywordError(_ error: KeywordActionError, refused: RefusedChange? = nil) {
        refusedChanges.set(refused, for: \.keywords)
        keywordError = error
        keywordNotice = nil
        undoReport = nil
        sayProblem(keywordErrorText ?? error.userMessage, about: .keywords)
    }

    func announceKeywords(_ text: String?) {
        if let text {
            say(text)
        }
    }
}
