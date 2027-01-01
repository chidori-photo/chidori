import Foundation
import ChidoriDomain
import ChidoriServices

/// The keywords of some photos, as the panel on the right shows them.
struct SelectionKeywords: Equatable, Sendable {
    struct Entry: Identifiable, Equatable, Sendable {
        /// The keyword's ID.
        let id: Int64
        /// Its name after those of the keywords it is in.
        let names: [String]
        /// The same as `Italy > Rome`.
        let path: String
        /// How many of the photos have it, out of `total`. 0 if it is only on files that can't
        /// get keywords, beside photos that could.
        let count: Int
    }

    /// The photos these are the keywords of.
    let itemIDs: Set<Int64>
    /// How many files among them can't get keywords.
    let otherCount: Int
    /// Whether any of them can.
    let canAdd: Bool
    /// Sorted by path. Nil if the catalog couldn't be read.
    let entries: [Entry]?
    /// Why not, for the message if the user clicks a box in the Keyword List.
    let problem: KeywordActionError?

    /// What "all" means: the photos and videos that can get keywords, so that adding one
    /// always ends with all of them having it. Only if there are none, it is all files.
    var total: Int { canAdd ? itemIDs.count - otherCount : itemIDs.count }

    init(itemIDs: Set<Int64>, counts: KeywordCounts, tree: KeywordTree) {
        self.itemIDs = itemIDs
        otherCount = counts.otherCount
        canAdd = !counts.noneCanGetKeywords
        let counted = canAdd ? counts.onPhotos : counts.onOthers
        entries = counts.onAll.keys.map { id in
            let names = tree.path(of: id).map(\.name.text)
            return Entry(id: id, names: names, path: names.joined(separator: " > "), count: counted[id] ?? 0)
        }
        // `localizedStandardCompare` sorts names as Finder does.
        .sorted {
            let order = $0.path.localizedStandardCompare($1.path)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        problem = nil
    }

    init(notReadFor itemIDs: Set<Int64>, because error: any Error) {
        self.itemIDs = itemIDs
        otherCount = 0
        canAdd = true
        entries = nil
        problem = KeywordActionError(catalogProblem: error)
    }
}

/// What one read for the panel returns.
struct KeywordRead: Sendable {
    let shown: SelectionKeywords
    /// All keywords, if they had to be read as well.
    let tree: KeywordTree?
    /// The `keywordRevision` that they are from.
    var revision = 0

    /// Reads the keywords of these photos.
    ///
    /// - Parameter known: All keywords, unless the user has changed some since. They are read
    ///   again only then, or if a photo has one that isn't known yet.
    static func read(
        _ itemIDs: Set<Int64>, known: KeywordTree?, revision: Int, from keywords: PhotoKeywords
    ) -> KeywordRead {
        do {
            // More can't get a keyword, and reading them would hold up the next selection.
            let counts = itemIDs.isEmpty || itemIDs.count > AppModel.labelLimit
                ? KeywordCounts() : try keywords.counts(ofSelection: itemIDs)
            if let known, counts.onAll.keys.allSatisfy({ known.keyword(id: $0) != nil }) {
                return KeywordRead(
                    shown: SelectionKeywords(itemIDs: itemIDs, counts: counts, tree: known), tree: nil, revision: revision)
            }
            let tree = try keywords.all()
            return KeywordRead(
                shown: SelectionKeywords(itemIDs: itemIDs, counts: counts, tree: tree), tree: tree, revision: revision)
        } catch {
            return KeywordRead(
                shown: SelectionKeywords(notReadFor: itemIDs, because: error), tree: nil, revision: revision)
        }
    }
}

/// What the panel says.
enum KeywordText {
    static let nothingSelected = "No photo selected"
    static let noKeywords = "No keywords"
    /// What VoiceOver says of a photo with a badge.
    static let hasKeywords = "has keywords"

    /// - Parameter paths: Empty while they aren't known.
    static func badgeTooltip(_ paths: [String]) -> String {
        paths.isEmpty ? "Has keywords" : "Keywords: \(paths.joined(separator: ", "))"
    }

    /// In the section Recent Keywords. What is added now isn't there before other photos are
    /// selected.
    static let noRecentKeywords = "Keywords you add appear here for the next photos."
    static let notRead = "Couldn't read the keywords."
    static let selectFirst = "Select a photo or video first."
    /// Why the user can't add any. The same words wherever that is off.
    static let cantGetKeywords = "Files that chidori can't show can't get keywords."
    static let fieldName = "Add Keywords"

