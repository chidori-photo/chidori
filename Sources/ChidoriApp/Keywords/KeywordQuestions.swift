import ChidoriDomain
import ChidoriServices

/// Keywords that the user added at once by typing, with all that is needed to read them again.
struct TypedKeywordText: Sendable {
    let paths: [KeywordPath]
    /// Stands for the last part, if the user chose it from the suggestions.
    let chosen: KeywordOption?
    /// What was in the field.
    let entry: KeywordEntry.Typed
    /// Nil while a keyword is chosen for ⇧K, which isn't about photos.
    fileprivate(set) var photos: PhotosToChange?
    /// Whether `chosen` can create a keyword whose name exists elsewhere by now.
    var asksAboutChosen = false

    /// The part of the text with this number.
    func part(_ index: Int) -> String {
        paths.indices.contains(index) ? paths[index].names.map(\.text).joined(separator: " > ") : chosen?.path ?? ""
    }
}

/// The names in a typed text for which the user has to say what they mean, because they exist
/// in several places, or somewhere else than typed. Nothing changes before all are answered.
struct KeywordQuestions: Sendable {
    /// One answer, as the panel shows it.
    struct Option: Identifiable, Equatable, Sendable {
        let answer: KeywordAnswer
        /// The keyword: where it is, or where it would be if it is new.
        let keyword: KeywordOption
        /// What it would be moved into.
        let target: KeywordOption?
        /// What comes along with it. Nil if it isn't moved, or if an answer before changes it.
        let size: KeywordDeletionSize?
        /// Whether the name would exist more than once.
        let isAnother: Bool

        var id: KeywordAnswer { answer }
        var path: String { keyword.path }
    }

    struct Question: Identifiable, Equatable, Sendable {
        let id: KeywordQuestion.ID
        /// The part that it is about, such as `Food > Pizza`.
        let typed: String
        /// What the user reads.
        let text: String
        let options: [Option]
        /// How many other keywords have the name.
        let hiddenCount: Int
        let picked: Option?

        /// What VoiceOver reads.
        var spoken: String { hiddenCount == 0 ? text : "\(text) \(KeywordText.notOffered(hiddenCount))" }
    }

    private(set) var text: TypedKeywordText
    /// All keywords, as they were when the user was asked.
    let tree: KeywordTree
    /// What comes along with each keyword that could be moved. Read at once, because one answer
    /// can lead to the next question.
    private let sizes: [Int64: KeywordDeletionSize]
    private var answers: [KeywordQuestion.ID: KeywordAnswer]
    private var read: TypedKeywords
    private(set) var questions: [Question]
    /// The option of the current question that Return takes.
    var highlighted: Option?

    /// Reads the keywords from the catalog, so not on the main thread.
    init(
        _ text: TypedKeywordText, from keywords: PhotoKeywords, answers: [KeywordQuestion.ID: KeywordAnswer] = [:]
    ) throws {
        self.text = text
        self.answers = answers
        let tree = try keywords.all()
        self.tree = tree
        read = Self.read(text, in: tree, answers: answers)
        var sizes: [Int64: KeywordDeletionSize] = [:]
        if !read.questions.isEmpty, text.photos != nil {
            for name in text.paths.flatMap(\.rest) {
                // A name can be in thousands of places.
                for case .existing(let id) in Self.offered(tree.keywords(named: name).map { .existing($0.id) }, in: tree)
                where sizes[id] == nil {
                    sizes[id] = try keywords.deletionSize(of: id)
                }
            }
        }
        self.sizes = sizes
        questions = Self.questions(read, text, tree, sizes)
    }

    var photos: PhotosToChange? { text.photos }

    /// The same answers for other photos, or nil to keep only the answers. What the names mean doesn't
    /// depend on those.
    func about(_ photos: PhotosToChange?) -> KeywordQuestions {
        var questions = self
        questions.text.photos = photos
        return questions
    }

