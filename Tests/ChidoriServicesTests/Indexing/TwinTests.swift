// Covers photos that look alike to a listing in features/labeling/labels-and-moves.feature
// (decision 0017, section 8).
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// The files that were read for a fingerprint. A class, because the NAS and the test share it.
private final class ReadLog: Sendable {
    private let log = Mutex<[String]>([])

    var paths: [String] { log.withLock { $0 } }

    func add(_ path: String) { log.withLock { $0.append(path) } }

    func takeAll() -> [String] {
        log.withLock { paths in
            defer { paths = [] }
            return paths
        }
    }
}

/// Photos with one size and one modification time, named after their contents.
///
/// `labels` says which ones the user labeled. Those without a label have no fingerprint yet
/// if `areHashed` is false, as most photos after a first index.
private struct TwinLibrary {
    /// Whether all photos are in one folder, or each in one of its own.
    let isOneFolder: Bool
    let library: MoveLibrary
    let labels: [Character: Label]
    let ids: [Character: Int64]
    /// The files that were read for a fingerprint since the library was ready.
    let reads = ReadLog()

    init(
        _ letters: String = "abc", labels: [Character: Label], isOneFolder: Bool = false, areHashed: Bool = true
    ) async throws {
        self.isOneFolder = isOneFolder
        self.labels = labels
        // The closures below can't use `self` before all of its properties are set.
        let library = try MoveLibrary()
        self.library = library
        library.nas.addFolders("Library/One")
        for letter in letters + "n" { library.nas.addFolders("Library/\(letter)") }
        for letter in letters { library.nas.addTwin(Self.path(letter, isOneFolder), letter) }
        try await library.indexEverything()
        if areHashed { try await library.rescanAll() }
        for (letter, label) in labels { try library.label(Self.path(letter, isOneFolder), label) }
        let paths = labels.keys.map { Self.path($0, isOneFolder) }
        await library.indexer.readFingerprints(ofItems: try paths.map { try library.item($0).id })
        await library.indexer.waitForFingerprints()
        ids = try Dictionary(uniqueKeysWithValues: letters.map { letter in
            (letter, try library.item(Self.path(letter, isOneFolder)).id)
        })
    }

    private static func path(_ letter: Character, _ isOneFolder: Bool) -> String {
        isOneFolder ? "Library/One/\(letter).jpg" : "Library/\(letter)/photo.jpg"
    }

    func path(_ letter: Character) -> String { Self.path(letter, isOneFolder) }

    /// Moves photos all at once: "ab ba" swaps two of them.
    func rearrange(_ moves: String) {
        let moves = moves.split(separator: " ").map { (from: $0.first!, to: $0.last!) }
        for move in moves { library.nas.move(path(move.from), to: "Library/moving-\(move.from)") }
        for move in moves { library.nas.move("Library/moving-\(move.from)", to: path(move.to)) }
    }

    func recordReads() {
        library.nas.setBeforeHash { [reads] path in reads.add(path) }
    }

    /// The labels of what is present at a place.
    func presentLabels(_ letter: Character) throws -> [Label?] {
        try library.items(path(letter)).filter { !$0.isMissing }.map(\.colorLabel)
    }

    /// Checks that every label is on its photo, wherever that is, and that no item stands
    /// for another photo than the file in its place.
    func expectLabelsOnTheirPhotos(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let present = try library.allItems().filter { !$0.isMissing && $0.fileSize == 200 }
        for item in present {
            let content = try #require(library.nas.content(item.path.displayPath), comment, sourceLocation: sourceLocation)
            #expect(item.colorLabel == labels[content], comment, sourceLocation: sourceLocation)
            if labels[content] != nil {
                #expect(item.id == ids[content], comment, sourceLocation: sourceLocation)
            }
            #expect(item.contentFingerprint == (try fingerprint(content, size: 200)), comment, sourceLocation: sourceLocation)
        }
        #expect(present.allSatisfy { !$0.isProvisional }, comment, sourceLocation: sourceLocation)
    }
}

