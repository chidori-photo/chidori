// Covers "Moving a keyword" and the scenarios after it in features/labeling/edit-keywords.feature,
// and "Random texts do what their questions said" in features/labeling/keywords.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func path(_ names: String...) throws -> KeywordPath {
    let names = try names.map { try KeywordName($0) }
    return KeywordPath(names[0], Array(names.dropFirst()))
}

private extension UndoTest {
    /// The keywords of each photo, and all keywords with their IDs, for comparing.
    func id(_ typed: String) throws -> Int64 {
        let tree = try keywords.all()
        return try #require(tree.keywords.first {
            tree.path(of: $0.id).map(\.name.text).joined(separator: " > ") == typed
        }, "\(typed)").id
    }

    /// Puts a new keyword into the catalog without a step for it.
    func createForGood(_ path: KeywordPath, inside parentID: Int64? = nil) throws {
        _ = try keywords.add([.new(path, inside: parentID)], to: items(4))
    }
}

@Test(arguments: CatalogKind.allCases)
func aMovedKeywordKeepsItsPhotosAndWhatIsInsideIt(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Japan > Kyoto", to: 1)
    try await test.add("Japan", to: 2)
    try test.catalog.markMediaItemsMissing(ids: [2])
    let before = try test.state()
    let (japan, kyoto) = (try test.id("Japan"), try test.id("Japan > Kyoto"))

    let change = try await test.changes.addKeywords(
        [.existing(japan)], moving: [KeywordMove(japan, into: .new(path("Travel"), inside: nil))], to: test.items(2, 3))
    let travel = try test.id("Travel")
    // The first two only have another place, so nothing about them has changed.
    #expect(change == KeywordChange(
        .added, photos: [.init(itemID: 3, fileSize: 100, modifiedAt: 1_000, keywordIDs: [japan])],
        newKeywords: [Keyword(id: travel, parentID: nil, name: try KeywordName("Travel"))],
        moves: [.init(keywordID: japan, before: nil, after: travel)]))
    let after = try test.state()
    #expect(Array(after.prefix(4))
        == ["none, Travel > Japan > Kyoto", "none, Travel > Japan", "none, Travel > Japan", "none"])
    #expect(try test.id("Travel > Japan") == japan && test.id("Travel > Japan > Kyoto") == kyoto)
    #expect(await test.changes.state.undo == .moveKeywords(count: 1))

    for _ in 1...2 {
        let undone = try #require(try await test.changes.undo())
        #expect(undone.action == .moveKeywords(count: 1))
        #expect(undone.undone.leftOutCount == 0 && undone.undone.notMoved.isEmpty)
        #expect(try test.state() == before, "also without Travel")
        _ = try await test.changes.redo()
        #expect(try test.state() == after)
    }
}

/// All in one step: Japan and Food go into new keywords, and what the photo gets is inside one of them.
@Test(arguments: CatalogKind.allCases)
func severalMovesAreOneStep(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Japan, Italy > Food, Travel", to: 1)
    let before = try test.state()
    let (japan, food, travel) = (try test.id("Japan"), try test.id("Italy > Food"), try test.id("Travel"))
    _ = try await test.changes.addKeywords([.new(path("Kyoto"), inside: japan), .existing(food)], moving: [
        KeywordMove(japan, into: .new(path("Asia"), inside: travel)),
        KeywordMove(food, into: .existing(japan)),
        // The first one is inside it by now.
        KeywordMove(travel, into: .new(path("Life"), inside: nil)),
    ], to: test.items(2))
    #expect(try test.state()[1] == "none, Life > Travel > Asia > Japan > Food, Life > Travel > Asia > Japan > Kyoto")
    #expect(try test.state()[0]
        == "none, Life > Travel, Life > Travel > Asia > Japan, Life > Travel > Asia > Japan > Food")
    #expect(await test.changes.state.undo == .moveKeywords(count: 3))
    let after = try test.state()
    _ = try await test.changes.undo()
    #expect(try test.state() == before)
    _ = try await test.changes.redo()
    #expect(try test.state() == after)
}

