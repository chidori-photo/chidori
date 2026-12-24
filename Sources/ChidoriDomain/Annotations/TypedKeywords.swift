/// How the user answers a question about typed keywords.
public enum KeywordAnswer: Hashable, Sendable {
    /// Means this one of several keywords with the name.
    case use(KeywordChoice)
    /// Puts the one that exists where the user typed it.
    case move(KeywordMove)
    /// Creates another one with the same name there.
    case create(KeywordChoice)
}

/// A name in the typed text for which the user has to say what it means.
public struct KeywordQuestion: Identifiable, Equatable, Sendable {
    public struct ID: Hashable, Sendable {
        /// Which part of the text it is in.
        public let part: Int
        /// Which name of that part it is about.
        public let name: Int

        public init(part: Int, name: Int) {
            self.part = part
            self.name = name
        }
    }

    public let id: ID
    /// The keywords that have the name, if the text would create another one. Empty if it
    /// only isn't clear which of them is meant.
    public let namesakes: [Keyword]
    public let answers: [KeywordAnswer]
    /// What the user has answered, or nil.
    public let answer: KeywordAnswer?
    /// What is moved before this. The names of places are those after it
    /// (`KeywordTree.names(of:after:)`).
    public let movesBefore: [KeywordMove]
    /// The keywords that exist and that other ones are moved into or out of before this, or
    /// created in, at any depth. What was counted for them isn't true anymore. Those that are
    /// moved are here too, but nothing asks about moving them again.
    public let changedBefore: Set<Int64>
}

/// What typed text such as `Travel > Japan, Family` stands for, as far as the user has
/// answered the questions that it raises.
///
/// - A first name that exists in exactly one place means that keyword, wherever it is
///   nested. If several have it, the user has to say which one.
/// - Each further name is only looked for directly inside the one before. If it isn't there
///   but somewhere else, the text would create a second one. So the user is asked whether to
///   move the one that exists.
/// - The parts are read in order, and what one creates or moves is there for those after it:
///   in `Italy > Rome, Rome`, both mean the same.
/// - A part that depends on an open question waits, and isn't asked about yet.
public struct TypedKeywords: Equatable, Sendable {
    /// What each part gives to the photos, or nil while a question is open.
    public fileprivate(set) var parts: [KeywordChoice?] = []
    /// Open and answered ones, in the order of the text.
    public fileprivate(set) var questions: [KeywordQuestion] = []
    /// What to move before anything is created, in this order.
    public fileprivate(set) var moves: [KeywordMove] = []

    /// All that the photos get, or nil while a question is open.
    public var choices: [KeywordChoice]? {
        let choices = parts.compactMap { $0 }
        return choices.count == parts.count ? choices : nil
    }
}

extension KeywordTree {
    /// Reads typed text. It only looks into the keywords in memory, so this can run for
    /// every letter.
    ///
    /// - Parameters:
    ///   - chosen: A last part that the user chose from a list. It means just that.
    ///   - asksAboutChosen: True to ask about it like about a path, and also about its first
    ///     name, if it would create a keyword whose name exists elsewhere.
    ///   - answers: An answer that doesn't fit its question anymore counts as none.
    ///   - offersMoves: False to only offer the keywords that exist where they are.
    public func read(
        _ paths: [KeywordPath], chosen: KeywordChoice? = nil, asksAboutChosen: Bool = false,
        answers: [KeywordQuestion.ID: KeywordAnswer] = [:], offersMoves: Bool = true
    ) -> TypedKeywords {
        var reader = TypedKeywordReader(tree: self, answers: answers, offersMoves: offersMoves)
        for path in paths { reader.read(path) }
        if let chosen { reader.take(chosen, asks: asksAboutChosen) }
        return reader.result
    }
}

/// Reads one part after the other, and keeps what they change about the tree.
private struct TypedKeywordReader {
    /// Where a keyword is or will be.
    private struct Place: Hashable {
        /// Nil at the top.
        let parent: KeywordChoice?
        let name: String
    }

    let tree: KeywordTree
    let answers: [KeywordQuestion.ID: KeywordAnswer]
    let offersMoves: Bool
    var result = TypedKeywords()

    /// What the parts so far create or move there. A moved keyword can also still be found
    /// where it was, because a later part can name that place and means the same one.
    private var changed: [Place: KeywordChoice] = [:]
    /// What they create, by canonical name.
    private var created: [String: [KeywordChoice]] = [:]
    /// Where moved keywords are now.
    private var parents: [Int64: KeywordChoice] = [:]
    /// Names that an open question may still create or move.
    private var undecided: Set<String> = []
    /// See `KeywordQuestion.changedBefore`.
    private var changedInside: Set<Int64> = []

    init(tree: KeywordTree, answers: [KeywordQuestion.ID: KeywordAnswer], offersMoves: Bool) {
        self.tree = tree
        self.answers = answers
        self.offersMoves = offersMoves
    }