private extension FakeNAS {
    func addTwin(_ path: String, _ content: Character, modified: Int64 = 5_000) {
        addFile(path, size: 200, modified: modified, content: content)
    }
}

/// Every choice of labeled photos among a, b and c, except none.
private let labelings: [[Character: Label]] = [
    ["a": .red], ["b": .blue], ["c": .green],
    ["a": .red, "b": .blue], ["a": .red, "c": .green], ["b": .blue, "c": .green],
    ["a": .red, "b": .blue, "c": .green],
]

/// Photos without a label can change places without anyone noticing.
private func movesALabeledPhoto(_ moves: String, _ labels: [Character: Label]) -> Bool {
    moves.split(separator: " ").contains { labels[$0.first!] != nil }
}

// MARK: - Changing places

@Test(arguments: ["ab ba", "ab bc ca", "ac cb ba", "cn bc ab"], labelings)
private func labelsFollowTwinsThatChangePlaces(moves: String, labels: [Character: Label]) async throws {
    guard movesALabeledPhoto(moves, labels) else { return }
    for isOneFolder in [true, false] {
        for areHashed in [true, false] {
            // The user may open a folder before the check, which notices nothing.
            for opened in ["Library/a", "Library/b", nil] {
                let twins = try await TwinLibrary(labels: labels, isOneFolder: isOneFolder, areHashed: areHashed)
                twins.rearrange(moves)
                if let opened { _ = try await twins.library.rescan(opened, policy: .folderOpen) }
                try await twins.library.rescanAll()

                let comment: Comment = "one folder: \(isOneFolder), hashed: \(areHashed), \(opened ?? "none") first"
                try twins.expectLabelsOnTheirPhotos(comment)
                #expect(try twins.library.allItems().count { $0.colorLabel != nil } == labels.count, comment)
                // One without a label or a fingerprint can't be found again.
                let missing = try twins.library.allItems().filter { $0.isMissing && $0.isAnnotated }
                #expect(missing.isEmpty, comment)
            }
        }
    }
}

@Test func aKeywordFollowsATwinToo() async throws {
    let twins = try await TwinLibrary(labels: [:])
    let library = twins.library
    try library.give("Rome", to: library.item(twins.path("a")))
    twins.rearrange("ab ba")
    try await library.rescanAll()

    #expect(try library.item(twins.path("b")).id == twins.ids["a"])
    #expect(try library.names(twins.path("b")) == [["Rome"]])
    #expect(try library.names(twins.path("a")) == [[]])
}

/// The photo in b was deleted, and the one in a took its place.
@Test(arguments: [["a": .red], ["b": .blue], ["a": .red, "b": .blue]] as [[Character: Label]], [nil, "a", "b"] as [Character?])
private func labelFollowsATwinIntoThePlaceOfOneThatIsGone(labels: [Character: Label], opened: Character?) async throws {
    let twins = try await TwinLibrary(labels: labels)
    twins.library.nas.remove(twins.path("b"))
    twins.rearrange("ab")
    if let opened { _ = try await twins.library.rescan("Library/\(opened)", policy: .folderOpen) }
    try await twins.library.rescanAll()

    try twins.expectLabelsOnTheirPhotos("\(labels)")
    #expect(try twins.presentLabels("b") == [labels["a"]])
    // The label of the deleted photo is still there, but on no other photo.
    let missing = try twins.library.allItems().filter { $0.isMissing && $0.colorLabel != nil }
    #expect(missing.map(\.id) == (labels["b"] == nil ? [] : [twins.ids["b"]]))
}

/// The labeled photo was deleted, and a check has seen that. Then another photo that looks
/// like it takes its place.
@Test(arguments: ReplacementCheck.allCases)
private func aMissingPhotoDoesNotComeBackForItsTwin(check: ReplacementCheck) async throws {
    let twins = try await TwinLibrary(labels: ["a": .red, "b": .blue])
    let library = twins.library
    library.nas.remove(twins.path("a"))
    try await library.rescanAll()
    twins.rearrange("ba")

    try await library.run(check, in: "Library/a")
    #expect(try twins.presentLabels("a").contains(.red) == false)
    try await library.rescanAll()

    try twins.expectLabelsOnTheirPhotos("\(check)")
    #expect(try twins.presentLabels("a") == [.blue])
    #expect(try library.allItems().filter(\.isMissing).map(\.id) == [twins.ids["a"]])
}