@Test(arguments: CatalogKind.allCases)
func aKeywordThatIsThereAlreadyIsNotMoved(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Travel > Japan", to: 1)
    let (japan, travel) = (try test.id("Travel > Japan"), try test.id("Travel"))
    let change = try await test.changes.addKeywords(
        [.existing(japan)], moving: [KeywordMove(japan, into: .existing(travel))], to: test.items(2))
    #expect(change.moves.isEmpty && change.photos.map(\.itemID) == [2])
    #expect(await test.changes.state.undo == .addKeywords(count: 1))
}

@Test(arguments: CatalogKind.allCases)
func aPlaceThatAKeywordCannotGetChangesNothing(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Japan > Kyoto > Temple, Travel > japan", to: 1)
    let before = try test.state()
    let undo = await test.changes.state
    let (japan, kyoto, temple) = (try test.id("Japan"), try test.id("Japan > Kyoto"), try test.id("Japan > Kyoto > Temple"))
    let (travel, other) = (try test.id("Travel"), try test.id("Travel > japan"))
    let photos = try test.items(2)
    func refuses(_ error: CatalogError, _ id: Int64, _ target: KeywordChoice, _ photos: [MediaItem]) async throws {
        await #expect(throws: error, "\(id) into \(target)") {
            try await test.changes.addKeywords(
                [.new(path("Boats"), inside: nil)], moving: [KeywordMove(id, into: target)], to: photos)
        }
        #expect(try test.state() == before)
    }
    for target in try [
        .existing(japan), .existing(kyoto), .existing(temple), .new(path("Asia"), inside: temple),
    ] as [KeywordChoice] {
        try await refuses(.invalidKeywordTree, japan, target, photos)
    }
    try await refuses(.keywordNameTaken(by: other), japan, .existing(travel), photos)
    try await refuses(.keywordNotFound(99), 99, .new(path("Asia"), inside: nil), photos)
    try await refuses(.keywordNotFound(99), japan, .existing(99), photos)
    // Undo couldn't put both into one place.
    await #expect(throws: CatalogError.invalidKeywordTree) {
        try await test.changes.addKeywords(
            [.new(path("JAPAN"), inside: nil)], moving: [KeywordMove(japan, into: .new(path("Asia"), inside: nil))],
            to: photos)
    }
    #expect(try test.state() == before)
    // One of the photos isn't the one that I saw.
    try test.rewrite(2, size: 7)
    try await refuses(.mediaItemMoved(2), japan, .new(path("Asia"), inside: nil), photos)
    #expect(await test.changes.state == undo)
}

/// Both reasons hold, and the first says more: it would also be refused under another name.
@Test(arguments: CatalogKind.allCases)
func aKeywordIsRefusedInsideItselfWhateverHasItsNameThere(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Japan > Kyoto", to: 1)
    let (japan, kyoto) = (try test.id("Japan"), try test.id("Japan > Kyoto"))
    for parent in [japan, kyoto] { try test.createForGood(path("japan"), inside: parent) }
    let before = try test.state()
    for target in [japan, kyoto] {
        await #expect(throws: CatalogError.invalidKeywordTree) {
            try await test.changes.addKeywords(
                [.existing(japan)], moving: [KeywordMove(japan, into: .existing(target))], to: test.items(2))
        }
    }
    #expect(try test.state() == before)
}

/// Undo couldn't tell which of its places was the one before.
@Test(arguments: CatalogKind.allCases)
func oneStepMovesAKeywordOnlyOnce(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Asia > Japan, Travel", to: 1)
    let (before, undo) = (try test.state(), await test.changes.state)
    let (asia, japan, travel) = (try test.id("Asia"), try test.id("Asia > Japan"), try test.id("Travel"))
    let there = KeywordMove(japan, into: .existing(travel))
    for second in try [KeywordMove(japan, into: .existing(asia)), KeywordMove(japan, into: .new(path("Life"), inside: nil)), there] {
        await #expect(throws: CatalogError.invalidKeywordMoves) {
            try await test.changes.addKeywords([.existing(japan)], moving: [there, second], to: test.items(2))
        }
    }
    #expect(try test.state() == before)
    #expect(await test.changes.state == undo)
}

