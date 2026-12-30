// Scenarios: features/collections/collection-counts.feature
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Has made-up numbers. A count can be held up, and then ends early if it is canceled, as SQLite does.
private final class MadeUpCounts: PhotoCountCatalog, @unchecked Sendable {
    private let lock = NSLock()
    private var numbers: [Int64: Int] = [:]
    private var rules: [Int64: [Int64: RuleTree]] = [:]
    private var log: [String] = []
    private var isHeld = false
    private var running = 0
    private var mostAtOnce = 0
    private var canceled = 0
    private var during: (@MainActor @Sendable () throws -> Void)?

    /// What was counted: the ID of a smart collection, or how many photos are shown of the open one.
    var counted: [String] { lock.withLock { log } }
    var mostCountsAtOnce: Int { lock.withLock { mostAtOnce } }
    var canceledCount: Int { lock.withLock { canceled } }
    var isCounting: Bool { lock.withLock { running > 0 } }

    /// - Parameter number: Nil if it can't be counted.
    func set(_ id: Int64, _ number: Int?, _ rules: [Int64: CollectionRule] = [:]) throws {
        let rules = try rules.mapValues(RuleTree.init)
        lock.withLock {
            numbers[id] = number
            self.rules[id] = rules
        }
    }

    func hold() { lock.withLock { isHeld = true } }
    func release() { lock.withLock { isHeld = false } }
    /// Happens during each count, once it has read the catalog.
    func setDuringEachCount(_ action: @escaping @MainActor @Sendable () throws -> Void) {
        lock.withLock { during = action }
    }

    private func count<Value>(_ name: String, _ value: () throws -> Value) async throws -> Value {
        let value = try lock.withLock {
            log.append(name)
            running += 1
            mostAtOnce = max(mostAtOnce, running)
            return Result { try value() }
        }
        defer { lock.withLock { running -= 1 } }
        try await lock.withLock { during }?()
        while lock.withLock({ isHeld }) {
            do {
                try await Task.sleep(for: .milliseconds(1))
            } catch {
                lock.withLock { canceled += 1 }
                throw error
            }
        }
        return try value.get()
    }

    func photoCount(inSmartCollection id: Int64) async throws -> CollectionPhotoCount {
        try await count("\(id)") {
            guard let number = numbers[id] else { throw CatalogError.storageFailure }
            return CollectionPhotoCount(
                photoCount: number, basis: CollectionCountBasis(rules: rules[id] ?? [:], keywordIDs: []))
        }
    }

    func photoCount(ofItems itemIDs: [Int64]) async throws -> Int {
        try await count("\(itemIDs.count) shown") { itemIDs.count }
    }

    func photoCounts() async throws -> [PhotoCount] { [] }
    func photoCountsOfKeywords() async throws -> [Int64: Int] { [:] }
}

private let red = ChangedAnnotations(.colorLabels(ColorLabelChange(photos: [
    .init(itemID: 1, fileSize: 1, modifiedAt: 1, before: nil, after: .red),
], matchCount: 0)))

/// Smart collections 1 to 4, of which 1 asks for red, 2 for blue, 3 uses 1, and 4 asks for videos. They have
/// 10, 20, 30 and 40 photos.
@MainActor
private struct Counts {
    let catalog = MadeUpCounts()
    let pauses = PhotoCountPauses()
    let counts: CollectionCounts

    /// - Parameter pause: Instead of `pauses`.
    init(pause: (@Sendable () async throws -> Void)? = nil) throws {
        counts = CollectionCounts(pause: pause ?? { [pauses] in await pauses.pause() })
        try catalog.set(1, 10, [1: .label(.red)])
        try catalog.set(2, 20, [2: .label(.blue)])
        try catalog.set(3, 30, [3: .not(.collection(1)), 1: .label(.red)])
        try catalog.set(4, 40, [4: .kind(.video)])
        counts.service = CountPhotosOfCollections(catalog: catalog)
    }

    /// All of them have a number.
    static func counted() async throws -> Counts {
        let new = try Counts()
        new.counts.show([1, 2, 3, 4])
        await new.finish()
        try #require(new.numbers == [1: 10, 2: 20, 3: 30, 4: 40])
        return new
    }

    var numbers: [Int64: Int] {
        Dictionary(uniqueKeysWithValues: counts.numbers.compactMap { row, number in
            if case .collection(let id) = row { (id, number) } else { nil }
        })
    }

    func finish() async { await waitUntil { counts.isUpToDate } }

    /// What was counted by the action, once everything is.
    func counted(after action: () throws -> Void) async throws -> [String] {
        let before = catalog.counted.count
        try action()
        await finish()
        return Array(catalog.counted.dropFirst(before))
    }

