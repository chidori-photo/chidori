import ChidoriDomain

/// A keyword to choose from a list: one that exists, or a new one.
struct KeywordOption: Identifiable, Equatable, Sendable {
    let choice: KeywordChoice
    /// Its name after those of the keywords it is in, from the top.
    let names: [String]

    init(_ choice: KeywordChoice, in tree: KeywordTree) {
        self.choice = choice
        names = switch choice {
        case .existing(let id):
            tree.path(of: id).map(\.name.text)
        case .new(let path, let parentID):
            (parentID.map(tree.path) ?? []).map(\.name.text) + path.names.map(\.text)
        }
    }

    var id: KeywordChoice { choice }
    var path: String { names.joined(separator: " > ") }

    var isNew: Bool {
        if case .new = choice { true } else { false }
    }
}

/// What the field offers for the text in it. It comes from the keywords in memory.
struct KeywordSuggestions: Equatable, Sendable {
    /// More than this wouldn't be read, and typing another letter is faster.
    static let limit = 8

    /// For the last part of the text.
    let options: [KeywordOption]
    /// How many others there are.
    let hiddenCount: Int
    /// The keywords that the text would create as it stands.
    let new: [KeywordOption]

    init(for text: String, in tree: KeywordTree) {
        let found = tree.suggestions(for: text)
        var options = found.prefix(Self.limit).map { KeywordOption(.existing($0.id), in: tree) }
        hiddenCount = found.count - options.count
        // A name alone means the keyword that has it. So a second one with this name, at
        // the top, is a choice of its own (decision 0021, section 5).
        if let path = try? KeywordPath.list(in: KeywordPath.splittingLastPart(of: text).last).first,
           path.rest.isEmpty {
            let namesakes = found.filter { $0.name.canonicalText == path.first.canonicalText }
            if !namesakes.isEmpty, namesakes.allSatisfy({ $0.parentID != nil }) {
                options.append(KeywordOption(.new(path, inside: nil), in: tree))
            }
        }
        self.options = options
        var new: [KeywordOption] = []
        for case .one(let choice) in tree.matches((try? KeywordPath.list(in: text)) ?? []) {
            let option = KeywordOption(choice, in: tree)
            if option.isNew, !new.contains(option) {
                new.append(option)
            }
        }
        self.new = new
    }
}

/// The names that exist in several places. The user picks a keyword for each of them,
/// and nothing changes before all are picked.
struct KeywordQuestions: Sendable {
    struct Question: Identifiable, Sendable {
        /// Which part of the text it is about.
        let id: Int
        /// The part, such as `Food > Pizza`.
        let typed: String
        let options: [KeywordOption]
        /// The names after the ambiguous one.
        let rest: [KeywordName]
        var picked: KeywordOption?
    }

    let text: KeywordEntry.Typed
    /// Nil while a keyword is chosen for ⇧K, which isn't about photos.
    let photos: PhotosToKeyword?
    private let matches: [KeywordTree.Match]
    private(set) var questions: [Question]

    /// Nil if every part means one keyword.
    init?(_ matches: [KeywordTree.Match], text: KeywordEntry.Typed, photos: PhotosToKeyword?, tree: KeywordTree) {
        self.text = text
        self.photos = photos
        self.matches = matches
        questions = matches.enumerated().compactMap { index, match in
            guard case .several(let choices, let rest) = match else {
                return nil
            }
            let options = choices.map { KeywordOption($0, in: tree) }
            let names = options.prefix(1).compactMap(\.names.last) + rest.map(\.text)
            return Question(id: index, typed: names.joined(separator: " > "), options: options, rest: rest)
        }
        if questions.isEmpty {
            return nil
        }
    }

    /// The names that are ambiguous, as typed.
    var names: [String] { questions.map(\.typed) }

    /// The question that the arrow keys and Return are about.
    var current: Question? { questions.first { $0.picked == nil } }

    mutating func pick(_ option: KeywordOption, for questionID: Int) {
        for index in questions.indices where questions[index].id == questionID {
            questions[index].picked = option
        }
    }

    /// The keywords of all parts, or nil while something is still to be picked.
    var choices: [KeywordChoice]? {
        guard current == nil else {
            return nil
        }
        return matches.enumerated().compactMap { index, match in
            switch match {
            case .one(let choice): choice
            case .several:
                questions.first { $0.id == index }.flatMap { question in
                    question.picked?.choice.followed(by: question.rest)
                }
            }
        }
    }
}

/// What the user typed into the field for adding keywords, and what goes with it.
struct KeywordEntry: Sendable {
    /// A text that the user added, as it was in the field.
    struct Typed: Sendable {
        var text = ""
        /// The option that stands for its last part.
        var taken: KeywordOption?
    }

    /// Another text starts over: what was said about the former one is gone.
    var text = "" {
        didSet {
            guard text != oldValue else {
                return
            }
            showsSuggestions = !text.isEmpty
            highlighted = nil
            taken = nil
            highlightedKeyword = nil
            problem = nil
            questions = nil
        }
    }
    var showsSuggestions = false
    /// The option that Return takes. Nil means the text as typed.
    var highlighted: KeywordOption?
    /// The option that the user took for the last part of the text. The text alone can mean
    /// another keyword, or a new one.
    private(set) var taken: KeywordOption?
    /// The keyword of the selection that Return and the delete key are about, while there
    /// is no text. It counts only for these photos.
    var highlightedKeyword: (id: Int64, itemIDs: Set<Int64>)?
    /// Why the text can't be added.
    var problem: String?
    var questions: KeywordQuestions?
    /// Whether the field is for choosing the keyword of ⇧K instead of adding some.
    private(set) var isChoosing = false
    /// What was in the field before.
    private var textBefore = ""
    private var takenBefore: KeywordOption?

    mutating func startChoosing() {
        guard !isChoosing else {
            return
        }
        let (typed, chosen) = (text, taken)
        self = KeywordEntry()
        isChoosing = true
        textBefore = typed
        takenBefore = chosen
    }

    mutating func stopChoosing() {
        guard isChoosing else {
            return
        }
        let (typed, chosen) = (textBefore, takenBefore)
        self = KeywordEntry()
        text = typed
        taken = chosen
        showsSuggestions = false
    }

    /// Puts the whole name of an option in place of the last part of the text, so that the
    /// text says what Return adds.
    mutating func take(_ option: KeywordOption, after earlier: String) {
        text = earlier.isEmpty ? option.path : "\(earlier) \(option.path)"
        taken = option
    }

    /// Takes the text out of the field, so that the user can type on.
    @discardableResult
    mutating func empty() -> Typed {
        defer { text = "" }
        return Typed(text: text, taken: taken)
    }

    /// Takes a text out again that was put back.
    mutating func remove(_ typed: Typed) {
        if isChoosing {
            if textBefore == typed.text {
                (textBefore, takenBefore) = ("", nil)
            }
        } else if text == typed.text {
            text = ""
        }
    }

    /// Puts a text back, unless there is another one by now. While the field is used to
    /// choose a keyword, the text of what is added waits until that is over.
    ///
    /// - Returns: Whether it is there.
    mutating func putBack(_ typed: Typed, isForChoosing: Bool = false) -> Bool {
        guard isForChoosing == isChoosing else {
            guard isChoosing, textBefore.isEmpty || textBefore == typed.text else {
                return false
            }
            (textBefore, takenBefore) = (typed.text, typed.taken)
            return true
        }
        guard text.isEmpty || text == typed.text else {
            return false
        }
        text = typed.text
        taken = typed.taken
        showsSuggestions = false
        return true
    }
}