/// Otherwise nothing would say that the keyword is still where it was.
@Test(arguments: CatalogKind.allCases)
func aMoveWithoutKeywordsOrPhotosIsRefused(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Japan, Travel", to: 1)
    let before = try test.state()
    let (japan, travel) = (try test.id("Japan"), try test.id("Travel"))
    let move = KeywordMove(japan, into: .existing(travel))
    await #expect(throws: CatalogError.invalidKeywordMoves) {
        try await test.changes.addKeywords([], moving: [move], to: test.items(2))
    }
    await #expect(throws: CatalogError.invalidKeywordMoves) {
        try await test.changes.addKeywords([.existing(japan)], moving: [move], to: [])
    }
    #expect(try test.state() == before)
    #expect(try await test.changes.addKeywords([.existing(japan)], to: []).photos.isEmpty)
}

/// The photos still lose what the step gave them.
@Test(arguments: CatalogKind.allCases)
func aMovedKeywordStaysIfItsPlaceIsTaken(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Japan", to: 1)
    let japan = try test.id("Japan")
    _ = try await test.changes.addKeywords(
        [.existing(japan)], moving: [KeywordMove(japan, into: .new(path("Travel"), inside: nil))], to: test.items(2))
    try test.createForGood(path("JAPAN"))
    let undone = try #require(try await test.changes.undo())
    #expect(undone.undone.notMoved.map(\.text) == ["Japan"])
    #expect(try test.id("Travel > Japan") == japan)
    #expect(try Array(test.state().prefix(4)) == ["none, Travel > Japan", "none", "none", "none, JAPAN"])
    // Redo gives it to the photo again, and the steps before still work.
    #expect(try await test.changes.redo()?.undone.notMoved.isEmpty == true)
    #expect(try test.state()[1] == "none, Travel > Japan")
    _ = try await test.changes.undo()
    #expect(try await test.changes.undo()?.undone.leftOutCount == 0)
    #expect(try test.state()[0] == "none")
}

/// Asia can't leave Japan, because another Asia has its place. So Japan can't go back into it.
@Test(arguments: CatalogKind.allCases)
func aMovedKeywordStaysIfItsPlaceIsInsideItOrGone(kind: CatalogKind) async throws {
    for isGone in [false, true] {
        let test = try UndoTest(kind)
        try await test.add("Asia > Japan", to: 1)
        let (asia, japan) = (try test.id("Asia"), try test.id("Asia > Japan"))
        _ = try await test.changes.addKeywords(
            [.existing(japan)], moving: [KeywordMove(japan, into: .new(path("Travel"), inside: nil))], to: test.items(2))
        if isGone {
            // Not through the history, which would bring it back first.
            _ = try test.keywords.delete(asia)
        } else {
            _ = try await test.changes.addKeywords(
                [.existing(asia)], moving: [KeywordMove(asia, into: .existing(japan))], to: test.items(3))
            try test.createForGood(path("Asia"))
            #expect(try await test.changes.undo()?.undone.notMoved.map(\.text) == ["Asia"])
        }
        #expect(try await test.changes.undo()?.undone.notMoved.map(\.text) == ["Japan"])
        #expect(try test.id("Travel > Japan") == japan)
        #expect(try Array(test.state().prefix(2)) == ["none, Travel > Japan", "none"])
        // The step is used up, so those before it can be undone.
        _ = try await test.changes.undo()
        #expect(try test.state()[0] == "none")
        #expect(await test.changes.state.undo == nil)
    }
}

/// The photo keeps the keyword in its old place, because nobody knows what its file is now.
@Test(arguments: CatalogKind.allCases)
func aPhotoReplacedSinceTheMoveIsLeftOut(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Japan", to: 1)
    let japan = try test.id("Japan")
    _ = try await test.changes.addKeywords(
        [.existing(japan)], moving: [KeywordMove(japan, into: .new(path("Travel"), inside: nil))], to: test.items(2, 3))
    try test.rewrite(2, size: 7)
    #expect(try await test.changes.undo()?.undone.leftOutCount == 1)
    #expect(try Array(test.state().prefix(3)) == ["none, Japan", "none, Japan", "none"])
}

// MARK: - Moving a keyword by itself