    /// Any count would have begun by now.
    func expectNothingBegins(_ location: SourceLocation = #_sourceLocation) async {
        let count = catalog.counted.count
        for _ in 0..<300 { await Task.yield() }
        #expect(catalog.counted.count == count, sourceLocation: location)
    }
}

// MARK: - One after the other

@MainActor
@Test func theOpenOneIsCountedFirstAndThenWhatISee() async throws {
    let new = try Counts()
    new.catalog.hold()
    new.counts.show([1, 2, 3, 4])
    #expect(new.numbers.isEmpty, "never 0 instead")
    await waitUntil { new.catalog.isCounting }
    // From now on, the user sees other rows, and a collection opens.
    new.counts.rowsInView = { [.folder(1), .collection(4)] }
    new.counts.open = .init(id: 3, itemIDs: [7, 8])
    new.catalog.release()
    await new.finish()
    // The first one ended early for the open one, and is counted again after the others.
    #expect(new.catalog.counted == ["1", "2 shown", "4", "2", "1"])
    #expect(new.catalog.mostCountsAtOnce == 1)
    #expect(new.numbers == [1: 10, 2: 20, 3: 2, 4: 40])
}

@MainActor
@Test func whatGoesFirstEndsTheCount() async throws {
    let new = try await Counts.counted()
    try new.catalog.set(1, 11, [1: .label(.red)])
    new.catalog.hold()
    let pause = AppTestGate()
    defer { pause.open() }
    new.pauses.holdNext(with: pause)
    new.counts.annotationsChanged(red)
    await waitUntil { new.catalog.isCounting }
    new.counts.scope = .none
    await waitUntil { new.catalog.canceledCount == 1 }
    #expect(new.numbers[1] == 10, "the one from before stays")
    new.catalog.release()
    await new.expectNothingBegins()

    // Quick changes one after the other don't begin a count each time.
    new.counts.scope = .all
    await new.expectNothingBegins()
    pause.open()
    await new.finish()
    #expect(new.numbers == [1: 11, 2: 20, 3: 30, 4: 40])
    #expect(new.catalog.counted.suffix(3) == ["1", "3", "1"], "it goes behind the other one")
    #expect(try await new.counted { new.counts.annotationsChanged(red) } == ["1", "3"], "and then has its place again")
}

/// Such as a slow one while the user opens one folder after the other.
@MainActor
@Test func aCountThatIsEndedAgainAndAgainHoldsUpNoOther() async throws {
    let new = try Counts()
    new.catalog.hold()
    new.counts.show([1, 2, 3, 4])
    for number in 1...5 {
        await waitUntil { new.catalog.counted.count == number }
        new.counts.scope = .none
        await waitUntil { new.catalog.canceledCount == number }
        if number == 5 { new.catalog.release() }
        new.counts.scope = .all
    }
    await new.finish()
    #expect(new.catalog.counted == ["1", "2", "3", "4", "1", "2", "3", "4", "1"])
    #expect(new.numbers == [1: 10, 2: 20, 3: 30, 4: 40])
}

@MainActor
@Test func whileIndexingOnlyThePhotosThatAreShownAreCounted() async throws {
    let new = try await Counts.counted()
    new.counts.scope = .open
    new.counts.photosChanged()
    await new.expectNothingBegins()
    let shown = new.catalog.counted.count
    new.counts.open = .init(id: 1, itemIDs: [5, 6, 7])
    await waitUntil { new.numbers[1] == 3 }
    #expect(new.catalog.counted.dropFirst(shown) == ["3 shown"])
    new.counts.scope = .all
    await new.finish()
    #expect(Set(new.catalog.counted.dropFirst(shown + 1)) == ["2", "3", "4"])
}

// MARK: - What is counted again

@MainActor
@Test func onlyWhatAChangeCanMatterToIsCountedAgain() async throws {
    let new = try await Counts.counted()
    #expect(try await new.counted { new.counts.annotationsChanged(red) } == ["1", "3"])
    #expect(try await new.counted { new.counts.annotationsChanged(ChangedAnnotations()) } == [])
    #expect(try await new.counted { new.counts.rulesChanged(of: 1) } == ["1", "3"])
    #expect(try await new.counted { new.counts.rulesChanged(of: 4) } == ["4"])
}