    mutating func read(_ path: KeywordPath) {
        let names = path.names
        let part = result.parts.count
        guard !names.contains(where: { undecided.contains($0.canonicalText) }) else {
            undecided.formUnion(names.map(\.canonicalText))
            result.parts.append(nil)
            return
        }
        guard var place = first(path.first, part) else {
            undecided.formUnion(path.rest.map(\.canonicalText))
            result.parts.append(nil)
            return
        }
        for (index, name) in names.enumerated().dropFirst() {
            guard let next = find(name, inside: place, .init(part: part, name: index)) else {
                undecided.formUnion(names[index...].map(\.canonicalText))
                result.parts.append(nil)
                return
            }
            place = next
        }
        result.parts.append(place)
    }

    /// What the user chose from a list raises no question, unless it was long ago.
    mutating func take(_ choice: KeywordChoice, asks: Bool) {
        guard case .new(let path, let parentID) = choice else {
            result.parts.append(choice)
            return
        }
        var place = parentID.map(KeywordChoice.existing)
        let part = result.parts.count
        for (index, name) in path.names.enumerated() {
            place = asks
                ? find(name, inside: place, .init(part: part, name: index))
                : child(name, of: place) ?? create(name, inside: place)
            guard place != nil else { break }
        }
        result.parts.append(place)
    }

    /// The keyword that the first name of a part means, or nil if that isn't clear yet.
    private mutating func first(_ name: KeywordName, _ part: Int) -> KeywordChoice? {
        let found = tree.keywords(named: name).map { KeywordChoice.existing($0.id) }
            + (created[name.canonicalText] ?? [])
        guard found.count > 1 else { return found.first ?? create(name, inside: nil) }
        guard case .use(let choice) = ask(.init(part: part, name: 0), [], found.map(KeywordAnswer.use)) else {
            return nil
        }
        return choice
    }

    /// The keyword with this name directly inside `parent`, or nil if the user has to say first
    /// what becomes of the one elsewhere.
    private mutating func find(
        _ name: KeywordName, inside parent: KeywordChoice?, _ id: KeywordQuestion.ID
    ) -> KeywordChoice? {
        if let known = child(name, of: parent) { return known }
        let namesakes = tree.keywords(named: name)
        guard !namesakes.isEmpty else { return create(name, inside: parent) }
        let existing: [KeywordAnswer]
        if offersMoves, let parent {
            let around = existingKeywords(around: parent)
            // Not a second time, nor into itself or something inside it.
            existing = namesakes.filter { parents[$0.id] == nil && !around.contains($0.id) }
                .map { .move(KeywordMove($0.id, into: parent)) }
        } else {
            existing = namesakes.map { .use(.existing($0.id)) }
        }
        switch ask(id, namesakes, existing + [.create(new(name, inside: parent))]) {
        case .use(let choice): return choice
        case .create: return create(name, inside: parent)
        case .move(let move):
            // Where it was, and where it is now.
            changedInside.formUnion(existingKeywords(around: .existing(move.keywordID)))
            changedInside.formUnion(existingKeywords(around: move.target))
            result.moves.append(move)
            changed[Place(parent: parent, name: name.canonicalText)] = .existing(move.keywordID)
            parents[move.keywordID] = move.target
            return .existing(move.keywordID)
        case nil: return nil
        }
    }

    private mutating func ask(
        _ id: KeywordQuestion.ID, _ namesakes: [Keyword], _ possible: [KeywordAnswer]
    ) -> KeywordAnswer? {
        let answer = answers[id].flatMap { possible.contains($0) ? $0 : nil }
        result.questions.append(KeywordQuestion(
            id: id, namesakes: namesakes, answers: possible, answer: answer, movesBefore: result.moves,
            changedBefore: changedInside))
        return answer
    }

    private func child(_ name: KeywordName, of parent: KeywordChoice?) -> KeywordChoice? {
        if let changed = changed[Place(parent: parent, name: name.canonicalText)] { return changed }
        var parentID: Int64?
        switch parent {
        case .existing(let id): parentID = id
        // Nothing exists inside a new one.
        case .new: return nil
        case nil: parentID = nil
        }
        return tree.keywords(named: name).first { $0.parentID == parentID }.map { .existing($0.id) }
    }

    private func new(_ name: KeywordName, inside parent: KeywordChoice?) -> KeywordChoice {
        parent?.followed(by: [name]) ?? .new(KeywordPath(name), inside: nil)
    }

    private mutating func create(_ name: KeywordName, inside parent: KeywordChoice?) -> KeywordChoice {
        let new = new(name, inside: parent)
        if let parent { changedInside.formUnion(existingKeywords(around: parent)) }
        changed[Place(parent: parent, name: name.canonicalText)] = new
        created[name.canonicalText, default: []].append(new)
        return new
    }

    /// The keywords that exist and that a place is or is inside of, after the moves so far.
    private func existingKeywords(around place: KeywordChoice) -> Set<Int64> {
        var found: Set<Int64> = []
        var next: KeywordChoice? = place
        while let place = next {
            switch place {
            case .existing(let id):
                found.insert(id)
                next = parents[id] ?? tree.keyword(id: id)?.parentID.map(KeywordChoice.existing)
            case .new(_, let parentID):
                next = parentID.map(KeywordChoice.existing)
            }
        }
        return found
    }
}