    /// The title of the menu item that goes to the field. A single photo goes without saying.
    ///
    /// - Parameters:
    ///   - photoCount: Nil if it isn't known.
    ///   - selectsFirst: Whether it selects the photo, which isn't selected yet. That replaces
    ///     the selection for good, so the title says it.
    static func addTitle(for photoCount: Int?, selectsFirst: Bool = false) -> String {
        guard !selectsFirst else {
            return "Select and \(fieldName)…"
        }
        guard let photoCount, photoCount > 1 else {
            return "\(fieldName)…"
        }
        return "\(fieldName) to \(photoCount.formatted()) Photos…"
    }

    /// The title of the item that gives the others the keywords of the active photo.
    ///
    /// - Parameter count: How many others can get them. Nil if it isn't known.
    static func ofActivePhotoTitle(others count: Int?) -> String {
        let title = "Add Keywords of Active Photo"
        return count.map { "\(title) to \($0 == 1 ? "1 Other" : "\($0.formatted()) Others")" } ?? title
    }

    // Why it is gray, or did nothing.
    static let onlyActiveSelected = "Select more photos. They get the keywords that the active one has."
    static let activeHasNone = "The active photo has no keywords."

    static let fieldHelp = "Separate keywords with commas. Italy > Rome puts Rome inside Italy."
    static let listFieldName = "Find Keywords"
    static func listFieldHelp(offersFilter: Bool) -> String {
        "The arrow keys go through the keywords. Return adds one or removes it"
            + (offersFilter ? ", Option-Return filters by it." : ".")
    }
    static let noneExist = "There are no keywords yet."
    static let noneFound = "No keyword has this in its name."
    /// If only keywords that are chosen already have it.
    static let noOtherFound = "No other keyword has this in its name."
    static let finderHelp = "The arrow keys go through the keywords. Return chooses one, Escape closes the list."
    static let tooMany = "Too many photos and videos are selected to show or change their keywords. Select at most \(AppModel.labelLimit.formatted())."

    static func photos(_ count: Int) -> String {
        count == 1 ? "1 photo or video" : "\(count.formatted()) photos and videos"
    }

    /// The number of a keyword in the Keyword List, in words. The open folder can have fewer.
    static func inLibrary(_ count: Int) -> String { "\(photos(count)) in the whole library" }

    /// For the name and the number in a row of the Keyword List, which can cut off the name.
    static func tooltip(for row: KeywordListRow, count: Int?) -> String {
        [row.path, count.map(inLibrary)].compactMap(\.self).joined(separator: "\n")
    }

    /// - Parameter others: How many of them are unsupported files, which aren't photos or videos.
    static func photos(_ count: Int, others: Int) -> String { others == 0 ? photos(count) : files(count) }

    static func quoted(_ names: [String]) -> String {
        names.map { "“\($0)”" }.formatted(.list(type: .and))
    }

    /// The name of a single keyword, or how many there are.
    static func list(_ names: [String]) -> String {
        names.count == 1 ? "“\(names[0])”" : "\(names.count.formatted()) keywords"
    }

    // Keys are written in words, because VoiceOver doesn't read the symbols well.
    static let chooseFieldName = "Keyword for Shift-K"
    static let chooseHelp = "Shift-K gives this keyword to the selected photos, or takes it away if all have it. Escape cancels."
    static let chooseOne = "Choose a single keyword."

    static func chosen(_ option: KeywordOption) -> String { "Shift-K adds or removes \(spoken(option))" }

    static func question(_ typed: String) -> String {
        "“\(typed)” exists in several places. Pick one."
    }

    static let askedAgain = "The keywords have changed. Answer again."

    /// For a path that would create a keyword whose name exists elsewhere.
    ///
    /// - Parameters:
    ///   - paths: Of the keywords that have the name, each from the top.
    ///   - canMove: Whether any of them can be moved there, or nil if that isn't the question.
    ///   - isMovedAlready: Whether the same text already moves one of them.
    static func existsElsewhere(_ paths: [[String]], moving canMove: Bool?, isMovedAlready: Bool) -> String {
        let name = paths.first?.last ?? ""
        let isOne = paths.count == 1
        let parents = paths.first?.dropLast().joined(separator: " > ") ?? ""
        let place = !isOne ? "in several places" : parents.isEmpty ? "at the top" : "in “\(parents)”"
        let question = switch canMove {
        case true?: isOne ? "Move it, or create a second one?" : "Move one of them, or create another one?"
        case false?:
            (isMovedAlready ? "The same text already moves \(isOne ? "it there" : "one of them")." : "It can't be moved there, because that is inside it.")
                + " Create \(isOne ? "a second" : "another") one?"
        case nil: isOne ? "Choose it, or a new one?" : "Choose one of them, or a new one?"
        }
        return "“\(name)” already exists \(place). \(question)"
    }