@Test(arguments: CatalogKind.allCases)
func aKeywordMovesWithoutGoingToAPhoto(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Japan > Kyoto, Travel", to: 1)
    try await test.add("Japan", to: 2)
    try test.catalog.markMediaItemsMissing(ids: [2])
    let (japan, kyoto, travel) = (try test.id("Japan"), try test.id("Japan > Kyoto"), try test.id("Travel"))
    _ = test.newlyAnnotated.take()
    var states = [try test.state()]

    let change = try await test.changes.moveKeyword(japan, into: travel)
    #expect(change == KeywordChange(.added, moves: [.init(keywordID: japan, before: nil, after: travel)]))
    #expect(try Array(test.state().prefix(4)) == ["none, Travel, Travel > Japan > Kyoto", "none, Travel > Japan", "none", "none"])
    #expect(try test.id("Travel > Japan") == japan && test.id("Travel > Japan > Kyoto") == kyoto)
    #expect(await test.changes.state.undo == .moveKeywords(count: 1))
    #expect(test.newlyAnnotated.take().isEmpty, "no photo got anything")
    states.append(try test.state())

    #expect(try await test.changes.moveKeyword(kyoto, into: nil).moves
        == [.init(keywordID: kyoto, before: japan, after: nil)])
    #expect(try test.state()[0] == "none, Kyoto, Travel")
    states.append(try test.state())

    for _ in 1...2 {
        for state in states.dropLast().reversed() {
            #expect(try await test.changes.undo()?.undone.notMoved.isEmpty == true)
            #expect(try test.state() == state)
        }
        for state in states.dropFirst() {
            #expect(try await test.changes.redo()?.action == .moveKeywords(count: 1))
            #expect(try test.state() == state)
        }
    }
}

@Test(arguments: CatalogKind.allCases)
func aKeywordIsRefusedWhereItCannotGoByItself(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Japan > Kyoto > Temple, Travel > japan", to: 1)
    // A typed name alone would mean the one in Kyoto.
    try test.createForGood(path("temple"))
    let (before, undo) = (try test.state(), await test.changes.state)
    let (japan, kyoto) = (try test.id("Japan"), try test.id("Japan > Kyoto"))
    let (temple, travel) = (try test.id("Japan > Kyoto > Temple"), try test.id("Travel"))
    for (id, parentID, error) in [
        (japan, japan, .invalidKeywordTree), (japan, kyoto, .invalidKeywordTree), (japan, temple, .invalidKeywordTree),
        (japan, travel, .keywordNameTaken(by: try test.id("Travel > japan"))),
        (temple, nil, .keywordNameTaken(by: try test.id("temple"))),
        (99, travel, .keywordNotFound(99)), (99, nil, .keywordNotFound(99)), (japan, 99, .keywordNotFound(99)),
    ] as [(Int64, Int64?, CatalogError)] {
        await #expect(throws: error, "\(id) into \(String(describing: parentID))") {
            try await test.changes.moveKeyword(id, into: parentID)
        }
        #expect(try test.state() == before)
    }
    #expect(await test.changes.state == undo)
}

@Test(arguments: CatalogKind.allCases)
func aMoveToWhereTheKeywordIsLeavesNoStep(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    try await test.add("Travel > Japan", to: 1)
    let (before, travel) = (try test.state(), try test.id("Travel"))
    for (id, parentID) in [(try test.id("Travel > Japan"), travel), (travel, nil)] as [(Int64, Int64?)] {
        #expect(try await test.changes.moveKeyword(id, into: parentID).isEmpty)
        #expect(await test.changes.state == .init(undo: .addKeywords(count: 1), isAfterEmptyChange: true))
    }
    #expect(try test.state() == before)
}

// MARK: - Random changes

/// What the user wants the catalog to have. It works out by itself what each change does,
/// without asking the catalog.
private struct WantedKeywords: Equatable {
    struct Refused: Error {}

    var keywords: [Int64: Keyword] = [:]
    var photos: [Int64: Set<Int64>] = [:]

    func child(_ name: KeywordName, of parentID: Int64?) -> Int64? {
        keywords.values.first { $0.parentID == parentID && $0.name.canonicalText == name.canonicalText }?.id
    }