/// The same photo does come back, also if it has a twin.
@Test func aMissingPhotoWithATwinComesBack() async throws {
    let twins = try await TwinLibrary(labels: ["a": .red])
    let library = twins.library
    library.nas.move(twins.path("a"), to: "Elsewhere/a.jpg")
    try await library.rescanAll()
    #expect(try library.missingPaths() == [twins.path("a")])
    library.nas.move("Elsewhere/a.jpg", to: twins.path("a"))
    _ = try await library.rescan("Library/a", policy: .folderOpen)
    #expect(try twins.presentLabels("a") == [.red])
    #expect(try library.item(twins.path("a")).id == twins.ids["a"])
}

/// The folder of the labeled photo is gone, and the photo is where its twin was.
@Test func labelLeavesAMissingFolderForThePlaceOfATwin() async throws {
    let twins = try await TwinLibrary(labels: ["a": .red])
    twins.rearrange("ab")
    twins.library.nas.remove("Library/a")
    try await twins.library.rescanAll()
    try twins.expectLabelsOnTheirPhotos("")
    #expect(try twins.presentLabels("b") == [.red])
}

/// A new photo has the fingerprint of one that still seems to be in its place. Only that
/// folder is checked, as after an index job.
@Test func aCheckForNewPhotosDoesNotTakeAMovedTwinForACopy() async throws {
    let twins = try await TwinLibrary(labels: ["a": .red, "b": .blue])
    twins.rearrange("an ba")
    var check = ScheduledRescan(newPhotosIn: [try twins.library.folder("Library/n").id], since: 0)
    try await twins.library.indexer.rescanScheduledFolders(&check)

    #expect(try twins.presentLabels("n") == [.red])
    #expect(try twins.presentLabels("a") == [.blue])
}

/// The catalog has never seen the photo that is in the place of the labeled one. But the new
/// place of the labeled one is noticed.
@Test func labelFollowsAPhotoThatSwappedWithAnUnknownTwin() async throws {
    let twins = try await TwinLibrary("a", labels: ["a": .red])
    twins.rearrange("an")
    twins.library.nas.addTwin(twins.path("a"), "d")
    try await twins.library.rescanAll()
    try twins.expectLabelsOnTheirPhotos("")
    #expect(try twins.presentLabels("n") == [.red])
}

/// The labeled photo was found in its new place and read there, but not matched yet, as after a
/// check that was interrupted. Then it swaps that place with a twin.
@Test(arguments: [true, false])
func labelFollowsAPhotoThatMovedOnBeforeItWasMatched(canBeRead: Bool) async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red])
    let library = twins.library
    twins.rearrange("an")
    for folder in ["Library/a", "Library/n"] { _ = try await library.rescan(folder, policy: .folderOpen) }
    #expect(try library.catalog.database.saveFingerprint(fingerprint("a", size: 200), of: library.item(twins.path("n"))))
    twins.rearrange("nb bn")
    if !canBeRead {
        library.nas.setBeforeHash { [path = twins.path("n")] in
            if $0 == path { throw ContentHashingError.fileChanged }
        }
    }

    // Matching comes first. It must not trust what was read before the swap.
    var check = ScheduledRescan()
    try await library.indexer.matchLeftovers(&check)
    #expect(try twins.presentLabels("n") == [nil])
    library.nas.setBeforeHash(nil)
    try await library.indexer.rescanScheduledFolders(&check)
    try twins.expectLabelsOnTheirPhotos("")
    #expect(try twins.presentLabels("b") == [.red])
}

/// Whatever the limit cuts off, the photo whose place was taken is followed at once.
@Test func labelsOfSwappedTwinsFollowInTheSameCheckAtTheLimit() async throws {
    let twins = try await TwinLibrary(labels: ["a": .red, "b": .blue])
    twins.rearrange("ab ba")
    try await twins.library.indexer.rescanScheduledFolders(hashingLimit: 1)
    try twins.expectLabelsOnTheirPhotos("")
    #expect(try twins.presentLabels("b") == [.red])
}

