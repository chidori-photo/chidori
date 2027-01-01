// Matching goes past the file sizes about which nothing can be decided yet (issue #1166, decision 0017,
// section 4). It has to do the same as if it looked at every photo of them.
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private let original = "Library/Src/original.jpg"
private let moved = "Library/New/moved.jpg"
private let unread = "Library/New/unread.jpg"

/// A labeled photo has moved, and a new photo of the same size has no fingerprint yet. Before and after that
/// size come others that wait too.
private func makeWaitingLibrary() async throws -> MoveLibrary {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Src", "Library/New")
    nas.addFile(original, size: 500, content: "a")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label(original)
    nas.move(original, to: moved)
    nas.addFile(unread, size: 500, content: "b")
    let otherSizes = (490..<510).filter { $0 != 500 }
    for size in otherSizes {
        nas.addFile("Library/New/\(size) new.jpg", size: Int64(size), content: "c")
        nas.addFile("Library/New/\(size) unread.jpg", size: Int64(size), content: "d")
    }
    for folder in ["Library/Src", "Library/New"] { _ = try await library.rescan(folder, policy: .folderOpen) }
    try library.saveFingerprints(moved)
    for size in otherSizes { try library.saveFingerprints("Library/New/\(size) new.jpg") }
    return library
}

@Test func matchingReadsNoPhotoOfASizeThatHasToWait() async throws {
    let library = try await makeWaitingLibrary()
    let store = CountingStore(base: library.catalog.database)
    let before = try library.allItems()
    var rescan = ScheduledRescan()
    try await library.indexer(reading: store, batchSize: 4).matchLeftovers(&rescan)
    #expect(store.waitingSizes == Array(490..<510))
    // Two photos have each size, and a step ends after four photos.
    let steps = store.matchingReads.filter { if case .nextSize = $0 { true } else { false } }
    #expect(steps == stride(from: 491, to: 510, by: 2).map { .nextSize($0) } + [.nextSize(nil)])
    #expect(!store.matchingReads.contains { if case .items = $0 { true } else { false } })
    #expect(try library.allItems() == before)
}