    /// What comes along when a keyword is moved.
    ///
    /// - Parameter size: Nil if that isn't known.
    static func comesAlong(_ size: KeywordDeletionSize?) -> String {
        guard let size else {
            return "All its photos and videos go with it"
        }
        let inside = switch size.keywordCount - 1 {
        case ...0: ""
        case 1: "1 keyword inside it"
        case let count: "\(count.formatted()) keywords inside it"
        }
        return switch (inside.isEmpty, size.photoCount) {
        case (true, 0): "It has no photos or videos"
        case (true, 1): "Its 1 photo or video goes with it"
        case (true, let count): "Its \(photos(count)) go with it"
        case (false, 0): "\(inside) \(size.keywordCount == 2 ? "goes" : "go") with it, but no photos or videos"
        case (false, let count): "\(inside) and \(photos(count)) go with it"
        }
    }

    /// Below the answers to a question, if not every keyword with the name is among them.
    static func notOffered(_ count: Int) -> String {
        "\(count.formatted()) more. To use \(count == 1 ? "it" : "one of them") where it is, type its full path."
    }

    /// What an answer moves, as in `“Japan” into “Travel”`.
    static func move(_ option: KeywordQuestions.Option) -> String {
        "“\(option.keyword.names.last ?? "")” into “\(option.target?.path ?? "")”"
    }

    static func hidden(_ count: Int) -> String {
        "\(count.formatted()) more. Type more letters to find them."
    }

    /// What VoiceOver says about the suggestions while the user types.
    static func spoken(_ suggestions: KeywordSuggestions, for photoCount: Int) -> String {
        let count = suggestions.options.count + suggestions.hiddenCount
        return (count == 1 ? "1 suggestion" : "\(count.formatted()) suggestions")
            + (suggestions.new.isEmpty ? "" : ", new keyword")
            + (suggestions.present.isEmpty ? "" : ". \(alreadyThere(suggestions.present.map(\.path), on: photoCount))")
    }

    /// Says that adding these would change nothing.
    static func alreadyThere(_ names: [String], on photoCount: Int) -> String {
        "\(photoCount == 1 ? "Already has" : "All of them already have") \(list(names))"
    }

    /// Why Return doesn't take the suggestion that the arrow keys chose.
    static let suggestionsChanged = "The suggestions have changed. Choose again."

    /// Stands above the keywords of several photos.
    static func keywords(of shown: SelectionKeywords) -> String {
        guard shown.canAdd else {
            return "Keywords of \(files(shown.total))"
        }
        let others = switch shown.otherCount {
        case 0: ""
        case 1: ". 1 other file can't get any."
        case let count: ". \(count.formatted()) other files can't get any."
        }
        return "Keywords of \(photos(shown.total))\(others)"
    }

    /// Unsupported files aren't photos or videos.
    static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count.formatted()) files" }

    /// Says that a keyword doesn't reach the files that can't get any, as undo says what it
    /// leaves out. Without the period at the end.
    ///
    /// - Parameter isDone: False in the question before a rating.
    static func leftOut(_ count: Int, isDone: Bool = true) -> String {
        count == 1
            ? "1 file \(isDone ? "was" : "is") left out, because chidori can't show it"
            : "\(files(count)) \(isDone ? "were" : "are") left out, because chidori can't show them"
    }

    /// What VoiceOver reads for a keyword to choose.
    static func spoken(_ option: KeywordOption) -> String {
        option.isNew ? "New keyword \(option.path)" : option.path
    }

    /// What VoiceOver reads for an answer.
    static func spoken(_ option: KeywordQuestions.Option) -> String {
        guard let target = option.target else {
            return if case .create = option.answer {
                "\(createAnother(option)): \(option.path)"
            } else {
                spoken(option.keyword)
            }
        }
        let move = "Move \(option.path) into \(newKeyword(target))\(target.path)"
        return "\(move). \(comesAlong(option.size))"
    }

    static func createAnother(_ option: KeywordQuestions.Option) -> String {
        "Create \(option.isAnother ? "another" : "a second") one"
    }

    /// Stands before a keyword that is created for that.
    static func newKeyword(_ target: KeywordOption) -> String { target.isNew ? "the new keyword " : "" }