    func isInside(_ id: Int64?, _ outer: Int64) -> Bool {
        var next = id
        while let id = next {
            if id == outer { return true }
            next = keywords[id]?.parentID
        }
        return false
    }

    /// Finds or creates a keyword. SQLite counts up, so the next ID is known.
    mutating func find(_ choice: KeywordChoice, _ nextID: inout Int64) -> Int64 {
        guard case .new(let path, var parentID) = choice else {
            if case .existing(let id) = choice { return id }
            return 0
        }
        for name in path.names {
            if let known = child(name, of: parentID) {
                parentID = known
            } else {
                keywords[nextID] = Keyword(id: nextID, parentID: parentID, name: name)
                parentID = nextID
                nextID += 1
            }
        }
        return parentID ?? 0
    }

    mutating func move(_ id: Int64, into parentID: Int64?) throws {
        guard let keyword = keywords[id], keyword.parentID != parentID else { return }
        guard child(keyword.name, of: parentID) == nil, !isInside(parentID, id) else { throw Refused() }
        keywords[id] = Keyword(id: id, parentID: parentID, name: keyword.name)
    }
}

private struct RandomMoves {
    /// Which keywords each photo got and lost, which undo takes back whatever became of
    /// the places of the keywords.
    private struct Step {
        let before: WantedKeywords
        let after: WantedKeywords
    }

    let test: UndoTest
    private let seed: UInt64
    private var random: SplitMix64
    /// Whether something else changes the keywords too. Then some can't go back to where they
    /// were, but the photos must still have the same ones.
    let isDisturbed: Bool
    var wanted = WantedKeywords()
    var nextID: Int64 = 1
    private var undoSteps: [Step] = []
    private var redoSteps: [Step] = []
    private var lastPlace: Keyword?
    var (moved, refused, undone, stayed) = (0, 0, 0, 0)

    init(_ kind: CatalogKind, seed: UInt64, isDisturbed: Bool) throws {
        test = try UndoTest(kind)
        self.seed = seed
        random = SplitMix64(seed: seed)
        self.isDisturbed = isDisturbed
    }

    private mutating func roll(_ count: Int) -> Int { Int.random(in: 0..<count, using: &random) }

    private mutating func name() throws -> KeywordName {
        try KeywordName(["Travel", "Japan", "japan", "Kyoto", "Food", "Asia", "FOOD"][roll(7)])
    }

    private mutating func anyKeyword() -> Int64? { wanted.keywords.keys.sorted().randomElement(using: &random) }

    private mutating func choice() throws -> KeywordChoice {
        if roll(2) == 0, let id = anyKeyword() { return .existing(id) }
        let rest = try roll(2) == 0 ? [name()] : []
        return .new(KeywordPath(try name(), rest), inside: roll(2) == 0 ? anyKeyword() : nil)
    }

    private func read() throws -> WantedKeywords {
        let tree = try test.keywords.all()
        return WantedKeywords(
            keywords: Dictionary(uniqueKeysWithValues: tree.keywords.map { ($0.id, $0) }),
            photos: try ([1, 2, 3, 4] as [Int64]).reduce(into: [:]) { photos, id in
                let has = Set(try test.keywords.counts(ofSelection: [id]).onAll.keys)
                if !has.isEmpty { photos[id] = has }
            })
    }

    /// Compares every link and every keyword with what the user wants.
    private func compare(_ what: String) throws {
        #expect(try read() == wanted, "seed \(seed), after \(what)")
    }

    mutating func step() async throws {
        switch roll(14) {
        case 0...2: try await add(moving: 0)
        case 3...5: try await add(moving: 1 + roll(2))
        case 6: try await remove()
        case 7: try await rename()
        case 8: try await delete()
        case 9 where isDisturbed: try disturb()
        case 10, 11: try await moveByItself()
        default:
            for _ in 0...roll(4) { try await takeBack(isRedo: false) }
            for _ in 0..<roll(4) { try await takeBack(isRedo: true) }
        }
    }

    private mutating func finish(_ after: WantedKeywords, _ what: String) throws {
        if after != wanted {
            undoSteps.append(Step(before: wanted, after: after))
            redoSteps = []
        }
        wanted = after
        try compare(what)
    }

