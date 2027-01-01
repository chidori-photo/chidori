// Covers features/labeling/move-a-folder.feature with a real catalog and a made-up NAS.
import GRDB
import Synchronization
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

private let day: Int64 = 86_400_000

private extension MoveLibrary {
    func readiness(_ path: String) async throws -> MoveReadiness {
        try await CheckMoveReadiness(catalog: catalog.database, indexer: indexer, clock: clock)
            .execute(folderID: folder(path).id)
    }

    /// What Read Them Now does.
    func ready(_ path: String) async throws {
        var rescan = ScheduledRescan(
            readyingMoveOf: try folder(path).id, with: try await readiness(path).otherFolderIDsToCheck)
        try await indexer.rescanScheduledFolders(&rescan)
    }

    /// chidori checks for changes until it has nothing left to do, as in the days after a move. It indexes
    /// new folders only inside those that the user chose.
    func settle() async throws {
        try await rescanAll()
        if try await indexer.queueAutomaticJob() != nil { _ = try await indexer.runNextJob() }
        var rest = ScheduledRescan(readingWhatIsLeftAfter: nil)
        try await indexer.rescanScheduledFolders(&rest)
        try await rescanAll()
    }
}

/// Trip has two labeled photos and one without anything, and one more is in its subfolder.
private func makeTrip() async throws -> MoveLibrary {
    let library = try MoveLibrary(clock: FakeClock(1_800_000_000_000))
    library.nas.addFolders("Library/Trip", "Library/Trip/Rome", "Library/Archive")
    for (index, path) in ["a.jpg", "b.jpg", "plain.jpg", "Rome/c.jpg"].enumerated() {
        library.nas.addFile("Library/Trip/" + path, size: 200 + Int64(index), content: Character("\(index)"))
    }
    try await library.indexEverything()
    try library.label("Library/Trip/a.jpg", .red)
    try library.label("Library/Trip/Rome/c.jpg", .green)
    _ = try library.catalog.database.setMediaItemRatings(
        [library.item("Library/Trip/b.jpg")], rating: .stars(.four))
    // As if chidori had quit before it could read them.
    library.catalog.database.endDueReads(of: Set(try library.allItems().map(\.id)))
    return library
}

@Test(arguments: ["Library/Trip to Italy", "Library/Archive/Trip"])
func aFolderThatIsSafeCanBeMoved(to newPath: String) async throws {
    let library = try await makeTrip()
    let before = try await library.readiness("Library/Trip")
    #expect(before.photoCount == 3 && before.photos == [.unread: 3] && before.folders.isEmpty)
    try await library.ready("Library/Trip")
    #expect(try await library.readiness("Library/Trip").isSafe)
    let ids = try ["a.jpg", "b.jpg", "Rome/c.jpg"].map { try library.item("Library/Trip/" + $0).id }

    library.nas.move("Library/Trip", to: newPath)
    try await library.settle()
    let moved = try ["a.jpg", "b.jpg", "Rome/c.jpg"].map { try library.item("\(newPath)/" + $0) }
    #expect(moved.map(\.id) == ids)
    #expect(moved.map(\.colorLabel) == [.red, nil, .green])
    #expect(moved[1].rating == .stars(.four))
}

@Test func aDayWithoutACheckEndsTheAnswer() async throws {
    let library = try await makeTrip()
    try await library.ready("Library/Trip")
    library.clock.advance(by: day)
    // Meanwhile, somebody has made a copy that chidori hasn't seen.
    library.nas.addFile("Library/Trip/Rome/copy.jpg", size: 200, content: "0")
    let old = try await library.readiness("Library/Trip")
    #expect(!old.isSafe && old.folders == [.unchecked: 2] && old.canImprove)
    try await library.ready("Library/Trip")
    #expect(try await library.readiness("Library/Trip").photos == [.copyInside: 1])
}