@MainActor
@Test func theListTellsWhichOnesThereAre() async throws {
    let new = try await Counts.counted()
    try new.catalog.set(5, 50, [5: .label(.red)])
    #expect(try await new.counted { new.counts.show([5, 1, 3, 4]) } == ["5"], "the others only moved")
    #expect(new.numbers == [1: 10, 3: 30, 4: 40, 5: 50], "2 is gone")
    // One that is deleted while it is counted gets no number afterwards.
    new.catalog.hold()
    new.counts.annotationsChanged(red)
    await waitUntil { new.catalog.isCounting }
    new.counts.show([1, 3, 4])
    new.catalog.release()
    await new.finish()
    #expect(new.numbers == [1: 10, 3: 30, 4: 40])
}

/// Nobody knows the rules of the first one yet, and its count has read the catalog already.
@MainActor
@Test func aChangeDuringACountCountsOnceMore() async throws {
    let new = try Counts()
    new.catalog.hold()
    new.counts.show([4])
    await waitUntil { new.catalog.isCounting }
    try new.catalog.set(4, 41, [4: .kind(.video)])
    new.counts.photosChanged()
    new.catalog.release()
    await new.finish()
    #expect(new.catalog.counted == ["4", "4"])
    #expect(new.numbers == [4: 41])
}

/// The count has read the catalog before the label.
@MainActor
@Test func aLabelDuringACountCountsOnceMore() async throws {
    let new = try await Counts.counted()
    let before = new.catalog.counted.count
    new.catalog.hold()
    new.counts.annotationsChanged(red)
    await waitUntil { new.catalog.isCounting }
    try new.catalog.set(1, 11, [1: .label(.red)])
    new.counts.annotationsChanged(red)
    new.catalog.release()
    await new.finish()
    #expect(new.catalog.canceledCount == 0)
    #expect(new.catalog.counted.dropFirst(before) == ["1", "3", "1"])
    #expect(new.numbers == [1: 11, 2: 20, 3: 30, 4: 40])
}

/// Photos get a red label every 2.5 seconds. Each count takes 2 seconds, and each pause 5. No time
/// really passes.
@MainActor
private final class SteadyLabeling {
    private let new: Counts
    private let end: Duration
    private var time = Duration.zero
    private var counted = 0
    private(set) var labelCount = 0
    /// What was counted before each pause.
    private(set) var rounds: [[String]] = []
    /// How many of these were over at the last label.
    private(set) var roundsWhileLabeling = 0
    /// The numbers after the first of them.
    private(set) var firstNumbers: [Int64: Int] = [:]

    init(_ new: Counts, until end: Duration) {
        self.new = new
        self.end = end
    }

    func pass(_ duration: Duration) throws {
        time += duration
        while case let next = .seconds(2.5) * (labelCount + 1), next <= min(time, end) {
            labelCount += 1
            try new.catalog.set(1, 10 + labelCount, [1: .label(.red)])
            new.counts.annotationsChanged(red)
            roundsWhileLabeling = rounds.count
        }
    }

    func pause() throws {
        if rounds.isEmpty { firstNumbers = new.numbers }
        rounds.append(Array(new.catalog.counted.dropFirst(counted)))
        counted = new.catalog.counted.count
        try pass(.seconds(5))
    }
}

@MainActor
@Test func steadyLabelingHoldsUpNoNumber() async throws {
    let pauses = PauseAction()
    let new = try Counts { try await pauses.run() }
    let labeling = SteadyLabeling(new, until: .seconds(120))
    pauses.action = { try labeling.pause() }
    new.catalog.setDuringEachCount { try labeling.pass(.seconds(2)) }
    new.counts.show([1, 2, 3, 4])
    await new.finish()

    #expect(labeling.labelCount == 48)
    #expect(labeling.rounds.first == ["1", "2", "3", "4"])
    #expect(Set(labeling.firstNumbers.keys) == [1, 2, 3, 4], "all have one after the first time")
    // Then those that ask for red go on getting theirs, and none comes twice before a pause.
    #expect(labeling.roundsWhileLabeling > 5)
    #expect(labeling.rounds.prefix(labeling.roundsWhileLabeling).allSatisfy { $0.contains("1") && $0.contains("3") })
    #expect(labeling.rounds.allSatisfy { Set($0).count == $0.count }, "\(labeling.rounds)")
    // Soon after the last label, all is counted.
    #expect(labeling.rounds.count - labeling.roundsWhileLabeling <= 2)
    #expect(new.catalog.canceledCount == 0)
    #expect(new.numbers == [1: 58, 2: 20, 3: 30, 4: 40])
}

/// What happens in each pause. The counts need it before there is something to do.
@MainActor
private final class PauseAction {
    var action: () throws -> Void = {}

    func run() throws { try action() }
}