    private mutating func add(moving count: Int) async throws {
        var after = wanted
        var next = nextID
        var moves: [KeywordMove] = []
        var left: [Keyword] = []
        for _ in 0..<count {
            if let id = anyKeyword() { moves.append(KeywordMove(id, into: try choice())) }
        }
        let choice = try moves.last.map { roll(3) == 0 ? .new(KeywordPath(try name()), inside: $0.keywordID) : .existing($0.keywordID) }
            ?? choice()
        let ids = [Int64](1...3).shuffled(using: &random).prefix(1 + roll(3))
        do {
            guard Set(moves.map(\.keywordID)).count == moves.count else { throw WantedKeywords.Refused() }
            for move in moves {
                let target = after.find(move.target, &next)
                if let keyword = after.keywords[move.keywordID], keyword.parentID != target { left.append(keyword) }
                try after.move(move.keywordID, into: target)
            }
            let id = after.find(choice, &next)
            guard !after.keywords.values.contains(where: { new in
                new.id >= nextID && left.contains { $0.hasSamePlace(as: new) }
            }) else { throw WantedKeywords.Refused() }
            for photo in ids { after.photos[photo, default: []].insert(id) }
        } catch {
            refused += 1
            let error = await #expect(throws: CatalogError.self) {
                try await test.changes.addKeywords([choice], moving: moves, to: test.catalog.mediaItems(ids: Array(ids)))
            }
            switch error {
            case .keywordNameTaken, .invalidKeywordTree, .invalidKeywordMoves: break
            default: Issue.record("refused with \(String(describing: error))")
            }
            try compare("a refused move")
            return
        }
        let change = try await test.changes.addKeywords(
            [choice], moving: moves, to: test.catalog.mediaItems(ids: Array(ids)))
        nextID = next
        moved += change.moves.count
        lastPlace = left.last ?? lastPlace
        try finish(after, "adding \(choice), moving \(moves)")
    }

    private mutating func moveByItself() async throws {
        guard let id = anyKeyword() else { return }
        let parentID = roll(4) == 0 ? nil : anyKeyword()
        var after = wanted
        do {
            try after.move(id, into: parentID)
        } catch {
            refused += 1
            await #expect(throws: CatalogError.self) { try await test.changes.moveKeyword(id, into: parentID) }
            try compare("a refused move by itself")
            return
        }
        let change = try await test.changes.moveKeyword(id, into: parentID)
        moved += change.moves.count
        if !change.moves.isEmpty { lastPlace = wanted.keywords[id] }
        try finish(after, "moving \(id) into \(String(describing: parentID))")
    }

    private mutating func remove() async throws {
        guard let id = anyKeyword() else { return }
        var after = wanted
        after.photos[1]?.remove(id)
        if after.photos[1]?.isEmpty == true { after.photos[1] = nil }
        _ = try await test.changes.removeKeyword(id, from: test.items(1))
        try finish(after, "removing \(id)")
    }

    private mutating func rename() async throws {
        guard let id = anyKeyword(), let keyword = wanted.keywords[id] else { return }
        let name = try name()
        if let other = wanted.child(name, of: keyword.parentID), other != id { return }
        var after = wanted
        after.keywords[id] = Keyword(id: id, parentID: keyword.parentID, name: name)
        _ = try await test.changes.renameKeyword(id, to: name.text)
        try finish(after, "renaming \(id)")
    }

    private mutating func delete() async throws {
        guard let id = anyKeyword() else { return }
        let gone = Set(wanted.keywords.keys.filter { wanted.isInside($0, id) })
        var after = wanted
        after.keywords = after.keywords.filter { !gone.contains($0.key) }
        after.photos = after.photos.mapValues { $0.subtracting(gone) }.filter { !$0.value.isEmpty }
        _ = try await test.changes.deleteKeyword(id)
        try finish(after, "deleting \(id)")
    }

    /// A new keyword that isn't in the history, on a photo that no step is about.
    private mutating func disturb() throws {
        // Usually where one was before it was moved.
        let place = lastPlace.flatMap { roll(3) > 0 ? $0 : nil }
        let choice = KeywordChoice.new(
            KeywordPath(try place?.name ?? name()), inside: place.map(\.parentID) ?? (roll(3) == 0 ? anyKeyword() : nil))
        guard wanted.keywords.count < 40, case .new(let path, let parentID) = choice,
              parentID.map({ wanted.keywords[$0] != nil }) ?? true,
              wanted.child(path.first, of: parentID) == nil else { return }
        let id = wanted.find(choice, &nextID)
        wanted.photos[4, default: []].insert(id)
        _ = try test.keywords.add([choice], to: test.items(4))
        try compare("a keyword from elsewhere")
    }

    private mutating func takeBack(isRedo: Bool) async throws {
        let step = isRedo ? redoSteps.popLast() : undoSteps.popLast()
        let result = try await isRedo ? test.changes.redo() : test.changes.undo()
        guard let step, let result else {
            #expect(step == nil && result == nil, "the history has another number of steps")
            return
        }
        #expect(result.undone.leftOutCount == 0)
        undone += 1
        stayed += result.undone.notMoved.count
        let (from, to) = isRedo ? (step.before, step.after) : (step.after, step.before)
        for id in Set(from.photos.keys).union(to.photos.keys) {
            let (had, has) = (from.photos[id] ?? [], to.photos[id] ?? [])
            let now = (wanted.photos[id] ?? []).subtracting(had.subtracting(has)).union(has.subtracting(had))
            wanted.photos[id] = now.isEmpty ? nil : now
        }
        let found = try read()
        #expect(found.photos == wanted.photos, "seed \(seed): a photo has other keywords after \(isRedo ? "redo" : "undo")")
        if isDisturbed {
            #expect(result.undone.notMoved.isEmpty || !result.undone.change.isEmpty || from.photos == to.photos)
        } else {
            #expect(found.keywords == to.keywords, "seed \(seed): a keyword isn't where it was")
            #expect(result.undone.notMoved.isEmpty && result.undone.newNames.isEmpty)
        }
        wanted.keywords = found.keywords
        if !result.undone.change.isEmpty {
            if isRedo { undoSteps.append(step) } else { redoSteps.append(step) }
        } else {
            #expect(from.photos == to.photos)
        }
    }
}