@Test func whatElseHasTheSameSizeIsReadToo() async throws {
    let library = try await makeTrip()
    // More than an ordinary check of chosen folders would read of one size.
    for number in 0...1_000 { library.nas.addFile("Library/Other/\(number).jpg", size: 200, content: "e") }
    try await library.indexEverything()
    await library.indexer.readFingerprints(ofItems: try library.allItems().filter(\.isAnnotated).map(\.id))
    await library.indexer.waitForFingerprints()
    #expect(try await library.readiness("Library/Trip").photos[.possibleCopy] == 1)
    try await library.ready("Library/Trip")
    #expect(try await library.readiness("Library/Trip").isSafe)
}

@Test func aCopyElsewhereIsLookedAtToo() async throws {
    let library = try await makeTrip()
    library.nas.addFile("Library/Archive/copy.jpg", size: 200, content: "0")
    try await library.indexEverything()
    try await library.ready("Library/Trip")
    #expect(try await library.readiness("Library/Trip").isSafe)
    library.clock.advance(by: 2 * day)
    library.nas.remove("Library/Archive/copy.jpg")
    let old = try await library.readiness("Library/Trip")
    #expect(old.photos.isEmpty && old.folders[.otherUnchecked] != nil && !old.isSafe)
    try await library.ready("Library/Trip")
    #expect(try await library.readiness("Library/Trip").photos == [.missingCopy: 1])
}

@Test func photosThatCannotBeReadSayWhy() async throws {
    let library = try await makeTrip()
    library.nas.setBeforeHash { if $0.hasSuffix("a.jpg") { throw ContentHashingError.permissionDenied } }
    try await library.ready("Library/Trip")
    #expect(try await library.readiness("Library/Trip").photos == [.unreadable(.permissionDenied): 1])
    library.nas.setBeforeHash(nil)
    try await library.ready("Library/Trip")
    #expect(try await library.readiness("Library/Trip").isSafe)
}

@Test func aFirstLabelWaitsUntilItsFileWasReadOnceMore() async throws {
    let library = try await makeTrip()
    try await library.settle()
    #expect(try await library.readiness("Library/Trip").isSafe)
    let plain = try library.item("Library/Trip/plain.jpg")
    _ = try library.catalog.database.setMediaItemColorLabel(itemID: plain.id, label: .blue)
    #expect(try await library.readiness("Library/Trip").photos == [.unread: 1])
    await library.indexer.readFingerprints(ofItems: [plain.id])
    await library.indexer.waitForFingerprints()
    #expect(try await library.readiness("Library/Trip").isSafe)
}

/// Read Them Now is for one folder. If others weren't checked for a long time, reading for them too could
/// take days.
@Test func onlyWhatTheFolderNeedsIsRead() async throws {
    let library = try await makeTrip()
    let nas = library.nas
    nas.addFolders("Library/Old", "Library/Far")
    nas.addFile("Library/Old/labeled.jpg", size: 300, content: "d")
    nas.addFile("Library/Old/twin.jpg", size: 400, content: "d")
    nas.addFile("Library/Old/other twin.jpg", size: 400, content: "e")
    nas.addFile("Library/Far/same size.jpg", size: 300, content: "e")
    try await library.indexEverything()
    try library.label("Library/Old/labeled.jpg")
    try await library.labelAndRead("Library/Old/twin.jpg")
    library.clock.advance(by: 3 * day)
    nas.addFile("Library/Old/copy.jpg", size: 200, content: "0")
    nas.addFile("Library/Old/new.jpg", size: 500, content: "f")
    nas.remove("Library/Old/other twin.jpg")

    let read = Mutex<Set<String>>([])
    nas.setBeforeHash { path in _ = read.withLock { $0.insert(path) } }
    #expect(try await library.readiness("Library/Trip").otherFolderIDsToCheck.contains(library.folder("Library/Old").id))
    try await library.ready("Library/Trip")
    #expect(read.withLock { $0 } == [
        "Library/Trip/a.jpg", "Library/Trip/b.jpg", "Library/Trip/Rome/c.jpg", "Library/Old/copy.jpg"])
    #expect(try library.missingPaths() == ["Library/Old/other twin.jpg"])
    #expect(try await library.readiness("Library/Trip").isSafe)

    // The others get their turn as if the user had opened that folder.
    #expect(try await library.indexer.hasLeftToFingerprint(after: nil))
    try await library.settle()
    let left = try library.allItems().filter { !$0.isMissing && $0.contentFingerprint == nil }
    #expect(left.isEmpty, "\(left.map(\.path.displayPath))")
}