    /// Why typed text can't be added.
    static func problem(_ error: KeywordTextError?) -> String {
        switch error {
        case .incompletePath, .emptyName: "A name is missing next to “>”."
        case .forbiddenCharacter(let character): "A keyword can't contain “\(character)”."
        case nil: "This can't be a keyword."
        }
    }

    static let renameFieldName = "New Name of the Keyword"
    static let renameHelp = "Return renames the keyword on all photos. Escape cancels."

    /// Why a keyword can't have the name that was typed for it.
    ///
    /// - Parameter parent: The name of the keyword that it is in.
    static func renameProblem(_ error: any Error, inside parent: String?) -> String {
        switch error {
        case KeywordTextError.emptyName: "A keyword needs a name."
        case let error as KeywordTextError: problem(error)
        case CatalogError.keywordNameTaken:
            "Another keyword \(parent.map { "in “\($0)”" } ?? "at the top") has this name."
        default: KeywordActionError(catalogProblem: error).userMessage
        }
    }

    /// - Parameter highlighted: What is said about the keyword that is highlighted afterwards.
    static func renamed(_ rename: KeywordRename, highlighted: String?) -> String {
        said("Renamed “\(rename.before.text)” to “\(rename.after.text)”", highlighted)
    }

    /// A message, and what is said about the keyword that is highlighted now.
    static func said(_ message: String, _ highlighted: String?) -> String {
        highlighted.map { "\(message). \($0)" } ?? message
    }

    /// - Parameter highlighted: What is said about the keyword that is highlighted afterwards.
    static func deleted(_ change: KeywordChange, highlighted: String?) -> String {
        // The first one is the one that the others were in.
        let name = change.deletedKeywords.first?.name.text ?? ""
        let message = switch change.deletedKeywords.count - 1 {
        case ...0: "Deleted “\(name)”"
        case 1: "Deleted “\(name)” with 1 keyword inside it"
        case let count: "Deleted “\(name)” with \(count.formatted()) keywords inside it"
        }
        return said(message, highlighted)
    }

    /// What a message and VoiceOver say after a change.
    ///
    /// - Parameters:
    ///   - count: How many files were selected.
    ///   - unseenCount: How many of the photos that got a keyword weren't in view.
    static func changed(
        _ names: [String], change: KeywordChange, of count: Int, notInView unseenCount: Int
    ) -> String {
        let done = switch (change.kind, change.photos.count) {
        case (.added, 0) where change.isEmpty:
            "Nothing changed, because \(count - change.leftOutCount == 1 ? "it already has" : "all of them already have") \(names.count > 1 ? "all " : "")\(list(names))"
        // Something was moved, which is said before this.
        case (.added, 0): alreadyThere(names, on: count - change.leftOutCount)
        case (.added, let changed):
            "\(photos(changed)) got \(given(names, change))" + notInView(unseenCount, of: changed)
        case (.removed, 0):
            "Nothing changed, because \(count == 1 ? "it doesn't have" : "none of them has") \(list(names))"
        case (.removed, let changed): "Removed \(list(names)) from \(photos(changed, others: change.otherCount))"
        }
        return change.leftOutCount == 0 ? done : "\(done). \(leftOut(change.leftOutCount))"
    }

    /// What the photos got. Some can have had a part of the keywords before, so a number that isn't
    /// true for each of them is the largest.
    private static func given(_ names: [String], _ change: KeywordChange) -> String {
        let counts = change.photos.map(\.keywordIDs.count)
        guard names.count > 1, let least = counts.min(), let most = counts.max() else {
            return list(names)
        }
        return "\(least == most ? "" : "up to ")\(most == 1 ? "1 keyword" : "\(most.formatted()) keywords")"
    }

    private static func notInView(_ unseen: Int, of count: Int) -> String {
        switch unseen {
        case 0: ""
        case count: count == 1 ? ". It wasn't in view" : ". None of them was in view"
        case 1: ". 1 of them wasn't in view"
        default: ". \(unseen.formatted()) of them weren't in view"
        }
    }

    static func remove(_ entry: SelectionKeywords.Entry) -> String { "Remove \(entry.path)" }

    /// The name of a keyword in the title of a menu item, or nil if there is none with this ID.
    /// Only if another one has the same name, it stands after those it is in, as in the rows.
    static func titleName(of id: Int64, in tree: KeywordTree?) -> String? {
        guard let tree, let name = tree.keyword(id: id)?.name else {
            return nil
        }
        return tree.keywords(named: name).count > 1 ? FilterText.keyword(id, in: tree) : name.text
    }