/// Every seed is one fixed series of steps, so a failure can be repeated.
@Test(arguments: CatalogKind.allCases, [false, true])
func randomMovesNeverChangeWhichKeywordsAPhotoHas(kind: CatalogKind, isDisturbed: Bool) async throws {
    var (moved, refused, undone, stayed) = (0, 0, 0, 0)
    for seed in UInt64(1)...100 {
        var moves = try RandomMoves(kind, seed: seed, isDisturbed: isDisturbed)
        for _ in 1...50 { try await moves.step() }
        moved += moves.moved
        refused += moves.refused
        undone += moves.undone
        stayed += moves.stayed
    }
    // Otherwise nothing was tested.
    #expect(moved > 300 && refused > 100 && undone > 500, "\(moved) moved, \(refused) refused, \(undone) undone")
    #expect(isDisturbed ? stayed > 20 : stayed == 0, "\(stayed) stayed")
}

// MARK: - Random texts

private extension KeywordTree {
    /// The keywords inside another one, at any depth, after some moves.
    func inside(_ id: Int64, after moves: [KeywordMove] = []) -> Set<Int64> {
        Set(keywords.map(\.id).filter { inner in
            var next = Optional(inner)
            while let current = next, current != id || inner == id {
                switch moves.first(where: { $0.keywordID == current })?.target {
                case .existing(let target): next = target
                case .new(_, let parentID): next = parentID
                case nil: next = keyword(id: current)?.parentID
                }
            }
            return next != nil
        })
    }
}