/// Why chidori can't look somewhere now.
private enum Hidden: CaseIterable {
    case unreadableFolder, folderOfAnIndexJob, unreadablePhoto
}

/// Here, a copy is somewhere where chidori can't look, and the user moves the folder all the same. As soon
/// as chidori can look, the copy gets the label for good, because the moved folder is indexed only later.
/// That is why each of these is a reason not to move it. If this test fails one day because the label goes
/// to the moved photo, the reason can go.
@Test(arguments: Hidden.allCases)
private func aCopyThatChidoriCannotSeeYetTakesTheLabel(_ hidden: Hidden) async throws {
    let library = try await makeTrip()
    let nas = library.nas
    let copy = hidden == .folderOfAnIndexJob ? "Library/New/copy.jpg" : "Library/Archive/copy.jpg"
    switch hidden {
    case .unreadableFolder:
        nas.failListing(of: "Library/Archive", .permissionDenied)
        nas.addFile(copy, size: 200, content: "0")
        library.clock.advance(by: 2 * day)
    case .folderOfAnIndexJob:
        nas.addFolders("Library/New")
        nas.addFile(copy, size: 200, content: "0")
        try await library.rescanAll()
    case .unreadablePhoto:
        nas.addFile(copy, size: 200, content: "0")
        nas.setBeforeHash { if $0 == copy { throw ContentHashingError.permissionDenied } }
        try await library.rescanAll()
        library.clock.advance(by: 2 * day)
    }
    // Trying again changes nothing, so no button offers it.
    for _ in 0..<2 { try await library.ready("Library/Trip") }
    let answer = try await library.readiness("Library/Trip")
    #expect(!answer.isSafe && !answer.canImprove)
    switch hidden {
    case .unreadableFolder: #expect(answer.folders == [.otherUnreadable: 1] && answer.photos.isEmpty)
    case .folderOfAnIndexJob: #expect(answer.folders == [.otherIndexing: 1] && answer.photos.isEmpty)
    case .unreadablePhoto: #expect(answer.photos == [.unreadablePossibleCopy: 1] && answer.folders.isEmpty)
    }

    let id = try library.item("Library/Trip/a.jpg").id
    if hidden == .folderOfAnIndexJob { #expect(try await library.indexer.queueAutomaticJob() != nil) }
    nas.move("Library/Trip", to: "Library/Other/Trip")
    nas.failListing(of: "Library/Archive", nil)
    nas.setBeforeHash(nil)
    _ = try await library.indexer.runNextJob()
    try await library.settle()
    #expect(try library.item(copy).id == id)
    #expect(try library.item("Library/Other/Trip/a.jpg").colorLabel == nil)
    // The other photos have no copy.
    #expect(try library.item("Library/Other/Trip/Rome/c.jpg").colorLabel == .green)
}

/// Why a check didn't see a copy that came to another folder.
private enum Unseen: CaseIterable {
    case cameRightAfterTheCheck
    /// The folder said its time from before, so the check didn't list it.
    case oldTime
    /// The Mac repeats a listing for longer. So the folder has a new time, and the list is from before.
    case oldListing
}

/// A copy comes to another folder right before or after a check asks that one for its time. The check hasn't seen it
/// in either case, and if the folder is moved now, the copy can get the label ("What it can't know" in
/// docs/decisions/0017/safe-to-move.md). That must be over with the next check.
@Test(arguments: Unseen.allCases)
private func aCopyThatACheckDidNotSeeIsKnownAfterTheNextOne(_ reason: Unseen) async throws {
    let library = try await makeTrip()
    let nas = library.nas
    // So many that a check leaves out most of those that seem unchanged, and the last one too.
    for number in 1...9 {
        nas.addFolders("Library/Z\(number)")
        nas.addFile("Library/Z\(number)/\(number).jpg", size: 900 + Int64(number), content: "f")
    }
    try await library.indexEverything()
    nas.tellFolderTimes(by: library.clock)
    try await library.settle()
    let (folder, copy) = ("Library/Z9", "Library/Z9/copy.jpg")
    try #require(try library.folder(folder).listedModifiedAt != nil)
    library.clock.advance(by: day / 24)
    let listed = nas.listings.count
    switch reason {
    case .cameRightAfterTheCheck:
        try await library.rescanAll()
        nas.addFile(copy, size: 200, content: "0")
    case .oldTime:
        nas.cacheFolderTime(of: folder)
        nas.addFile(copy, size: 200, content: "0")
        try await library.rescanAll()
    case .oldListing:
        nas.cacheFolders(true)
        nas.addFile(copy, size: 200, content: "0")
        library.clock.advance(bySeconds: 11)
        try await library.rescanAll()
        nas.cacheFolders(false)
    }
    try #require(nas.listings.dropFirst(listed).contains(folder) == (reason == .oldListing))
    try #require(try library.items(copy).isEmpty)

    library.clock.advance(bySeconds: 60)
    try await library.rescanAll()
    #expect(try !library.item(copy).isProvisional)
    #expect(try await library.readiness("Library/Trip").isSafe)

    nas.move("Library/Trip", to: "Library/Archive/Trip")
    try await library.settle()
    #expect(try library.labels("Library/Archive/Trip/a.jpg") == [.red])
    #expect(try library.labels(copy) == [nil])
}

/// What was in it yesterday is known. So a label only waits until the folder can be read again.
@Test func aFolderElsewhereThatFailsOnceChangesNothing() async throws {
    let library = try await makeTrip()
    let nas = library.nas
    let copy = "Library/Archive/copy.jpg"
    nas.addFile(copy, size: 200, content: "0")
    try await library.settle()
    nas.failListing(of: "Library/Archive", .permissionDenied)
    nas.failLookup(of: copy, .permissionDenied)
    library.clock.advance(by: day)
    try await library.rescanAll()
    #expect(try library.folder("Library/Archive").indexState == .stale)
    #expect(try await library.readiness("Library/Trip").isSafe)

    let id = try library.item("Library/Trip/a.jpg").id
    let moved = "Library/Other/Trip/a.jpg"
    nas.move("Library/Trip", to: "Library/Other/Trip")
    try await library.settle()
    #expect(try library.labels(moved) == [nil] && library.labels("Library/Trip/a.jpg") == [.red])
    #expect(try library.labels(copy) == [nil])
    nas.failListing(of: "Library/Archive", nil)
    nas.failLookup(of: copy, nil)
    try await library.settle()
    #expect(try library.item(moved).id == id)
    #expect(try library.labels(moved) == [.red] && library.labels(copy) == [nil])
}

/// A check leaves these folders to the job, however often the user asks for one.
@Test func aFolderOfAPausedIndexJobSaysSo() async throws {
    let library = try await makeTrip()
    try await library.ready("Library/Trip")
    let database = library.catalog.database
    _ = try queueFolders(library.catalog, [try library.folder("Library/Trip/Rome").id])
    #expect(try await library.readiness("Library/Trip").folders == [.indexing: 1])
    _ = try database.startNextIndexJob()
    _ = try database.interruptActiveIndexJob()
    #expect(try library.folder("Library/Trip/Rome").indexState == .stale)
    let paused = try await library.readiness("Library/Trip")
    #expect(paused.folders == [.indexing: 1] && !paused.canImprove)
    #expect(try await library.readiness("Library/Archive").folders == [.otherIndexing: 1])
}

/// The fingerprints and the photos that still have to be read come from two places. Whichever changes
/// while chidori counts, the photo counts as unread.
@Test(arguments: [false, true])
func aPhotoThatIsReadOrLabeledDuringTheCountIsUnread(isLabeledThen: Bool) async throws {
    let library = try await makeTrip()
    try await library.settle()
    let database = library.catalog.database
    let plain = try library.item("Library/Trip/plain.jpg")
    _ = try database.setMediaItemColorLabel(itemID: plain.id, label: .blue)
    if isLabeledThen { database.endDueReads(of: [plain.id]) }
    let folderID = try library.folder("Library/Trip").id
    // The first look at the folders is where the count begins to read.
    try database.write { db in
        db.trace { event in
            guard "\(event)".contains("FROM folders") else { return }
            if isLabeledThen {
                database.dueReads.withLock { $0.give(plain, label: .blue) }
            } else {
                database.endDueReads(of: [plain.id])
            }
        }
    }
    let counted = try await database.moveReadiness(
        ofFolder: folderID, at: library.clock.nowMilliseconds(), failures: ReadFailures())
    try database.write { $0.trace(nil) }
    #expect(counted.photos == [.unread: 1])
}

// MARK: - Whatever happened before

/// What was on a photo, and which bytes it has.
private struct Marked: Equatable {
    let id: Int64
    let content: Character?
    let label: Label?
    let rating: Rating
}

/// What happened in a random library, so that the test shows something.
private struct Moves {
    /// How many labeled photos had to follow, and did.
    var followed = 0
    /// How often there was something that the answer can't know, by what it was.
    var changedBefore = 0
    var labeledAfter = 0
    var duringCheck = 0
    var toUnindexed = 0

    static func += (sum: inout Moves, other: Moves) {
        sum.followed += other.followed
        sum.changedBefore += other.changedBefore
        sum.labeledAfter += other.labeledAfter
        sum.duringCheck += other.duringCheck
        sum.toUnindexed += other.toUnindexed
    }
}

/// Changes a library at random, and moves a folder whenever chidori says that this is safe. Then every
/// label and rating in it has to follow, except where the answer can't know better: a photo whose content
/// was added, changed or removed somewhere since the last checks, one that got its label only after the
/// answer, and a move to a folder that isn't indexed. Even then, none is lost or on another content.
@Test(.timeLimit(.minutes(5)))
func movingAFolderThatIsSafeLosesNothing() async throws {
    var moves = Moves()
    for seed: UInt64 in 0..<24 { moves += try await moveSafeFolders(seed: seed) }
    // Otherwise the test would show nothing.
    #expect(moves.followed > 150, "\(moves)")
    #expect(min(moves.changedBefore, moves.labeledAfter, moves.duringCheck, moves.toUnindexed) > 10, "\(moves)")
}

private func moveSafeFolders(seed: UInt64) async throws -> Moves {
    var random = SplitMix64(seed: 1_055 + seed)
    func isOne(in count: Int) -> Bool { Int.random(in: 0..<count, using: &random) == 0 }
    let library = try MoveLibrary(clock: FakeClock(1_800_000_000_000), batchSize: 5)
    let nas = library.nas
    let folders = ["Library/A", "Library/A/x", "Library/B", "Library/C"]
    var number = 0
    for folder in folders { nas.addFolders(folder) }
    // Then checks list only some of the folders.
    let tellsFolderTimes = seed % 3 != 0
    if tellsFolderTimes { nas.tellFolderTimes(by: library.clock) }
    func files() -> [String] {
        folders.flatMap { folder in (0...number).map { "\(folder)/\($0).jpg" } }.filter { nas.content($0) != nil }
    }
    /// Nine contents of three sizes. Some have the same time as well.
    func addFile(in folder: String? = nil) throws -> Character {
        number += 1
        let content = Int64.random(in: 0..<9, using: &random)
        nas.addFile(
            "\(try #require(folder ?? folders.randomElement(using: &random)))/\(number).jpg", size: 200 + content % 3,
            modified: 1_000 * Int64.random(in: 1...2, using: &random), content: Character("\(content)"))
        return Character("\(content)")
    }
    /// What the user does on the NAS. Returns the contents that this is about.
    func changeFiles() throws -> Set<Character> {
        let paths = files()
        guard let path = paths.randomElement(using: &random), let content = nas.content(path) else { return [] }
        switch Int.random(in: 0..<7, using: &random) {
        case 0: return [try addFile()]
        case 1 where paths.count > 5: nas.remove(path)
        case 2:
            number += 1
            nas.move(path, to: "\(folders.randomElement(using: &random) ?? folders[0])/\(number).jpg")
        case 3:
            // Another photo takes its place, or only its time changes. Not with the same size and time:
            // no listing shows that, so nobody can know about it (decision 0017).
            number += 1
            let new = Bool.random(using: &random)
                ? content : Character("\(Int.random(in: 0..<9, using: &random))")
            nas.addFile(
                path, size: 200 + (Int64(String(new)) ?? 0) % 3, modified: 1_000 * Int64(10 + number), content: new)
            // As if a program had saved it through a temporary file. If it was overwritten in place, chidori may
            // not know of a copy for a week (decision 0017).
            if tellsFolderTimes {
                nas.setFolderTime(
                    library.clock.nowMilliseconds(), of: path.split(separator: "/").dropLast().joined(separator: "/"))
            }
            return [content, new]
        default: return []
        }
        return [content]
    }
    func readUnlessQuit(_ item: MediaItem) async {
        // Not always, as if chidori was quit before.
        if Int.random(in: 0..<4, using: &random) > 0 {
            await library.indexer.readFingerprints(ofItems: [item.id])
            await library.indexer.waitForFingerprints()
        } else if Bool.random(using: &random) {
            library.catalog.database.endDueReads(of: [item.id])
        }
    }
    /// The photos of the user, by ID.
    func marked() throws -> [Int64: (path: String, isMissing: Bool, photo: Marked)] {
        Dictionary(uniqueKeysWithValues: try library.allItems().filter(\.isAnnotated).map { item in
            let path = item.path.displayPath
            return (item.id, (path, item.isMissing, Marked(
                id: item.id, content: nas.content(path), label: item.colorLabel, rating: item.rating)))
        })
    }

    // They stay, so that a check always finds a file that shows that the NAS answers.
    for size: Int64 in 1_001...1_020 { nas.addFile("Library/Other/\(size).jpg", size: size) }
    for _ in 0..<4 { _ = try addFile() }
    try await library.indexEverything()
    let elsewhere = "Library/Elsewhere"
    if seed.isMultiple(of: 2) {
        // The user stopped indexing it for good. So its photos are unknown, also copies of others.
        nas.addFolders(elsewhere)
        for _ in 0..<3 { _ = try addFile(in: elsewhere) }
        try await library.rescanAll()
        _ = try #require(try await library.indexer.queueAutomaticJob())
        #expect(try await library.indexer.abandonJob())
    }

    var moves = Moves()
    for step in 0..<60 {
        _ = try changeFiles()
        // One at a time that can't be read, wherever it is moved.
        let unreadable = isOne(in: 8) ? files().randomElement(using: &random).map { "/" + $0.split(separator: "/").last! } : nil
        nas.setBeforeHash { if let unreadable, $0.hasSuffix(unreadable) { throw ContentHashingError.permissionDenied } }
        library.clock.advance(by: 2 * day)
        // What the user does in the window, and chidori.
        let present = try library.allItems().filter { !$0.isMissing && !$0.path.displayPath.hasPrefix("Library/Other/") }
        if let item = present.randomElement(using: &random) {
            switch Int.random(in: 0..<6, using: &random) {
            case 0, 1:
                _ = try library.catalog.database.setMediaItemColorLabel(
                    itemID: item.id, label: [.red, .green, nil].randomElement(using: &random) ?? nil)
            case 2: _ = try library.catalog.database.setMediaItemRatings([item], rating: .stars(.two))
            default: break
            }
            await readUnlessQuit(item)
        }
        let folder = try #require(folders.filter { $0 != "Library/A/x" }.randomElement(using: &random))
        let id = try library.folder(folder).id
        do {
            switch Int.random(in: 0..<6, using: &random) {
            case 0: try await library.rescanAll()
            case 1: _ = try await library.rescan(folder, policy: .folderOpen)
            case 2:
                var check = ScheduledRescan(ofFolders: [id])
                try await library.indexer.rescanScheduledFolders(&check)
            case 3, 4: try await library.ready(folder)
            default: break
            }
        } catch IndexingError.volumeDisconnected {
            // With so few files, one that can't be read can look like an outage, which ends the check.
        }

        // What chidori has just seen.
        var before = try marked().filter { !$0.value.isMissing && $0.value.path.hasPrefix(folder + "/") }
        // Right before the question, something changes that no check has seen.
        let unseen = isOne(in: 4) ? try changeFiles() : []
        guard try await library.readiness(folder).isSafe else { continue }
        if !unseen.isEmpty { moves.changedBefore += 1 }
        // And after it, the user labels another photo.
        var labeledAfter: Int64?
        if isOne(in: 4), let item = try library.allItems().filter({
            !$0.isMissing && !$0.isAnnotated && $0.path.displayPath.hasPrefix(folder + "/")
                && nas.content($0.path.displayPath).map { !unseen.contains($0) } ?? false
        }).randomElement(using: &random) {
            _ = try library.catalog.database.setMediaItemColorLabel(itemID: item.id, label: .blue)
            await readUnlessQuit(item)
            before[item.id] = try marked()[item.id]
            labeledAfter = item.id
            moves.labeledAfter += 1
        }

        let isToUnindexed = seed.isMultiple(of: 2) && isOne(in: 6)
        let parent = isToUnindexed ? elsewhere
            : ["Library", "Library/Other"].randomElement(using: &random) ?? "Library"
        let newPath = "\(parent)/Moved \(step)"
        if isToUnindexed { moves.toUnindexed += 1 }
        do {
            // The user may look at one of the two places before everything is checked.
            switch Int.random(in: 0..<6, using: &random) {
            case 0, 1:
                // The folder leaves while chidori checks everything, after some of the listings.
                let left = Mutex(Int.random(in: 1...6, using: &random))
                nas.setAfterListing { _ in
                    if left.withLock({ $0 -= 1; return $0 == 0 }) { nas.move(folder, to: newPath) }
                }
                defer {
                    nas.setAfterListing(nil)
                    if left.withLock({ $0 > 0 }) { nas.move(folder, to: newPath) }
                }
                moves.duringCheck += 1
                try await library.rescanAll()
            case 2:
                nas.move(folder, to: newPath)
                _ = try await library.rescan("Library", policy: .folderOpen)
            case 3:
                nas.move(folder, to: newPath)
                var check = ScheduledRescan(ofFolders: [try library.folder("Library").id])
                try await library.indexer.rescanScheduledFolders(&check)
            case 4:
                nas.move(folder, to: newPath)
                _ = try await library.rescan(folder, policy: .folderOpen)
            default: nas.move(folder, to: newPath)
            }
        } catch IndexingError.volumeDisconnected {}

        /// Whether each one is where it belongs, or at least not lost.
        func check(at place: String?, _ when: String) throws {
            let after = try marked()
            for (id, (path, _, photo)) in before {
                let found = after[id]
                let text = "\(path), \(when), seed \(seed), step \(step), \(String(describing: found)) for \(photo)"
                let isKnown = id != labeledAfter && photo.content.map { !unseen.contains($0) } ?? false
                if let place, isKnown {
                    #expect(found?.path == place + path.dropFirst(folder.count) && found?.photo == photo, "\(text)")
                    moves.followed += 1
                } else {
                    #expect(found?.photo.label == photo.label && found?.photo.rating == photo.rating, "\(text)")
                    #expect(found.map { $0.isMissing || $0.photo.content == photo.content } == true, "\(text)")
                }
            }
        }
        if unreadable != nil {
            // Until every file can be read, labels may wait.
            do { try await library.settle() } catch IndexingError.volumeDisconnected {}
            try check(at: nil, "while a file can't be read")
            nas.setBeforeHash(nil)
        }
        try await library.settle()
        try check(at: isToUnindexed ? nil : newPath, "after the move")
        nas.move(newPath, to: folder)
        try await library.settle()
        // Back from the folder that isn't indexed, everything is as before.
        if isToUnindexed { try check(at: folder, "back again") }
    }
    return moves
}