    // The menu bar and the context menu have the same titles.
    static func rename(_ name: String) -> String { "Rename “\(name)”…" }
    static func moveTitle(_ name: String) -> String { "Move “\(name)”…" }
    static func delete(_ name: String) -> String { "Delete “\(name)”…" }

    /// The title of the item that adds a keyword or takes it away.
    ///
    /// - Parameter count: How many photos it is about. A single one goes without saying.
    static func change(_ name: String, isRemoving: Bool, of count: Int) -> String {
        let photos = count > 1 ? " \(isRemoving ? "from" : "to") \(count.formatted()) Photos" : ""
        return "\(isRemoving ? "Remove" : "Add") “\(name)”\(photos)"
    }

    /// What VoiceOver reads instead of the state of a box in the Keyword List while nobody knows it.
    static let notKnown = "not known"

    // Why a box in the Keyword List and an item of a keyword's context menu are off for the moment.
    static let stillReading = "chidori is still reading the keywords of the selected photos."
    static let stillChanging = "An earlier change to the photos isn't finished yet."

    static func complete(_ entry: SelectionKeywords.Entry, _ total: Int) -> String {
        total == 1 ? "Add \(entry.path)" : "Add \(entry.path) to All \(total.formatted())"
    }

    /// With a keyword, or nil if all have it. The same as `spoken` says, in as few words as the
    /// panel has room for.
    static func share(_ count: Int, of total: Int) -> String? {
        switch count {
        case total: nil
        // The line above calls the files that can't get any "other files".
        case 0: "Only on other files"
        default: "\(count.formatted()) of \(total.formatted())"
        }
    }

    /// What VoiceOver reads for a keyword.
    static func spoken(_ entry: SelectionKeywords.Entry, in shown: SelectionKeywords) -> String {
        let total = shown.total
        guard entry.count > 0 else {
            return "\(entry.path), only on files that chidori can't show"
        }
        guard total > 1 else {
            return entry.path
        }
        let all = "\(total.formatted()) \(shown.canAdd ? "photos and videos" : "files")"
        return entry.count == total
            ? "\(entry.path), on all \(all)" : "\(entry.path), on \(entry.count.formatted()) of \(all)"
    }
}

/// The panel on the right and the keywords in it.
extension AppModel {
    /// The photos that the panel is about, in the grid and in Loupe view.
    var itemsForKeywords: Set<Int64> { selection.itemIDs }

    /// The keywords of `itemsForKeywords`, or nil while they are being read. Those of
    /// the photos before are never shown for others.
    var shownKeywords: SelectionKeywords? {
        selectionKeywords.flatMap { $0.itemIDs == itemsForKeywords ? $0 : nil }
    }

    /// How many photos "all" means for the keywords, as far as it is known.
    var keywordPhotoCount: Int { shownKeywords?.total ?? itemsForKeywords.count }

    /// Whether nothing that is selected can get keywords, as far as the window knows. That only
    /// turns buttons and the field off. A key asks the catalog, which can know better by then.
    var cannotGetKeywords: Bool {
        // Only the panel reads the keywords again after a refresh, so they count while it is there.
        if showsRightPanel, let shownKeywords, shownKeywords.entries != nil {
            return !shownKeywords.canAdd
        }
        let itemIDs = itemsForKeywords
        guard !itemIDs.isEmpty, let items = folderContents?.loadedItems else {
            return false
        }
        // Ends at the first photo, or the first one that isn't loaded.
        return itemIDs.allSatisfy { items[$0]?.canGetKeywords == false }
    }

    /// Whether the buttons that add keywords are enabled.
    var enablesAddingKeywords: Bool { enablesPhotoChanges && !cannotGetKeywords }

    /// Reads the keywords of these photos, if the panel is still about them.
    ///
    /// The panel calls this for each new selection and cancels the call before. A read
    /// that has started can't be interrupted, and a huge selection takes a second or
    /// more. So only one runs at a time, and of those that wait only the newest starts.
    /// Otherwise going through photos quickly would keep the catalog busy.
    func readKeywords(of itemIDs: Set<Int64>) async {
        _ = await keywordRead?.value
        // Joins the one read after a change, which often still runs when the panel asks. If that
        // read failed, the one below tries again.
        if keywordTreeReads.revision != keywordRevision {
            await readKeywordTree(force: false)
        }
        guard !Task.isCancelled, itemIDs == itemsForKeywords,
              let keywords = environment?.photoKeywords else {
            return
        }
        let revision = keywordRevision
        let known = upToDateKeywordTree
        let read = Task.detached(priority: .userInitiated) {
            KeywordRead.read(itemIDs, known: known, revision: revision, from: keywords)
        }
        keywordRead = read
        let result = await read.value
        showKeywords(result, from: read)
        // Now and not when a box is clicked: a check may have found the catalog sound by then.
        if result.shown.problem == .catalogDamaged {
            await noteDamage(in: CatalogError.damaged)
        }
    }