/// Types random texts, answers whatever is asked, and compares the catalog with what the
/// questions said.
@Test(arguments: CatalogKind.allCases)
func typedTextsDoWhatTheirQuestionsSaid(kind: CatalogKind) async throws {
    var (moved, second, several, repeated) = (0, 0, 0, 0)
    for seed in UInt64(1)...150 {
        let test = try UndoTest(kind)
        var random = SplitMix64(seed: seed)
        func roll(_ count: Int) -> Int { Int.random(in: 0..<count, using: &random) }
        for step in 1...12 {
            let names = ["Travel", "Japan", "Kyoto", "Food", "Asia", "food"]
            let typed = (0...roll(3)).map { _ in
                (0...roll(3)).map { _ in names[roll(names.count)] }.joined(separator: " > ")
            }
            let text = typed.joined(separator: ", ")
            let paths = try KeywordPath.list(in: text)
            let before = try test.keywords.all()
            var answers: [KeywordQuestion.ID: KeywordAnswer] = [:]
            var read = before.read(paths)
            while let open = read.questions.first(where: { $0.answer == nil }) {
                #expect(read.choices == nil)
                answers[open.id] = open.answers[roll(open.answers.count)]
                if open.namesakes.isEmpty { several += 1 }
                read = before.read(paths, answers: answers)
            }
            let choices = try #require(read.choices, "seed \(seed): \(text)")
            let photo = Int64(1 + roll(4))
            let countsBefore = try (1...4).map { try test.keywords.counts(ofSelection: [$0]).onAll }
            let state = try test.state()

            // The catalog never refuses what was offered.
            let change = try await test.changes.addKeywords(choices, moving: read.moves, to: test.items(photo))
            let after = try test.keywords.all()
            moved += change.moves.count
            #expect(change.moves.count == read.moves.count, "seed \(seed), step \(step): \(text)")

            // Each part gives the photo a keyword with its last name, and nothing else changes.
            let given = try choices.map { try #require(after.id(of: $0)) }
            for (path, id) in zip(paths, given) {
                #expect(after.keyword(id: id)?.name.canonicalText == path.names.last?.canonicalText, "\(text)")
            }
            repeated += given.count - Set(given).count
            for id in Int64(1)...4 {
                let has = Set(try test.keywords.counts(ofSelection: [id]).onAll.keys)
                let had = Set(countsBefore[Int(id) - 1].keys)
                #expect(has == (id == photo ? had.union(given) : had), "seed \(seed), photo \(id): \(text)")
            }
            // Only what an answer named has another place, and it is where the answer said.
            let targets = Dictionary(uniqueKeysWithValues: read.moves.map { ($0.keywordID, $0.target) })
            for keyword in before.keywords {
                let now = try #require(after.keyword(id: keyword.id))
                #expect(now.name == keyword.name)
                #expect(now.parentID == (targets[keyword.id].map { after.id(of: $0) } ?? keyword.parentID), "\(text)")
            }
            // The places that the questions named are those where everything is afterwards.
            for keyword in before.keywords {
                let named = before.names(of: .existing(keyword.id), after: read.moves).map(\.canonicalText)
                #expect(named == after.path(of: keyword.id).map(\.name.canonicalText), "seed \(seed): \(text)")
            }
            // What a question counted for a keyword is what the moves before it leave inside.
            for question in read.questions {
                for keyword in question.namesakes where !question.changedBefore.contains(keyword.id) {
                    #expect(before.inside(keyword.id) == before.inside(keyword.id, after: question.movesBefore),
                            "seed \(seed): \(text)")
                }
            }
            // Another keyword with a name that was there needs an answer that says so.
            let wanted = Set(answers.values.compactMap { answer in
                if case .create(let choice) = answer { after.id(of: choice) } else { nil }
            })
            for new in change.newKeywords where !before.keywords(named: new.name).isEmpty {
                #expect(wanted.contains(new.id), "seed \(seed): \(text) made another \(new.name.text)")
            }
            second += wanted.count

            // A photo that has all of it already isn't a step.
            guard !AnnotationChange.keywords(change).isEmpty else { continue }
            _ = try await test.changes.undo()
            #expect(try test.state() == state, "seed \(seed): undoing \(text)")
            _ = try await test.changes.redo()
            #expect(try test.keywords.all() == after)
        }
    }
    // Otherwise nothing was tested.
    #expect(moved > 100 && second > 100 && several > 100 && repeated > 20,
            "\(moved) moved, \(second) created, \(several) picked, \(repeated) repeated")
}