/// The user opens a folder while a check reads one of the twins.
@Test(.timeLimit(.minutes(1)), arguments: 1...4)
func openingAFolderWhileTwinsAreReadKeepsTheirLabels(number: Int) async throws {
    let twins = try await TwinLibrary(labels: ["a": .red, "b": .blue, "c": .green])
    twins.rearrange("ab bc ca")
    let count = Mutex(0)
    let task = Mutex<Task<ScheduledRescan, Never>?>(nil)
    twins.library.nas.setBeforeHash { _ in
        guard count.withLock({ $0 += 1; return $0 == number }) else { return }
        task.withLock { $0 }?.cancel()
    }
    let running = task.withLock { task in
        let new = Task { [library = twins.library] in
            var check = ScheduledRescan()
            await #expect(throws: CancellationError.self) {
                try await library.indexer.rescanScheduledFolders(&check)
            }
            return check
        }
        task = new
        return new
    }
    var check = await running.value
    twins.library.nas.setBeforeHash(nil)
    for item in try twins.library.allItems() {
        guard let label = item.colorLabel else { continue }
        #expect(item.id == twins.ids[try #require(twins.labels.first { $0.value == label }?.key)])
    }
    try await twins.library.indexer.rescanScheduledFolders(&check)
    try twins.expectLabelsOnTheirPhotos("")
    #expect(try twins.library.missingPaths().isEmpty)
}

// MARK: - Nothing is decided

private enum ReadProblem: CaseIterable {
    case unreadable, changesMeanwhile, outage
}

@Test(arguments: ReadProblem.allCases)
private func twinsThatCannotBeReadStayAsTheyAre(problem: ReadProblem) async throws {
    let twins = try await TwinLibrary(labels: ["a": .red])
    let library = twins.library
    twins.rearrange("ab ba")
    let before = try library.allItems()
    let tried = Mutex(0)
    library.nas.setBeforeHash { [nas = library.nas] path in
        tried.withLock { $0 += 1 }
        switch problem {
        case .unreadable: throw ContentHashingError.permissionDenied
        case .changesMeanwhile: throw ContentHashingError.fileChanged
        case .outage:
            nas.setConnected(false)
            throw ContentHashingError.ioFailure(5)
        }
    }
    if problem == .outage {
        await #expect(throws: IndexingError.self) { try await library.rescanAll() }
    } else {
        try await library.rescanAll()
    }
    #expect(tried.withLock { $0 } == 1)
    #expect(try library.allItems() == before)

    library.nas.setBeforeHash(nil)
    library.nas.setConnected(true)
    try await library.rescanAll()
    try twins.expectLabelsOnTheirPhotos("\(problem)")
    #expect(try twins.presentLabels("b") == [.red])
}

/// One read fails, whichever it is: the first one of a twin, or the one after its details. With
/// a limit of 1, matching reads the second twin.
@Test(arguments: 1...4, [50_000, 1])
func aTwinThatCannotBeReadOnceFollowsInTheNextCheck(number: Int, limit: Int) async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red, "b": .blue])
    twins.rearrange("ab ba")
    let count = Mutex(0)
    twins.library.nas.setBeforeHash { _ in
        if count.withLock({ $0 += 1; return $0 == number }) { throw ContentHashingError.fileChanged }
    }
    try await twins.library.indexer.rescanScheduledFolders(hashingLimit: limit)
    for item in try twins.library.allItems() {
        guard let label = item.colorLabel else { continue }
        #expect(item.id == twins.ids[label == .red ? "a" : "b"])
    }
    twins.library.nas.setBeforeHash(nil)
    try await twins.library.rescanAll()
    try twins.expectLabelsOnTheirPhotos("read \(number)")
    #expect(try twins.library.missingPaths().isEmpty)
}