    private var upToDateKeywordTree: KeywordTree? { keywordTreeReads.revision == keywordRevision ? keywordTree : nil }

    /// The keywords of one photo as `Italy > Rome`, for the tooltip of its badge. Nil if the catalog
    /// couldn't be read.
    func keywordPaths(ofItem itemID: Int64) async -> [String]? {
        guard let keywords = environment?.photoKeywords else {
            return nil
        }
        // As for the panel: with the mouse on a badge, a change of keywords asks at once.
        if keywordTreeReads.revision != keywordRevision {
            await readKeywordTree(force: false)
        }
        let (known, revision) = (upToDateKeywordTree, keywordRevision)
        return await Task.detached(priority: .userInitiated) {
            KeywordRead.read([itemID], known: known, revision: revision, from: keywords).shown.entries?.map(\.path)
        }.value
    }

    /// Shows what a read found. If the selection is another one by now, `shownKeywords`
    /// leaves it out.
    func showKeywords(_ result: KeywordRead, from read: Task<KeywordRead, Never>) {
        // A newer read has begun. What this one found may be from before a change.
        guard keywordRead == read else {
            return
        }
        selectionKeywordsRevision = result.revision
        selectionKeywords = result.shown
        if let tree = result.tree {
            keepKeywordTree(tree, from: result.revision)
        }
    }

    func keepKeywordTree(_ tree: KeywordTree, from revision: Int) {
        // A slow read from before a change must not replace a newer tree.
        guard revision == keywordRevision else {
            return
        }
        if let previous = keywordTree, previous != tree {
            for keyword in previous.keywords where tree.keyword(id: keyword.id) == nil {
                keywordTreeReads.lastKnownNames[keyword.id] = keyword.name.text
            }
        }
        if tree != keywordTree {
            keywordTree = tree
        }
        keywordTreeReads.revision = revision
        keywordList.couldNotRead = false
    }

    /// Whether the user can see the keywords of the selection.
    var showsKeywording: Bool { showsRightPanel && expandsKeywording }

    /// What its menu item and its button in the toolbar are called.
    var rightPanelTitle: String { showsRightPanel ? "Hide Right Panel" : "Show Right Panel" }

    /// Gives the keyboard to the field for adding keywords, and shows it if it is hidden.
    ///
    /// If it is off, the keyboard stays where it is, because no key would do anything there. The
    /// panel then reads the files again, and turns the field on if one can get keywords by now.
    func goToKeywordField() {
        keywordEntry.stopChoosing()
        guard !cannotGetKeywords else {
            openKeywording()
            keywordRetries += 1
            announceKeywords(KeywordText.cantGetKeywords)
            return
        }
        showKeywordField()
    }

    /// What the item for keywords in a context menu does. The field is about the selection, so a photo
    /// that isn't selected has to be first. If it is gone by now, nothing changes: the field
    /// would be about other photos.
    func addKeywords(to photos: PhotosInMenu, selecting select: (Int64) -> Void) {
        if !photos.areSelected, let itemID = photos.selection.activeID {
            guard shows(itemID, as: photos.clicked) else {
                setKeywordError(.itemMoved)
                return
            }
            select(itemID)
        }
        goToKeywordField()
    }

    func showKeywordField() {
        openKeywording()
        keywordField.takeKeyboard()
    }

    /// Shows the section Keywording. The keyboard stays where it is.
    func openKeywording() {
        if !showsRightPanel {
            toggleRightPanel()
        }
        expandsKeywording = true
        keywordFieldRequest += 1
    }

    /// Once the field is off, the keys would do nothing in it.
    func leaveKeywordFieldThatIsOff() {
        panels?.focusPhotos()
        announceKeywords(KeywordText.cantGetKeywords)
    }

    /// What F8, the menu item and the button in the toolbar do.
    func toggleRightPanel() {
        if showsRightPanel {
            panels?.rightPanelWillHide()
        }
        showsRightPanel.toggle()
    }
}
