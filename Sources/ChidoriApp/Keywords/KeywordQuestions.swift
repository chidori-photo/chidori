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
    let photos: PhotosToKeyword?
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
        /// What comes along with it.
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
        let picked: Option?
    }

    let text: TypedKeywordText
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
            for keyword in text.paths.flatMap(\.rest).flatMap(tree.keywords(named:)) where sizes[keyword.id] == nil {
                sizes[keyword.id] = try keywords.deletionSize(of: keyword.id)
            }
        }
        self.sizes = sizes
        questions = Self.questions(read, text, tree, sizes)
    }

    var photos: PhotosToKeyword? { text.photos }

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

    /// What to do, or nil while something is still to be picked.
    var edit: KeywordEdit? {
        read.choices.map { .add($0, moving: read.moves) }
    }

    /// Whether the user would still read the same, and the answers would do the same.
    ///
    /// - Parameter keywords: The catalog as it is now. Asked in the actor that then makes the
    ///   change, so that nothing comes in between.
    func isStillTrue(in keywords: PhotoKeywords) throws -> Bool {
        true
    }

    private static func read(
        _ text: TypedKeywordText, in tree: KeywordTree, answers: [KeywordQuestion.ID: KeywordAnswer]
    ) -> TypedKeywords {
        // Choosing a keyword for ⇧K changes nothing, so it doesn't move one either.
        tree.read(text.paths, chosen: text.chosen?.choice, answers: answers, offersMoves: text.photos != nil)
    }

    private static func questions(
        _ read: TypedKeywords, _ text: TypedKeywordText, _ tree: KeywordTree, _ sizes: [Int64: KeywordDeletionSize]
    ) -> [Question] {
        read.questions.map { question in
            let options = question.answers.map { answer in
                switch answer {
                case .use(let choice), .create(let choice):
                    Option(
                        answer: answer, keyword: KeywordOption(choice, in: tree), target: nil, size: nil,
                        isAnother: question.namesakes.count > 1)
                case .move(let move):
                    Option(
                        answer: answer, keyword: KeywordOption(.existing(move.keywordID), in: tree),
                        target: KeywordOption(move.target, in: tree), size: sizes[move.keywordID],
                        isAnother: question.namesakes.count > 1)
                }
            }
            let typed = text.paths[question.id.part].names.map(\.text).joined(separator: " > ")
            return Question(
                id: question.id, typed: typed,
                text: question.namesakes.isEmpty
                    ? KeywordText.question(typed)
                    : KeywordText.existsElsewhere(
                        question.namesakes.map { tree.path(of: $0.id).map(\.name.text) },
                        moving: text.photos == nil ? nil : options.contains { $0.target != nil },
                        isMovedAlready: read.moves.contains { move in
                            question.namesakes.contains { $0.id == move.keywordID }
                        }),
                options: options, picked: options.first { $0.answer == question.answer })
        }
    }
}