/// The limit ends the check after the first twin. Its new photo looks like a copy of the second
/// one, whose place can't be read, or only once. It has to stay new until that can be read, or
/// the second label would never find its photo.
@Test(arguments: [1, 2])
func aNewPhotoWaitsForATwinThatCannotBeRead(firstFailure: Int) async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red, "b": .blue])
    twins.rearrange("ab ba")
    let count = Mutex(0)
    twins.library.nas.setBeforeHash { [path = twins.path("b")] in
        if $0 == path, count.withLock({ $0 += 1; return $0 >= firstFailure }) {
            throw ContentHashingError.fileChanged
        }
    }
    try await twins.library.indexer.rescanScheduledFolders(hashingLimit: 1)
    #expect(count.withLock { $0 } >= firstFailure)
    #expect(try twins.presentLabels("a") == [nil])
    #expect(try twins.presentLabels("b") == [.blue])

    twins.library.nas.setBeforeHash(nil)
    try await twins.library.rescanAll()
    try twins.expectLabelsOnTheirPhotos("")
    #expect(try twins.library.missingPaths().isEmpty)
}

/// Nobody can tell whether the labeled photo is back or its twin is there. So the file gets no
/// item until it can be read.
@Test(arguments: ReplacementCheck.allCases)
private func aFileInThePlaceOfAMissingPhotoWaitsUntilItCanBeRead(check: ReplacementCheck) async throws {
    let twins = try await TwinLibrary(labels: ["a": .red, "b": .blue])
    let library = twins.library
    library.nas.remove(twins.path("a"))
    try await library.rescanAll()
    twins.rearrange("ba")
    library.nas.setBeforeHash { _ in throw ContentHashingError.permissionDenied }
    try await library.run(check, in: "Library/a")
    #expect(try twins.presentLabels("a").isEmpty)

    library.nas.setBeforeHash(nil)
    try await library.rescanAll()
    try twins.expectLabelsOnTheirPhotos("\(check)")
    #expect(try twins.presentLabels("a") == [.blue])
}

// MARK: - A time that differs by less than a second

private let laterPlace = "Library/a/photo.jpg"

@Test(arguments: ReplacementCheck.allCases, [true, false])
private func anotherPhotoWithNearlyTheSameTimeDoesNotGetTheLabel(check: ReplacementCheck, wasMissing: Bool) async throws {
    let twins = try await TwinLibrary("a", labels: ["a": .red])
    let library = twins.library
    if wasMissing {
        library.nas.remove(laterPlace)
        try await library.rescanAll()
    }
    // Nothing in the catalog is like it.
    library.nas.addTwin(laterPlace, "d", modified: 5_400)
    try await library.run(check, in: "Library/a")

    let labeled = try library.allItems().filter { $0.colorLabel != nil }
    #expect(labeled.map(\.id) == [twins.ids["a"]])
    #expect(labeled.allSatisfy { $0.isMissing })
    #expect(try twins.presentLabels("a") == [nil])
}

/// The fingerprint decides once. Then the item has the new time.
@Test(arguments: ReplacementCheck.allCases)
private func aLabeledPhotoWithNearlyTheSameTimeIsReadOnce(check: ReplacementCheck) async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red])
    let library = twins.library
    library.nas.addTwin(laterPlace, "a", modified: 5_400)
    library.nas.addTwin("Library/b/photo.jpg", "b", modified: 5_400)
    twins.recordReads()
    try await library.run(check, in: "Library/a")
    #expect(twins.reads.paths == [laterPlace])
    #expect(try library.item(laterPlace).id == twins.ids["a"])
    #expect(try library.item(laterPlace).modifiedAt == 5_400)

    _ = try await library.rescan("Library/a", policy: .folderOpen)
    #expect(twins.reads.paths == [laterPlace])
}

