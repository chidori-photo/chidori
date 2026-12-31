// Covers "A path whose name already exists elsewhere" and the scenario after it
// in features/labeling/keywords.feature.
import Testing
import ChidoriDomain

/// What one part of a text means.
enum KeywordMatch: Equatable {
    case one(KeywordChoice)
    /// Several keywords have the first name. `rest` are the names after it.
    case several([KeywordChoice], rest: [KeywordName])
    /// The name that would be created exists as these keywords.
    case elsewhere([Int64], [KeywordAnswer])
    /// It depends on another question.
    case waiting
}

extension KeywordTree {
    /// What each part means before anything is answered.
    func matches(_ paths: [KeywordPath]) -> [KeywordMatch] {
        let read = read(paths)
        return zip(paths.indices, read.parts).map { index, choice in
            if let choice { return .one(choice) }
            guard let question = read.questions.first(where: { $0.id.part == index }) else { return .waiting }
            guard question.namesakes.isEmpty else {
                return .elsewhere(question.namesakes.map(\.id), question.answers)
            }
            return .several(question.answers.compactMap {
                if case .use(let choice) = $0 { choice } else { nil }
            }, rest: paths[index].rest)
        }
    }
}

private func keyword(_ id: Int64, _ name: String, in parent: Int64? = nil) throws -> Keyword {
    Keyword(id: id, parentID: parent, name: try KeywordName(name))
}

/// Japan > Kyoto > Temple, Italy > Food, France > Food, Asia
private func makeTree() throws -> KeywordTree {
    try KeywordTree([
        keyword(1, "Japan"), keyword(2, "Kyoto", in: 1), keyword(3, "Temple", in: 2),
        keyword(4, "Italy"), keyword(5, "Food", in: 4), keyword(6, "France"), keyword(7, "Food", in: 6),
        keyword(8, "Asia"),
    ])
}

private func path(_ typed: String) throws -> KeywordPath { try #require(try KeywordPath.list(in: typed).first) }

private func new(_ typed: String, in parentID: Int64? = nil) throws -> KeywordChoice {
    .new(try path(typed), inside: parentID)
}

private func move(_ id: Int64, into target: KeywordChoice) -> KeywordAnswer { .move(KeywordMove(id, into: target)) }

/// Reads a text and answers its questions one after the other, each with the answer at
/// this place, counted from the end if it is negative.
private func read(_ typed: String, _ picks: Int..., offersMoves: Bool = true) throws -> TypedKeywords {
    let (tree, paths) = (try makeTree(), try KeywordPath.list(in: typed))
    var answers: [KeywordQuestion.ID: KeywordAnswer] = [:]
    for pick in picks {
        let open = try #require(tree.read(paths, answers: answers, offersMoves: offersMoves)
            .questions.first { $0.answer == nil })
        let index = pick < 0 ? open.answers.count + pick : pick
        try #require(open.answers.indices.contains(index))
        answers[open.id] = open.answers[index]
    }
    return tree.read(paths, answers: answers, offersMoves: offersMoves)
}

@Test func aPathThatWouldMakeASecondOneAsksFirst() throws {
    let travel = try new("Travel")
    let open = try read("Travel > japan")
    #expect(open.choices == nil && open.moves.isEmpty)
    let question = try #require(open.questions.first)
    #expect(open.questions.count == 1 && question.id == .init(part: 0, name: 1) && question.answer == nil)
    #expect(try question.namesakes == [keyword(1, "Japan")])
    #expect(try question.answers == [move(1, into: travel), .create(new("Travel > japan"))])

    let moved = try read("Travel > japan", 0)
    #expect(moved.choices == [.existing(1)])
    #expect(moved.moves == [KeywordMove(1, into: travel)])
    let second = try read("Travel > japan", 1)
    #expect(try second.choices == [new("Travel > japan")])
    #expect(second.moves.isEmpty)
}

@Test(arguments: ["japan", "Italy > Food", "Japan > Kyoto", "Kyoto > Temple", "Spain > Madrid", "Japan > Osaka"])
func otherTextsAskNothing(typed: String) throws {
    #expect(try read(typed).questions.isEmpty)
    #expect(try read(typed).choices?.count == 1)
}

@Test func eachPlaceOfTheNameIsOffered() throws {
    #expect(try makeTree().matches([path("Asia > Food")]) == [.elsewhere([5, 7], [
        move(5, into: .existing(8)), move(7, into: .existing(8)), .create(new("Food", in: 8)),
    ])])
}

@Test(arguments: [
    ("Kyoto > Japan", 2), ("Temple > Japan", 3), ("Japan > Japan", 1),
] as [(String, Int64)])
func aKeywordIsNotOfferedAPlaceInsideItself(typed: String, target: Int64) throws {
    #expect(try makeTree().matches([path(typed)]) == [.elsewhere([1], [.create(new("Japan", in: target))])])
    #expect(try makeTree().matches([path("Kyoto > Lake > Japan")])
        == [.elsewhere([1], [.create(new("Lake > Japan", in: 2))])])
}

/// Asia is inside Japan by then, or it isn't.
@Test func whatIsMovedFirstCountsForTheNextOne() throws {
    let moved = try #require(try read("Kyoto > Asia, Asia > Japan", 0).questions.last)
    #expect(try moved.answers == [.create(new("Japan", in: 8))])
    let second = try #require(try read("Kyoto > Asia, Food > Japan", 1).questions.last)
    #expect(second.namesakes.isEmpty, "there are two called Food")
    #expect(try read("Temple > Asia, Italy > Asia", 1).questions.last?.answers
        == [move(8, into: .existing(4)), .create(new("Asia", in: 4))])
}