@Test(arguments: ["has a fingerprint", "can't be read", "is gone"])
func aSizeIsMatchedInTheNextRoundAfterItsLastPhoto(last: String) async throws {
    let library = try await makeWaitingLibrary()
    let id = try library.item(original).id
    let store = CountingStore(base: library.catalog.database)
    let indexer = library.indexer(reading: store, batchSize: 3)
    var rescan = ScheduledRescan()
    try await indexer.matchLeftovers(&rescan)
    #expect(try library.labels(moved) == [nil])

    rescan = ScheduledRescan()
    switch last {
    case "has a fingerprint": try library.saveFingerprints(unread)
    case "can't be read": rescan.recordHashFailure(of: try library.item(unread))
    default: try library.catalog.database.markMediaItemsMissing(ids: [library.item(unread).id])
    }
    try await indexer.matchLeftovers(&rescan)
    #expect(try library.item(moved).id == id)
    #expect(try library.labels(moved) == [.red])
    // The others still wait.
    for size in [490, 509] { #expect(try library.item("Library/New/\(size) new.jpg").isProvisional) }
}

/// The size that is being read has a photo that couldn't be read before. Meanwhile, the last photo of the
/// next size gets its fingerprint. So what the catalog said about that size before no longer holds.
@Test func aSizeThatNoLongerWaitsIsMatchedInTheSameRound() async throws {
    let library = try await makeWaitingLibrary()
    let store = CountingStore(base: library.catalog.database)
    let isSaved = Mutex(false)
    store.setAfterMatchingRead { read in
        guard case .items = read, isSaved.withLock({ let wasSaved = $0; $0 = true; return !wasSaved }) else { return }
        #expect(throws: Never.self) { try library.saveFingerprints(unread) }
    }
    var rescan = ScheduledRescan()
    rescan.recordHashFailure(of: try library.item("Library/New/499 unread.jpg"))
    try await library.indexer(reading: store).matchLeftovers(&rescan)
    #expect(isSaved.withLock { $0 })
    #expect(try library.labels(moved) == [.red])
}

/// The catalog doesn't know which photos couldn't be read. Sizes after those must not be asked for twice.
@Test func eachSizeIsAskedForOnceAlsoAfterAPhotoThatCouldNotBeRead() async throws {
    let library = try await makeWaitingLibrary()
    let store = CountingStore(base: library.catalog.database)
    let indexer = library.indexer(reading: store)
    // Of this size, only the photo that couldn't be read is left, so there is nothing to match.
    try library.catalog.database.markMediaItemsMissing(ids: [library.item("Library/New/505 new.jpg").id])
    var expected = (490..<510).filter { $0 != 505 }.map(Int64.init)
    for _ in 0..<2 {
        var rescan = ScheduledRescan()
        for size in [505, 495] {
            rescan.recordHashFailure(of: try library.item("Library/New/\(size) unread.jpg"))
        }
        let count = store.waitingSizes.count
        try await indexer.matchLeftovers(&rescan)
        #expect(Array(store.waitingSizes.dropFirst(count)) == expected)
        // It was compared, so it is an ordinary photo in the second round.
        #expect(try !library.item("Library/New/495 new.jpg").isProvisional)
        for size in [494, 496] { #expect(try library.item("Library/New/\(size) new.jpg").isProvisional) }
        expected.removeAll { $0 == 495 }
    }
}

/// The labeled photo is in the place of another one, which moved too. Only the size of that one has to
/// wait. If nobody looked there, the copy would seem to be the only new file like the labeled photo.
@Test func aCopyGetsNoLabelIfItsPhotoIsInAPlaceOfASizeThatWaits() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Src", "Library/Stay", "Library/New")
    nas.addFile("Library/Stay/place.jpg", size: 500, content: "b")
    nas.addFile(original, size: 900, content: "a")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label(original)
    nas.move("Library/Stay/place.jpg", to: "Library/New/photo.jpg")
    nas.move(original, to: "Library/Stay/place.jpg")
    nas.addFile("Library/New/copy.jpg", size: 900, content: "a")
    nas.addFile(unread, size: 500, content: "c")
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    try library.saveFingerprints("Library/New/photo.jpg", "Library/New/copy.jpg")

    var rescan = ScheduledRescan()
    try await library.indexer(reading: CountingStore(base: library.catalog.database)).matchLeftovers(&rescan)
    #expect(try library.labels("Library/New/copy.jpg") == [nil])
    #expect(try library.allItems().filter { $0.colorLabel != nil }.map(\.path.displayPath) == [original])
}

private struct RandomRound: Equatable {
    var items: [[MediaItem]] = []
    var changes: [FoundChanges] = []
    var lookups: [[String]] = []
    /// What isn't compared.
    struct Numbers: Equatable {
        var waiting = 0
        var moved = 0
        var gone = 0
    }
}

/// Compares three rounds of matching with what they do if they look at every photo of all sizes, as before.
/// Photos moved, were copied, took the places of others, can't be read, or are in folders that failed.
@Test func goingPastWaitingSizesChangesNothing() async throws {
    var numbers = RandomRound.Numbers()
    for seed: UInt64 in 0..<120 {
        let (round, some) = try await matchRandomLibrary(seed: seed, looksAtAll: false)
        let (all, none) = try await matchRandomLibrary(seed: seed, looksAtAll: true)
        #expect(round == all, "seed \(seed)")
        #expect(none.waiting == 0)
        numbers.waiting += some.waiting
        numbers.moved += some.moved
        numbers.gone += some.gone
    }
    // Otherwise the test would show nothing.
    #expect(min(numbers.waiting, numbers.moved, numbers.gone) > 100, "\(numbers)")
}

private func matchRandomLibrary(
    seed: UInt64, looksAtAll: Bool
) async throws -> (round: RandomRound, numbers: RandomRound.Numbers) {
    var random = SplitMix64(seed: 1_166 + seed)
    func isOne(in count: Int) -> Bool { Int.random(in: 0..<count, using: &random) == 0 }
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/A", "Library/B", "Library/New", "Library/Failed")
    var number = 0
    /// Twelve contents of six sizes. Two times, so some are twins.
    func addFile(in folder: String) throws {
        number += 1
        let content = Int.random(in: 0..<12, using: &random)
        nas.addFile(
            "\(folder)/\(number).jpg", size: 500 + Int64(content / 2), modified: isOne(in: 2) ? 1_000 : 5_000,
            content: try #require("0123456789ab".dropFirst(content).first))
    }
    func present() throws -> [MediaItem] {
        try library.allItems().filter { !$0.isMissing && !$0.path.displayPath.hasPrefix("Library/Other") }
            .sorted { $0.id < $1.id }
    }
    for _ in 0..<10 { try addFile(in: isOne(in: 2) ? "Library/A" : "Library/B") }
    try await library.indexEverything()
    try await library.rescanAll()
    for item in try present() where isOne(in: 2) { try library.label(item.path.displayPath) }

    // The names in the new folder say nothing about where a photo came from.
    for item in try present() where isOne(in: 3) {
        number += 1
        nas.move(item.path.displayPath, to: "Library/New/\(number).jpg")
        if isOne(in: 2), let other = try present().first(where: { nas.content($0.path.displayPath) != nil }) {
            nas.move(other.path.displayPath, to: item.path.displayPath)
        }
    }
    for _ in 0..<6 { try addFile(in: "Library/New") }
    for _ in 0..<2 { try addFile(in: "Library/Failed") }
    for folder in ["Library/New", "Library/Failed"] { _ = try await library.rescan(folder, policy: .folderOpen) }
    if isOne(in: 2) { _ = try await library.rescan("Library/A", policy: .folderOpen) }
    let isDone = isOne(in: 2)
    try library.catalog.database.write { db in
        try db.execute(sql: """
            UPDATE folders SET index_state = ?, failure = 'unreadable', listed_modified_at = NULL,
                last_checked_at = CASE WHEN ? THEN last_checked_at END
            WHERE display_path = 'Library/Failed'
            """, arguments: [isDone ? "stale" : "notIndexed", isDone])
    }

    let labels = try library.allItems().filter { $0.colorLabel != nil }
    let store = CountingStore(base: library.catalog.database)
    if looksAtAll { store.hideWaitingSizes() }
    let indexer = library.indexer(reading: store, batchSize: Int.random(in: 1...8, using: &random))
    var round = RandomRound()
    var numbers = RandomRound.Numbers()
    for _ in 0..<3 {
        var rescan = ScheduledRescan()
        // As if the check had tried it already, or no label would move while that is still to come.
        rescan.checkedFolderIDs.insert(try library.folder("Library/Failed").id)
        for item in try present() where item.contentFingerprint == nil {
            switch Int.random(in: 0..<6, using: &random) {
            case 0...2:
                if nas.content(item.path.displayPath) != nil { try library.saveFingerprints(item.path.displayPath) }
            case 3: rescan.recordHashFailure(of: item)
            default: break
            }
        }
        let missingCount = try library.missingPaths().count
        let lookupCount = nas.lookups.count
        try await indexer.matchLeftovers(&rescan)
        round.items.append(try library.allItems().sorted { $0.id < $1.id })
        round.changes.append(rescan.changes)
        // Several are looked up at once, in any order.
        round.lookups.append(nas.lookups.dropFirst(lookupCount).sorted())
        numbers.gone += max(0, try library.missingPaths().count - missingCount)
    }
    numbers.waiting = store.waitingSizes.count
    let places = Dictionary(uniqueKeysWithValues: labels.map { ($0.id, $0.path) })
    numbers.moved = try library.allItems().count { item in places[item.id].map { $0 != item.path } ?? false }
    return (round, numbers)
}