/// It didn't ask for a label before.
@MainActor
@Test func whileOtherRulesAreCountedTheOldOnesDontDecide() async throws {
    let new = try await Counts.counted()
    try new.catalog.set(4, 41, [4: .label(.red)])
    let before = new.catalog.counted.count
    new.catalog.hold()
    new.counts.rulesChanged(of: 4)
    await waitUntil { new.catalog.isCounting }
    try new.catalog.set(4, 42, [4: .label(.red)])
    new.counts.annotationsChanged(red)
    new.catalog.release()
    await new.finish()
    #expect(new.catalog.counted.dropFirst(before) == ["4", "1", "3", "4"])
    #expect(new.numbers[4] == 42)
}

@MainActor
@Test func oneThatCantBeCountedHasNoNumber() async throws {
    let new = try await Counts.counted()
    try new.catalog.set(1, nil)
    #expect(try await new.counted { new.counts.annotationsChanged(red) } == ["1", "3"])
    #expect(new.numbers == [2: 20, 3: 30, 4: 40])
    // Nobody knows what it needs, so it is tried again after each change.
    try new.catalog.set(1, 12, [1: .label(.red)])
    let rating = ChangedAnnotations(.ratings(RatingChange(photos: [
        .init(itemID: 1, fileSize: 1, modifiedAt: 1, before: .unrated, after: .rejected),
    ], matchCount: 0)))
    #expect(try await new.counted { new.counts.annotationsChanged(rating) } == ["1"])
    #expect(new.numbers[1] == 12)
}

/// A check can go on for hours and find something again and again.
@MainActor
@Test func countingAllAgainPausesTenTimesAsLongAsItTakes() async throws {
    let new = try Counts()
    let gate = AppTestGate()
    defer { gate.open() }
    let waits = Waits()
    var time = ContinuousClock.now
    new.counts.now = { time }
    new.counts.sleep = {
        waits.add($0)
        await gate.wait()
    }
    new.counts.show([1, 2, 3, 4])
    await new.finish()

    #expect(try await new.counted { new.counts.photosChanged() } == ["1", "2", "3", "4"])
    #expect(waits.all.isEmpty, "nothing was found for long")
    // One of them takes two seconds now. Five seconds later, something else is found.
    new.catalog.hold()
    new.counts.rulesChanged(of: 4)
    await waitUntil { new.catalog.isCounting }
    time += .seconds(2)
    new.catalog.release()
    await new.finish()
    time += .seconds(5)
    let before = new.catalog.counted.count
    new.counts.photosChanged()
    new.counts.photosChanged()
    await waitUntil { !waits.all.isEmpty }
    #expect(waits.all == [.seconds(13)])
    await new.expectNothingBegins()
    // What the user changes doesn't wait.
    new.counts.annotationsChanged(red)
    await waitUntil { new.catalog.counted.dropFirst(before) == ["1", "3"] }
    gate.open()
    await new.finish()
    // These two were counted since.
    #expect(new.catalog.counted.dropFirst(before) == ["1", "3", "2", "4"])
}

private final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [Duration] = []

    var all: [Duration] { lock.withLock { waits } }
    func add(_ wait: Duration) { lock.withLock { waits.append(wait) } }
}

// MARK: - The open one

@MainActor
@Test func theOpenOneHasTheNumberOfThePhotosThatAreShown() async throws {
    let new = try await Counts.counted()
    #expect(try await new.counted { new.counts.open = .init(id: 1, itemIDs: [1, 2, 3]) } == ["3 shown"])
    #expect(new.numbers[1] == 3)
    // Its photos stay, whatever the user gives them. The one that uses it goes by the rules.
    #expect(try await new.counted { new.counts.annotationsChanged(red) } == ["3"])
    #expect(new.numbers[1] == 3)

    // Update shows others. That doesn't wait for the pause.
    let pause = AppTestGate()
    defer { pause.open() }
    new.pauses.holdNext(with: pause)
    let count = new.pauses.startedCount
    new.counts.rulesChanged(of: 4)
    await waitUntil { new.pauses.startedCount == count + 1 }
    new.counts.open = .init(id: 1, itemIDs: [1, 2])
    await waitUntil { new.numbers[1] == 2 }
    pause.open()
    await new.finish()

    // A photo can be missing now.
    #expect(try await new.counted { new.counts.photosChanged() }.first == "2 shown")
    // The rules count again once it is closed, because something has changed since.
    #expect(try await new.counted { new.counts.open = nil } == ["1"])
    #expect(new.numbers[1] == 10)
    // And not if nothing has. When it opens, it shows what its rules find.
    #expect(try await new.counted { new.counts.open = .init(id: 1, itemIDs: Array(1...10)) } == ["10 shown"])
    #expect(try await new.counted { new.counts.open = nil } == [])
    #expect(new.numbers[1] == 10)
}