@Test func aPhotoWithNearlyTheSameTimeThatCannotBeReadStaysAsItIs() async throws {
    let twins = try await TwinLibrary("a", labels: ["a": .red])
    let library = twins.library
    let before = try library.item(laterPlace)
    library.nas.addTwin(laterPlace, "d", modified: 5_400)
    library.nas.setBeforeHash { _ in throw ContentHashingError.permissionDenied }
    _ = try await library.rescan("Library/a", policy: .folderOpen)
    try await library.rescanAll()
    try await library.indexEverything()
    #expect(try library.item(laterPlace) == before)

    library.nas.setBeforeHash(nil)
    try await library.rescanAll()
    #expect(try library.missingPaths() == [laterPlace])
}

/// Nothing is known about the photo that got the label, so it stays as before.
@Test func aLabeledPhotoWithoutAFingerprintKeepsItsLabelAtNearlyTheSameTime() async throws {
    let library = try await makeLabeledInbox(isHashed: false)
    let before = try library.item(inbox)
    library.nas.addFile(inbox, size: before.fileSize, modified: before.modifiedAt + 400, content: "a")
    library.nas.setBeforeHash { Issue.record("read \($0) for a fingerprint") }
    _ = try await library.rescan("Library/Inbox", policy: .folderOpen)
    #expect(try library.item(inbox) == before)
}

// MARK: - What is read

/// Only a labeled photo with a twin is read. A copy is none, because it doesn't matter
/// which of two photos with the same content is where.
@Test func onlyLabeledTwinsAreReadAgain() async throws {
    let twins = try await TwinLibrary("abc", labels: ["a": .red])
    let library = twins.library
    library.nas.addFile("Library/One/alone.jpg", size: 300, modified: 5_000, content: "d")
    library.nas.addFile("Library/One/othertime.jpg", size: 200, modified: 6_000, content: "d")
    library.nas.addFile("Library/One/original.jpg", size: 400, modified: 5_000, content: "e")
    library.nas.addFile("Library/One/copy.jpg", size: 400, modified: 5_000, content: "e")
    library.nas.addFile("Library/One/twin1.jpg", size: 500, modified: 5_000, content: "f")
    library.nas.addFile("Library/One/twin2.jpg", size: 500, modified: 5_000, content: "0")
    try await library.rescanAll()
    try library.label("Library/One/alone.jpg")
    try library.label("Library/One/othertime.jpg")
    try library.label("Library/One/original.jpg")
    twins.recordReads()

    let before = try library.allItems()
    let writes = library.catalog.writer.batchSizes.count
    library.nas.setBeforeMetadata { Issue.record("read the metadata of \($0)") }
    try await library.rescanAll()
    #expect(twins.reads.paths == [twins.path("a")])
    #expect(try library.allItems() == before)
    #expect(library.catalog.writer.batchSizes.count == writes)
    #expect(library.nas.lookups.isEmpty)

    // Swapped photos without a label aren't noticed, and don't matter.
    library.nas.move("Library/One/twin1.jpg", to: "Library/moving")
    library.nas.move("Library/One/twin2.jpg", to: "Library/One/twin1.jpg")
    library.nas.move("Library/moving", to: "Library/One/twin2.jpg")
    try await library.rescanAll()
    #expect(twins.reads.paths == [twins.path("a"), twins.path("a")])
}

/// Eight labeled twins, and at most three reads in each check.
@Test func allTwinsAreReadOverSeveralChecks() async throws {
    let letters = "abcdef12"
    let twins = try await TwinLibrary(letters, labels: Dictionary(uniqueKeysWithValues: letters.map { ($0, .red) }))
    let library = twins.library
    twins.recordReads()

    // They go on minutes later, each with the memory of the one before.
    var all: [String] = []
    var check = ScheduledRescan(hashingLimit: 3)
    try await library.indexer.rescanScheduledFolders(&check)
    var count = 1
    while check.hasReachedLimit {
        try #require(count < 10)
        let reads = twins.reads.takeAll()
        #expect(reads.count == 3)
        all += reads
        check = ScheduledRescan(continuing: check, hashingLimit: 3)
        library.clock.advance(by: 1_000)
        try await library.indexer.rescanScheduledFolders(&check)
        count += 1
    }
    all += twins.reads.takeAll()
    #expect(all.sorted() == letters.map { twins.path($0) }.sorted())
    #expect(count == 3)

    // After quitting nothing is remembered, but the folders that weren't reached come first.
    all = []
    for _ in 0..<3 {
        library.clock.advance(by: 1_000)
        try await library.indexer.rescanScheduledFolders(hashingLimit: 3)
        all += twins.reads.takeAll()
    }
    #expect(Set(all).count == letters.count)
}