@Test func namesAfterAMovedOneAreLookedForInsideIt() throws {
    let moved = try read("Travel > Japan > Kyoto", 0)
    #expect(moved.questions.count == 1 && moved.choices == [.existing(2)])
    #expect(try read("Travel > Japan > Osaka", 0).choices == [new("Osaka", in: 1)])
    // In a second Japan there is no Kyoto yet.
    let second = try read("Travel > Japan > Kyoto", 1)
    #expect(try second.questions.last?.answers
        == [move(2, into: new("Travel > Japan")), .create(new("Travel > Japan > Kyoto"))])
    #expect(try read("Travel > Japan > Kyoto", 1, 0).choices == [.existing(2)])
}

@Test func independentPartsAreAskedAboutTogether() throws {
    let open = try read("Travel > Japan, Family, Travel > Temple")
    #expect(open.questions.map(\.id.part) == [0, 2])
    #expect(try open.parts == [nil, new("Family"), nil])
    let moved = try read("Travel > Japan, Family, Travel > Temple", 0, 0)
    #expect(try moved.moves == [KeywordMove(1, into: new("Travel")), KeywordMove(3, into: new("Travel"))])
    #expect(try moved.choices == [.existing(1), new("Family"), .existing(3)])
}

@Test func aNameThatIsRepeatedWaitsForItsFirstAnswer() throws {
    let text = "Travel > Japan, Japan, Travel > Japan > Kyoto, travel > japan"
    #expect(try read(text).questions.count == 1)
    let moved = try read(text, 0)
    #expect(moved.choices == [.existing(1), .existing(1), .existing(2), .existing(1)])
    #expect(moved.moves.count == 1)
    // Now it isn't clear which one the second part means.
    let second = try read(text, 1)
    #expect(try second.questions.first { $0.id.part == 1 }?.answers
        == [.use(.existing(1)), .use(new("Travel > Japan"))])
    #expect(try read(text, 1, 0, -1).choices
        == [new("Travel > Japan"), .existing(1), new("Travel > Japan > Kyoto"), new("Travel > Japan")])
}

@Test func aTextMovesAKeywordOnlyOnce() throws {
    let moved = try read("Travel > Japan, Asia > Japan", 0)
    #expect(try moved.questions.last?.answers == [.create(new("Japan", in: 8))])
    #expect(try read("Travel > Japan, Asia > Japan", 0, 0).choices == [.existing(1), new("Japan", in: 8)])
    #expect(try read("Travel > Japan, Asia > Japan", 1).questions.last?.answers.count == 2)
    // A place that it was moved from still means the same one.
    let named = try read("Asia > Food, Italy > Food", 0)
    #expect(named.moves == [KeywordMove(5, into: .existing(8))])
    #expect(named.choices == [.existing(5), .existing(5)])
    // One that an earlier part means can be moved too.
    #expect(try read("Italy > Food, Asia > Food", 0).choices == [.existing(5), .existing(5)])
}

/// Neither of them was there before, so there is nothing to say about it.
@Test func twoNewOnesInOneTextAskNothing() throws {
    #expect(try read("Italy > Pizza, France > Pizza").choices == [new("Pizza", in: 4), new("Pizza", in: 6)])
}

@Test func anAnswerThatNoLongerFitsIsAskedAgain() throws {
    let id = KeywordQuestion.ID(part: 0, name: 1)
    let answer = move(1, into: try new("Travel"))
    let paths = [try path("Travel > Japan")]
    #expect(try makeTree().read(paths, answers: [id: answer]).choices != nil)
    let withTravel = try KeywordTree([keyword(1, "Japan"), keyword(2, "Travel")])
    #expect(withTravel.read(paths, answers: [id: answer]).choices == nil)
}

@Test func whatIsChosenFromAListAsksNothing() throws {
    let tree = try makeTree()
    let read = tree.read([try path("Travel > Boats")], chosen: try new("Food"))
    #expect(read.questions.isEmpty)
    #expect(try read.choices == [new("Travel > Boats"), new("Food")])
    #expect(tree.read([], chosen: .existing(5)).choices == [.existing(5)])
}

/// The chosen path asks about a name that exists elsewhere, and nothing after that is looked at.
@Test func aChosenPathStopsAtTheFirstOpenQuestion() throws {
    let tree = try makeTree()
    let chosen = try new("Travel > Japan > Kyoto")
    let read = tree.read([], chosen: chosen, asksAboutChosen: true)
    #expect(read.parts == [nil])
    #expect(read.questions.count == 1)
    #expect(try read.questions.first?.id == .init(part: 0, name: 1))
    #expect(read.choices == nil)
}

/// For ⇧K, nothing is moved.
@Test func withoutMovingTheExistingOnesAreOffered() throws {
    let open = try read("Kyoto > Japan", offersMoves: false)
    #expect(try open.questions.map(\.answers) == [[.use(.existing(1)), .create(new("Japan", in: 2))]])
    let used = try read("Kyoto > Japan", 0, offersMoves: false)
    #expect(used.choices == [.existing(1)] && used.moves.isEmpty)
}

@Test func theTreeFollowsAChange() throws {
    let tree = try makeTree()
    let travel = try keyword(9, "Travel")
    let change = KeywordChange(.added, newKeywords: [travel], moves: [
        .init(keywordID: 1, before: nil, after: 8), .init(keywordID: 1, before: 8, after: 9),
    ], matchCount: 0)
    #expect(tree.changed(by: change).path(of: 3).map(\.name.text) == ["Travel", "Japan", "Kyoto", "Temple"])
    let wrong = KeywordChange(.added, moves: [.init(keywordID: 1, before: nil, after: 3)], matchCount: 0)
    #expect(tree.changed(by: wrong) == tree)
}
