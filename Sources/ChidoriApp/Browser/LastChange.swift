import Observation
import ChidoriDomain

/// What Edit > Repeat can do again. Only what the user gave to photos is here, never what he took away.
enum RepeatableChange {
    case label(Label)
    case rating(Rating)
    case keywords(KeywordsToRepeat)
}

/// Keywords that the user added to photos at once, as he asked for them, whatever the photos had already.
///
/// An object, because only the catalog knows what some keys add: what a typed text means, whether ⇧K adds
/// or removes, and what the active photo has. Until then, whoever wants to repeat it keeps this and looks
/// again once it is that one's turn.
@MainActor
@Observable
final class KeywordsToRepeat {
    /// Nil until they are known, and for good if nothing was added.
    private(set) var keywords: [ChosenKeyword]?
    /// Whether it turned out that nothing is added, such as because chidori had to ask first.
    private(set) var cameToNothing = false
    /// What was asked for before. It counts again if this comes to nothing.
    @ObservationIgnored fileprivate var before: RepeatableChange?

    fileprivate init(before: RepeatableChange?) { self.before = before }

    /// - Parameter tree: The keywords that the user knew of.
    func set(_ choices: [KeywordChoice], in tree: KeywordTree?) {
        var known: Set<KeywordChoice> = []
        set(choices.filter { known.insert($0).inserted }.map { ChosenKeyword($0, in: tree) })
    }

    func set(_ keywords: [ChosenKeyword]) {
        self.keywords = keywords
        before = nil
    }

    /// Call it when the change is over. It does nothing if the keywords are known.
    func end() {
        if keywords == nil {
            cameToNothing = true
        }
    }

    fileprivate func noteIDs(in tree: KeywordTree, except deletedIDs: Set<Int64>) {
        keywords = keywords?.map { keyword in
            // One that undo took away has another ID once it was created again.
            guard keyword.id.map({ tree.keyword(id: $0) == nil && !deletedIDs.contains($0) }) ?? true,
                  let id = tree.id(of: keyword.choice) else {
                return keyword
            }
            var keyword = keyword
            keyword.id = id
            return keyword
        }
    }
}

/// What the user gave to photos last: a label, a rating or keywords. It remembers what he asked for, not
/// what changed, so it stays the same after an undo. Nothing is saved when chidori quits.
///
/// It also counts the labels for folders, which can't be repeated or undone, so that Edit > Undo can say
/// when it is about photos although a folder got a label since. They are here because `AppModel` mustn't
/// store more values (decision 0028).
@MainActor
@Observable
final class LastChange {
    private var newest: RepeatableChange?
    /// The keywords that the user deleted, so they mustn't be created again. Undo gives them their old
    /// IDs back, and no other keyword ever gets those.
    private var deletedIDs: Set<Int64> = []
    /// How many labels the user has chosen for folders. Each change to photos remembers how many
    /// there were (`UndoHistory`).
    @ObservationIgnored private(set) var folderLabelCount = 0
    /// Which of them a folder got last.
    private(set) var newestFolderLabel = 0

    var change: RepeatableChange? {
        var change = newest
        while case .keywords(let added)? = change, added.cameToNothing {
            change = added.before
        }
        return change
    }

    // MARK: - What the user asks for

    /// Nil takes a label away, which isn't repeated.
    func note(_ label: Label?) {
        if let label {
            newest = .label(label)
        }
    }

    func note(_ rating: Rating) {
        if rating != .unrated {
            newest = .rating(rating)
        }
    }

    /// The user asks for these once more, such as for the photos that a refused change left.
    func note(_ added: KeywordsToRepeat) { newest = .keywords(added) }

    /// The user adds keywords that are only known later.
    func startAdding() -> KeywordsToRepeat {
        let added = KeywordsToRepeat(before: change)
        newest = .keywords(added)
        return added
    }

    func noteAdding(_ choices: [KeywordChoice], in tree: KeywordTree?) -> KeywordsToRepeat {
        let added = startAdding()
        added.set(choices, in: tree)
        return added
    }

    // MARK: - What happens meanwhile

    /// - Parameter restored: Those that are back, because the user undid that he deleted them.
    func noteDeletedKeywords(_ ids: Set<Int64>, restored: Set<Int64>) {
        deletedIDs = deletedIDs.union(ids).subtracting(restored)
    }

    /// Notes the IDs of those that exist by now, so that they are still found under another name.
    func noteIDs(of added: KeywordsToRepeat, in tree: KeywordTree) { added.noteIDs(in: tree, except: deletedIDs) }

    func startLabelingFolders() { folderLabelCount += 1 }
    func foldersGotLabel() { newestFolderLabel = folderLabelCount }

    // MARK: - What is repeated

    /// All but those that the user deleted since.
    func keywords(of added: KeywordsToRepeat) -> [ChosenKeyword] {
        (added.keywords ?? []).filter { $0.id.map { !deletedIDs.contains($0) } ?? true }
    }

    /// Without those that are gone for another reason, too.
    func options(of added: KeywordsToRepeat, in tree: KeywordTree) -> [KeywordOption] {
        keywords(of: added).compactMap { $0.option(in: tree) }
    }

    /// What it is, such as "Add Rome, Harbor". Nil if there is nothing to repeat, and empty while nobody
    /// knows yet which keywords it is.
    func name(in tree: KeywordTree?, labels: ColorLabelText) -> String? {
        switch change {
        case nil:
            return nil
        case .label(let label)?:
            return UndoText.name(.setLabel(label), labels: labels)
        case .rating(let rating)?:
            return RepeatText.name(rating)
        case .keywords(let added)?:
            guard added.keywords != nil, let tree else {
                return ""
            }
            let options = options(of: added, in: tree)
            return options.isEmpty ? nil : RepeatText.name(adding: options, in: tree)
        }
    }
}

/// What Edit > Repeat is called.
enum RepeatText {
    /// A menu that is wider covers the photos.
    private static let limit = 50

    /// - Parameter name: What it does again. Nil or empty if the title can't say it.
    static func title(_ name: String?) -> String {
        guard let name, !name.isEmpty else {
            return "Repeat"
        }
        let short = name.count <= limit
            ? name : name.prefix(limit).trimmingCharacters(in: [" ", ","]) + "…"
        // Quotes inside of quotes are single ones, as after Undo.
        return "Repeat “\(short.replacing("“", with: "‘").replacing("”", with: "’"))”"
    }

    static func name(_ rating: Rating) -> String {
        switch rating {
        case .unrated, .rejected: UndoText.name(.rate(rating), labels: .colors)
        case .stars(.one): "Set 1 Star"
        case .stars(let stars): "Set \(stars.rawValue) Stars"
        }
    }

    /// Only if another keyword has the same name, one stands after those it is in, as in the rows.
    static func name(adding options: [KeywordOption], in tree: KeywordTree) -> String {
        let names = options.map { option in
            let id = tree.id(of: option.choice)
            let hasNamesake = tree.names(of: option.choice).last.map { name in
                tree.keywords(named: name).contains { $0.id != id }
            } ?? false
            return hasNamesake ? option.path : option.names.last ?? ""
        }
        return "Add \(names.joined(separator: ", "))"
    }
}