@Test func aCheckForNewPhotosReadsNoTwinsAgain() async throws {
    let twins = try await TwinLibrary(labels: ["a": .red])
    twins.recordReads()
    let folders = Set(try "abc".map { try twins.library.folder("Library/\($0)").id })
    var check = ScheduledRescan(newPhotosIn: folders, since: 0)
    try await twins.library.indexer.rescanScheduledFolders(&check)
    #expect(twins.reads.paths.isEmpty)
}

/// A labeled photo is gone. It may be in the place of any of its many twins.
@Test func onlySomeTwinsOfAPhotoThatLeftAreReadAtOnce() async throws {
    let twins = try await TwinLibrary("a", labels: ["a": .red])
    let library = twins.library
    let count = 1_050
    for number in 0..<count { library.nas.addTwin("Library/One/\(number).jpg", "b") }
    try await library.rescanAll()
    library.nas.remove(twins.path("a"))
    twins.recordReads()

    // Those that the photo's own folder leads to, after the check of all folders.
    try await library.rescanAll()
    #expect(twins.reads.takeAll().count == 1_000)
    // The next check reads them with their folder, and counts them.
    try await library.rescanAll()
    #expect(Set(twins.reads.takeAll()).count == count)
}

/// The photo itself was found, so nobody has to know what is in the place of its twin.
@Test func aTwinThatCannotBeReadDoesNotHoldUpAMovedPhoto() async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red])
    twins.library.nas.setBeforeHash { [path = twins.path("b")] in
        if $0 == path { throw ContentHashingError.permissionDenied }
    }
    twins.rearrange("an")
    try await twins.library.rescanAll()
    #expect(try twins.presentLabels("n") == [.red])
    #expect(try twins.library.missingPaths().isEmpty)
}

// MARK: - Thumbnails

/// Its pictures show what the file has when they are made.
private func makeThumbnails(_ nas: FakeNAS) throws -> ThumbnailService {
    ThumbnailService(
        generator: TestGenerator { path, _ in
            let name = String(path.dropFirst(testMountPath.count + 1))
            return jpeg(tag: nas.content(name)?.asciiValue ?? 0)
        },
        fileStore: TestFileStore(),
        cacheIndex: TestCacheIndex(),
        clock: TestClock(),
        budget: try budget(high: 1_000_000, low: 500_000)
    )
}

@Test(arguments: ["ab ba", "ab bc ca", "cn bc ab"], labelings)
private func thumbnailsOfTwinsShowTheRightPictures(moves: String, labels: [Character: Label]) async throws {
    guard movesALabeledPhoto(moves, labels) else { return }
    let twins = try await TwinLibrary(labels: labels)
    let library = twins.library
    let thumbnails = try makeThumbnails(library.nas)
    /// Asks like the window does: first the cache, then for a new one.
    func picture(_ item: MediaItem) async throws -> Character {
        let request = try ThumbnailRequest(
            itemID: item.id, kind: .photo, absolutePath: testMountPath + "/" + item.path.displayPath,
            volumeID: item.volumeID, relativePath: item.path, fileSize: item.fileSize,
            modifiedAt: item.modifiedAt, editVersion: 0
        )
        var result = try await thumbnails.cachedThumbnail(for: item)
        if result == nil { result = try await thumbnails.requestThumbnail(for: request) }
        return Character(UnicodeScalar(try #require(result).data[4]))
    }
    for letter in "abc" {
        #expect(try await picture(library.item(twins.path(letter))) == letter)
    }
    twins.rearrange(moves)
    try await library.rescanAll()

    for item in try library.allItems() where !item.isMissing && item.fileSize == 200 {
        #expect(try await picture(item) == library.nas.content(item.path.displayPath), "\(item.path)")
    }
}