    /// The parts of the text that there are questions about, as typed.
    var names: [String] {
        questions.map(\.typed).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// The question that the arrow keys and Return are about.
    var current: Question? { questions.first { $0.picked == nil } }

    /// The answer can lead to another question, or make a later one unnecessary.
    mutating func pick(_ option: Option, for questionID: KeywordQuestion.ID) {
        answers[questionID] = option.answer
        read = Self.read(text, in: tree, answers: answers)
        questions = Self.questions(read, text, tree, sizes)
        highlighted = nil
    }

    /// The answers that move a keyword, in the order in which that happens.
    var moves: [Option] { questions.compactMap(\.picked).filter { $0.target != nil } }

    /// What to do, or nil while something is still to be picked.
    var edit: KeywordEdit? {
        read.choices.map { .add($0, moving: read.moves) }
    }

    /// Whether the user would still read the same, and the answers would do the same.
    ///
    /// - Parameter keywords: The catalog as it is now. Asked in the actor that then makes the
    ///   change, so that nothing comes in between.
    func isStillTrue(in keywords: PhotoKeywords) throws -> Bool {
        let now = try KeywordQuestions(text, from: keywords, answers: answers)
        return now.questions == questions && now.edit == edit
    }

    /// At most as many as there are suggestions. Those at the top come first: their path is just
    /// the name, so typing more can't tell them from the others. So do those that the text creates.
    private static func offered(_ choices: [KeywordChoice], in tree: KeywordTree) -> [KeywordChoice] {
        guard choices.count > KeywordSuggestions.limit else {
            return choices
        }
        let isFirst = choices.map { choice in
            if case .existing(let id) = choice { tree.keyword(id: id)?.parentID == nil } else { true }
        }
        let ranked = choices.indices.filter { isFirst[$0] } + choices.indices.filter { !isFirst[$0] }
        return ranked.prefix(KeywordSuggestions.limit).sorted().map { choices[$0] }
    }

    private static func read(
        _ text: TypedKeywordText, in tree: KeywordTree, answers: [KeywordQuestion.ID: KeywordAnswer]
    ) -> TypedKeywords {
        // Choosing a keyword for ⇧K changes nothing, so it doesn't move one either.
        tree.read(
            text.paths, chosen: text.chosen?.choice, asksAboutChosen: text.asksAboutChosen, answers: answers,
            offersMoves: text.photos != nil)
    }

    private static func questions(
        _ read: TypedKeywords, _ text: TypedKeywordText, _ tree: KeywordTree, _ sizes: [Int64: KeywordDeletionSize]
    ) -> [Question] {
        read.questions.map { question in
            let existing = question.answers.compactMap(\.existing)
            // Only what comes along with these has been counted. If an answer before rules one
            // out, no other takes its place.
            let counted = question.answers.filter { answer in
                if case .move(let move) = answer { sizes[move.keywordID] != nil } else { true }
            }
            let offered = Set(offered(counted.compactMap(\.existing), in: tree))
            // As the answers before leave it.
            func option(_ choice: KeywordChoice) -> KeywordOption {
                KeywordOption(choice, in: tree, after: question.movesBefore)
            }
            let options = question.answers.filter { $0.existing.map(offered.contains) ?? true }.map { answer in
                switch answer {
                case .use(let choice), .create(let choice):
                    Option(
                        answer: answer, keyword: option(choice), target: nil, size: nil,
                        isAnother: question.namesakes.count > 1)
                case .move(let move):
                    Option(
                        answer: answer, keyword: option(.existing(move.keywordID)), target: option(move.target),
                        size: question.changedBefore.contains(move.keywordID) ? nil : sizes[move.keywordID],
                        isAnother: question.namesakes.count > 1)
                }
            }
            let typed = text.part(question.id.part)
            return Question(
                id: question.id, typed: typed,
                text: question.namesakes.isEmpty
                    ? KeywordText.question(typed)
                    : KeywordText.existsElsewhere(
                        question.namesakes.map { option(.existing($0.id)).names },
                        moving: text.photos == nil ? nil : options.contains { $0.target != nil },
                        isMovedAlready: question.movesBefore.contains { move in
                            question.namesakes.contains { $0.id == move.keywordID }
                        }),
                options: options, hiddenCount: existing.count - offered.count,
                picked: options.first { $0.answer == question.answer })
        }
    }
}

private extension KeywordAnswer {
    /// The keyword that it is about, or nil if it creates another one.
    var existing: KeywordChoice? {
        switch self {
        case .use(let choice): choice
        case .move(let move): .existing(move.keywordID)
        case .create: nil
        }
    }
}
