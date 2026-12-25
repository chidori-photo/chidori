import ChidoriDomain

/// A keyword to choose from a list: one that exists, or a new one.
struct KeywordOption: Identifiable, Equatable, Sendable {
    let choice: KeywordChoice
    /// Its name after those of the keywords it is in, from the top.
    let names: [String]

    /// - Parameter moves: What is moved before. The names are those after that.
    init(_ choice: KeywordChoice, in tree: KeywordTree, after moves: [KeywordMove] = []) {
        self.choice = choice
        names = tree.names(of: choice, after: moves).map(\.text)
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
    /// The keywords with the whole name that was typed that aren't offered, because all of the
    /// photos have them.
    let present: [KeywordOption]

    var isEmpty: Bool { options.isEmpty && hiddenCount == 0 && new.isEmpty && present.isEmpty }

    /// - Parameters:
    ///   - marks: What the photos have that get the keywords, if it is known. Adding what all of
    ///     them have would do nothing.
    ///   - isOutdated: Whether the marks are from before a change. Then nothing is claimed about
    ///     the photos, but the rows don't come and go with each change.
    init(for text: String, in tree: KeywordTree, marks: KeywordMarks?, isOutdated: Bool) {
        let found = tree.suggestions(for: text)
        let last = try? KeywordPath.list(in: KeywordPath.splittingLastPart(of: text).last).first
        var offered: [Keyword] = []
        var present: [KeywordOption] = []
        for keyword in found {
            if marks?.mark(of: keyword.id) != .onAll {
                offered.append(keyword)
            } else if !isOutdated, keyword.name.canonicalText == last?.names.last?.canonicalText {
                present.append(KeywordOption(.existing(keyword.id), in: tree))
            }
        }
        self.present = present
        var options = offered.prefix(Self.limit).map { KeywordOption(.existing($0.id), in: tree) }
        hiddenCount = offered.count - options.count
        // A name alone means the keyword that has it. So a second one with this name, at
        // the top, is a choice of its own (decision 0021, section 5).
        if let path = last, path.rest.isEmpty {
            let namesakes = found.filter { $0.name.canonicalText == path.first.canonicalText }
            if !namesakes.isEmpty, namesakes.allSatisfy({ $0.parentID != nil }) {
                options.append(KeywordOption(.new(path, inside: nil), in: tree))
            }
        }
        self.options = options
        var new: [KeywordOption] = []
        // While something has to be asked, nobody knows yet what is new.
        for choice in tree.read((try? KeywordPath.list(in: text)) ?? []).parts.compactMap(\.self) {
            let option = KeywordOption(choice, in: tree)
            if option.isNew, !new.contains(option) {
                new.append(option)
            }
        }
        self.new = new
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
    var showsSuggestions = false {
        didSet {
            // Nobody can see anymore which one Return would take.
            if !showsSuggestions {
                highlighted = nil
            }
        }
    }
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
