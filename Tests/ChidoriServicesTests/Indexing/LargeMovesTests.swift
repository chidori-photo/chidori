// Covers the scenarios from "A large move is recognized although I keep opening folders" to "Many twins
// of one photo take nothing from the others" in features/labeling/labels-and-moves.feature, and "Many new copies
// of labeled photos don't wait for good" in features/app/changed-folders.feature.
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private extension MoveLibrary {
    /// Labels all photos in a folder at once.
    func labelAll(_ folderPath: String) throws {
        _ = try catalog.database.setMediaItemColorLabels(
            try catalog.database.mediaItems(inFolder: folder(folderPath).id), label: .red
        )
    }

    /// Runs a check until it has looked up so many names, and ends it then, as opening a folder does.
    /// Returns what it was, to go on with it, and whether it got to its end.
    func run(_ rescan: ScheduledRescan, lookups limit: Int) async throws -> (rescan: ScheduledRescan, isDone: Bool) {
        let count = Mutex(0)
        let check = Mutex<Task<(ScheduledRescan, (any Error)?), Never>?>(nil)
        nas.setBeforeLookup { _ in
            if count.withLock({ $0 += 1; return $0 }) == limit { check.withLock { $0?.cancel() } }
        }
        let task = check.withLock { check in
            let task = Task { [indexer] in
                var rescan = rescan
                do {
                    try await indexer.rescanScheduledFolders(&rescan)
                    return (rescan, nil as (any Error)?)
                } catch {
                    return (rescan, error)
                }
            }
            check = task
            return task
        }
        let (rescan, error) = await task.value
        nas.setBeforeLookup(nil)
        if let error, !(error is CancellationError) { throw error }
        return (rescan, error == nil)
    }
}

/// 600 labeled photos have moved from a folder that nothing has looked at since, and 100 others were
/// copied. I opened only the new folder. A check then never gets further than 200 lookups.
@Test(arguments: [false, true])
func aLargeMoveIsRecognizedInSteps(quitsEachTime: Bool) async throws {
    var library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Old", "Library/Stay", "Library/New")
    let (moved, copied) = (0..<600, 600..<700)
    // The copies are spread over the sizes, so that some come before most of the moved photos.
    func size(_ number: Int) -> Int64 { 1_000 + Int64(number * 331 % 700) }
    for number in moved { nas.addFile("Library/Old/\(number).jpg", size: size(number)) }
    for number in copied { nas.addFile("Library/Stay/\(number).jpg", size: size(number)) }
    try await library.indexEverything()
    try await library.rescanAll()
    for folder in ["Library/Old", "Library/Stay"] { try library.labelAll(folder) }
    let ids = Dictionary(uniqueKeysWithValues: try library.allItems().map { ($0.path.lastComponent, $0.id) })
    for number in moved { nas.move("Library/Old/\(number).jpg", to: "Library/New/\(number).jpg") }
    for number in copied { nas.addFile("Library/New/\(number).jpg", size: size(number)) }
    _ = try await library.rescan("Library/New", policy: .folderOpen)

    // Then nothing knows that these photos were new, and the check lists the old folder first.
    if quitsEachTime { library = try library.reopened() }

    var rescan = ScheduledRescan()
    var isDone = false
    var left = Int.max
    var runCount = 0
    while !isDone {
        runCount += 1
        try #require(runCount <= 30, "\(left) left")
        (rescan, isDone) = try await library.run(rescan, lookups: 200)
        if quitsEachTime, !isDone {
            library = try library.reopened()
            rescan = ScheduledRescan()
        }
        let items = try library.allItems()
        // Whatever has a label is the photo that got it. None is on a copy.
        #expect(items.filter { $0.colorLabel == .red }.count == 700)
        for item in items where item.colorLabel == .red {
            #expect(item.id == ids[item.path.lastComponent])
        }
        #expect(items.filter { $0.path.displayPath.hasPrefix("Library/Stay/") }.allSatisfy {
            $0.colorLabel == .red && !$0.isMissing
        })
        // A photo has to be found missing, and then found again. A copy has to be compared.
        let nowLeft = items.reduce(0) { count, item in
            let isOld = item.path.displayPath.hasPrefix("Library/Old/")
            return count + (isOld ? (item.isMissing ? 1 : 2) : 0) + (item.isProvisional ? 1 : 0)
        }
        #expect(nowLeft < left || isDone, "part \(runCount) began from zero")
        left = nowLeft
    }
    // After quitting, the copies are read only now, because no label waits for them.
    try await library.indexer.fingerprintWhatIsLeft()
    #expect(try library.allItems().allSatisfy { !$0.isProvisional && !$0.isMissing })
    #expect(try library.allItems().count { $0.colorLabel == .red } == 700)
    for number in moved { #expect(try library.catalogLabel("Library/New/\(number).jpg") == .red) }
}

private extension MoveLibrary {
    func catalogLabel(_ path: String) throws -> Label? {
        let folderPath = path.split(separator: "/").dropLast().joined(separator: "/")
        return try catalog.database.mediaItems(inFolder: folder(folderPath).id)
            .first { $0.path.displayPath == path }?.colorLabel
    }
}

/// Wherever a check ends, a photo that comes back right after that keeps its label if it still has it,
/// and the others get theirs in the new place. Each step has only one photo.
@Test(arguments: [false, true])
func aPhotoThatIsBackAfterAnInterruptionKeepsItsLabel(quits: Bool) async throws {
    var limit = 0
    var wasDone = false
    var keptCount = 0
    while !wasDone {
        limit += 1
        try #require(limit < 100)
        var library = try MoveLibrary(batchSize: 1)
        library.nas.addFolders("Library/Old", "Library/New")
        for number in 0..<4 { library.nas.addFile("Library/Old/\(number).jpg", size: 1_000 + Int64(number)) }
        try await library.indexEverything()
        try await library.rescanAll()
        try library.labelAll("Library/Old")
        for number in 0..<4 { library.nas.move("Library/Old/\(number).jpg", to: "Library/New/\(number).jpg") }
        _ = try await library.rescan("Library/New", policy: .folderOpen)

        let first = ScheduledRescan(readingWhatIsLeftAfter: nil)
        let part = try await library.run(first, lookups: limit)
        wasDone = part.isDone
        if quits { library = try library.reopened(batchSize: 1) }
        let hasMoved = try library.catalogLabel("Library/New/2.jpg") == .red
        if !hasMoved { keptCount += 1 }
        library.nas.addFile("Library/Old/2.jpg", size: 1_002)

        _ = try await library.run(quits ? first : part.rescan, lookups: .max)
        for _ in 0..<2 {
            #expect(try library.labels("Library/New/2.jpg") == [hasMoved ? .red : nil], "ended at \(limit)")
            if !hasMoved { #expect(try library.labels("Library/Old/2.jpg") == [.red], "ended at \(limit)") }
            for number in [0, 1, 3] {
                #expect(try library.labels("Library/New/\(number).jpg") == [.red], "\(number), ended at \(limit)")
            }
            try await library.rescanAll()
        }
    }
    #expect(keptCount > 3)
    #expect(keptCount < limit)
}

/// What takes more lookups than a check gets between two interruptions.
private enum SlowPhoto: CaseIterable {
    /// A new copy of a photo of which I have many. All have to be looked up before it is compared, and
    /// before any label moves. What was looked up before an interruption still counts.
    case copies
    /// A moved photo with many twins. All have to be read before it gets its label.
    case twins
}

@Test(arguments: SlowPhoto.allCases)
private func aPhotoThatTakesLongHoldsUpNoOther(_ slow: SlowPhoto) async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Burst", "Library/Old", "Library/New")
    // Its name makes it the first of its folder.
    nas.addFile("Library/Old/-slow.jpg", size: 500, modified: 7_000, content: "a")
    for number in 0..<300 {
        nas.addFile(
            "Library/Burst/\(number).jpg", size: 500, modified: 7_000, content: slow == .copies ? "a" : "b"
        )
    }
    // Some have the same size as the slow one, and the others come before and after it.
    for number in 0..<30 {
        nas.addFile(
            "Library/Old/\(number).jpg", size: number < 10 ? 500 : number < 20 ? 400 + Int64(number) : 1_000 + Int64(number),
            content: Array("0123456789")[number % 10]
        )
    }
    try await library.indexEverything()
    try await library.rescanAll()
    try library.labelAll("Library/Old")
    for number in 0..<30 { nas.move("Library/Old/\(number).jpg", to: "Library/New/\(number).jpg") }
    switch slow {
    case .copies: nas.addFile("Library/New/copy.jpg", size: 500, modified: 7_000, content: "a")
    case .twins: nas.move("Library/Old/-slow.jpg", to: "Library/New/-slow.jpg")
    }
    _ = try await library.rescan("Library/New", policy: .folderOpen)

    var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
    var isDone = false
    for _ in 0..<5 where !isDone { (rescan, isDone) = try await library.run(rescan, lookups: 200) }
    // The twins would have to be read again each time.
    #expect(isDone == (slow == .copies))
    for number in 0..<30 {
        #expect(try library.labels("Library/New/\(number).jpg") == [.red], "\(number)")
    }

    if !isDone { #expect(try await library.run(rescan, lookups: .max).isDone) }
    #expect(try library.allItems().allSatisfy { !$0.isProvisional && !$0.isMissing })
    #expect(try library.allItems().count { $0.colorLabel == .red } == 31)
    #expect(try library.labels(slow == .twins ? "Library/New/-slow.jpg" : "Library/Old/-slow.jpg") == [.red])
}

/// Both photos went missing with their folder. One has more twins than are read for a photo. The other
/// is back in the place of its only twin, and only reading that shows that the new photo is a copy.
@Test func theTwinsOfOnePhotoTakeNothingFromAnother() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    // The folder of the many twins comes first, and so do their items.
    nas.addFolders("Library/Burst", "Library/Trip", "Library/New")
    for number in 0..<1_005 {
        nas.addFile("Library/Burst/\(number).jpg", size: 500, modified: 7_000, content: "b")
    }
    nas.addFile("Library/Trip/many.jpg", size: 500, modified: 7_000, content: "a")
    nas.addFile("Library/Trip/one.jpg", size: 600, modified: 8_000, content: "c")
    nas.addFile("Library/Trip/twin.jpg", size: 600, modified: 8_000, content: "d")
    try await library.indexEverything()
    try await library.rescanAll()
    for name in ["many", "one"] { try library.label("Library/Trip/\(name).jpg") }
    nas.move("Library/Trip", to: "Elsewhere")
    try await library.rescanAll()
    #expect(try library.missingPaths().count == 3)

    nas.move("Elsewhere", to: "Library/Trip")
    nas.move("Library/Trip/many.jpg", to: "Library/New/many.jpg")
    nas.addFile("Library/Trip/one.jpg", size: 600, modified: 8_000, content: "d")
    nas.addFile("Library/Trip/twin.jpg", size: 600, modified: 8_000, content: "c")
    nas.addFile("Library/New/copy.jpg", size: 600, modified: 8_000, content: "c")
    _ = try await library.rescan("Library/New", policy: .folderOpen)

    try await library.indexer.fingerprintWhatIsLeft()

    #expect(try library.labels("Library/New/copy.jpg") == [nil])
    #expect(try library.labels("Library/Trip/twin.jpg") == [nil])
    #expect(try library.items("Library/Trip/one.jpg").filter(\.isMissing).map(\.colorLabel) == [.red])
    #expect(try library.labels("Library/New/many.jpg") == [.red])
}

/// 40 labeled photos are gone, and each has 30 twins in whose place it could be. Without a new photo
/// like them there is nothing to match, so the limit is for all of them.
@Test func theTwinsOfPhotosWithoutAMatchShareOneLimit() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Burst", "Library/Old")
    for photo in 0..<40 {
        nas.addFile("Library/Old/\(photo).jpg", size: 1_000 + Int64(photo), content: "a")
        for number in 0..<30 {
            nas.addFile("Library/Burst/\(photo)-\(number).jpg", size: 1_000 + Int64(photo), content: "b")
        }
    }
    try await library.indexEverything()
    try await library.rescanAll()
    try library.labelAll("Library/Old")
    try await library.rescanAll()
    for photo in 0..<40 { nas.remove("Library/Old/\(photo).jpg") }
    let reads = Mutex<[String]>([])
    nas.setBeforeHash { name in
        if name.hasPrefix("Library/Burst/") { reads.withLock { $0.append(name) } }
    }

    try await library.rescanAll()
    #expect(reads.withLock { $0.count } == 1_000)
    #expect(reads.withLock { Set($0).count } == 1_000)
    try await library.rescanAll()
    #expect(reads.withLock { Set($0).count } == 1_200)
}

/// Another photo left its place, and the labeled one is there now. Its copy is new elsewhere. Whatever
/// the sizes are and wherever a check is interrupted, both files are found before the label moves.
@Test(arguments: [500, 2_000], [nil, 25, 45])
func aCopyGetsNoLabelIfItsPhotoIsInATakenPlace(size: Int64, lookups limit: Int?) async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/A", "Library/B", "Library/Stay", "Library/New")
    nas.addFile("Library/A/place.jpg", size: 1_000, content: "b")
    nas.addFile("Library/B/original.jpg", size: size, content: "a")
    for number in 0..<60 { nas.addFile("Library/Stay/\(number).jpg", size: 600 + Int64(number), content: "c") }
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/B/original.jpg")
    nas.move("Library/A/place.jpg", to: "Library/New/photo.jpg")
    nas.move("Library/B/original.jpg", to: "Library/A/place.jpg")
    nas.addFile("Library/New/copy.jpg", size: size, content: "a")
    for number in 0..<60 { nas.addFile("Library/New/\(number).jpg", size: 600 + Int64(number), content: "c") }
    _ = try await library.rescan("Library/New", policy: .folderOpen)

    func expectNoLabelMoved() throws {
        #expect(try library.allItems().filter { $0.colorLabel != nil }.map(\.path.displayPath) == ["Library/B/original.jpg"])
    }
    var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
    var isDone = false
    var partCount = 0
    while !isDone {
        partCount += 1
        try #require(partCount < 20)
        (rescan, isDone) = try await library.run(rescan, lookups: limit ?? .max)
        try expectNoLabelMoved()
    }
    #expect(try library.missingPaths() == ["Library/B/original.jpg"])
    #expect(try library.allItems().allSatisfy { !$0.isProvisional })
    try await library.rescanAll()
    try expectNoLabelMoved()
}

private let oldPlace = "Library/B/original.jpg"
private let newCopy = "Library/New/copy.jpg"

private extension MoveLibrary {
    /// Each of `count` labeled photos has moved, and an old copy of it is still in its place. So all
    /// those places have to be looked up before any label moves. The last one is in a folder of its own.
    /// Besides, there is a labeled photo in `oldPlace`, smaller than the others.
    static func withOldCopies(_ count: Int, reader: NASReader = NASReader()) async throws -> MoveLibrary {
        let library = try MoveLibrary(reader: reader)
        let nas = library.nas
        nas.addFolders("Library/Old", "Library/Stay", "Library/Last", "Library/B", "Library/New", "Library/Later")
        for number in 0..<count {
            nas.addFile("Library/Old/\(number).jpg", size: 1_000 + Int64(number), content: "c")
            nas.addFile(placeOfOldCopy(number, of: count), size: 1_000 + Int64(number), content: "c")
        }
        nas.addFile(oldPlace, size: 500, content: "a")
        try await library.indexEverything()
        try await library.rescanAll()
        for folder in ["Library/Old", "Library/B"] { try library.labelAll(folder) }
        for number in 0..<count { nas.move("Library/Old/\(number).jpg", to: "Library/New/\(number).jpg") }
        return library
    }

    static func placeOfOldCopy(_ number: Int, of count: Int) -> String {
        number == count - 1 ? "Library/Last/photo.jpg" : "Library/Stay/\(number).jpg"
    }

    func open(_ folders: String...) async throws {
        for folder in folders { _ = try await rescan(folder, policy: .folderOpen) }
    }
}

/// No part of the check can look up all the old copies.
@Test func aLargeMoveOfPhotosWithOldCopiesIsRecognizedInSteps() async throws {
    let library = try await MoveLibrary.withOldCopies(600)
    try await library.open("Library/New")

    var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
    var isDone = false
    var partCount = 0
    while !isDone {
        partCount += 1
        try #require(partCount <= 30)
        (rescan, isDone) = try await library.run(rescan, lookups: 200)
        #expect(try library.allItems().allSatisfy { $0.colorLabel == nil || !$0.path.displayPath.contains("/Stay/") })
    }
    for number in 0..<600 { #expect(try library.catalogLabel("Library/New/\(number).jpg") == .red) }
}

/// Each of 40 labeled photos is gone and has several new copies, and the NAS never says what is in the place of
/// another photo. The copies wait for that in one check, which still gets to its end in small parts
/// (issue #1335).
@Test(arguments: [(2, 70), (5, 150)])
func aCheckGetsToItsEndWhileManyNewCopiesWait(copyCount: Int, limit: Int) async throws {
    let library = try MoveLibrary(batchSize: 20)
    let nas = library.nas
    let refused = "Library/Stay/refused.jpg"
    nas.addFolders("Library/Old", "Library/Stay", "Library/New")
    for number in 0..<40 { nas.addFile("Library/Old/\(number).jpg", size: 1_000 + Int64(number)) }
    for number in 0..<10 { nas.addFile("Library/Stay/\(number).jpg", size: 3_000 + Int64(number)) }
    nas.addFile(refused, size: 2_000)
    try await library.indexEverything()
    try await library.rescanAll()
    try library.labelAll("Library/Old")
    try await library.indexer.fingerprintWhatIsLeft()
    for number in 0..<40 {
        nas.remove("Library/Old/\(number).jpg")
        for copy in 0..<copyCount { nas.addFile("Library/New/\(number)-\(copy).jpg", size: 1_000 + Int64(number)) }
    }
    nas.addFile("Library/New/refused.jpg", size: 2_000)
    nas.failLookup(of: refused, .permissionDenied)
    try await library.open("Library/New")

    func newCopyCount() throws -> Int {
        try library.allItems().count { $0.isProvisional && $0.path.lastComponent.contains("-") }
    }
    var allPartCount = 0
    for newCount in [40 * copyCount, 0] {
        var rescan = ScheduledRescan()
        var isDone = false
        var partCount = 0
        while !isDone {
            partCount += 1
            try #require(partCount <= 10)
            (rescan, isDone) = try await library.run(rescan, lookups: limit)
        }
        #expect(try newCopyCount() == newCount)
        allPartCount += partCount
        // One more copy doesn't make the others wait again.
        nas.addFile("Library/New/0-late.jpg", size: 1_000)
        try await library.open("Library/New")
    }
    #expect(allPartCount > 2, "otherwise nothing was interrupted")
    #expect(try library.allItems().filter { $0.colorLabel != nil }.allSatisfy(\.isMissing))
}

/// How chidori finds out that the labeled photo has left the second place that it was in.
private enum Departure: CaseIterable {
    /// The check comes to that place only after the interruption, and nothing or another photo is there.
    case lookup, lookupOfAnotherPhoto
    case openedFolder, anotherPhotoInItsPlace, missingFolder, folderAbove, expandedFolder, indexing
    /// A twin is in its place, and that is noticed only because I give it a label.
    case labeledTwin
}

/// The labeled photo took the place of another one, and I made a copy. While the check is interrupted, I
/// move it on to a place where the check has been already.
@Test(arguments: Departure.allCases)
private func aCopyGetsNoLabelIfItsPhotoMovesToAPlaceThatWasLookedUp(_ departure: Departure) async throws {
    // One read at a time, so that the check always ends after the same ones.
    let library = try await MoveLibrary.withOldCopies(100, reader: NASReader(maxReads: 1))
    let nas = library.nas
    let second = "Library/Last/photo.jpg"
    nas.move(oldPlace, to: second)
    nas.addFile(newCopy, size: 500, content: "a")
    try await library.open("Library/Old", "Library/B", "Library/New")
    let isFoundByLookup = departure == .lookup || departure == .lookupOfAnotherPhoto
    if !isFoundByLookup { try await library.open("Library/Last") }

    var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
    // In the first part, everything is new. What the second one looks up counts for the third. It begins
    // with the 60th photo, and doesn't get to the last one.
    for limit in [70, 30] {
        let part = try await library.run(rescan, lookups: limit)
        #expect(!part.isDone)
        rescan = part.rescan
    }
    let third = "Library/Stay/62.jpg"
    #expect(nas.lookups.suffix(30).contains(third))
    if isFoundByLookup { #expect(!nas.lookups.contains(second)) }
    nas.move(second, to: third)
    switch departure {
    case .lookup: break
    case .lookupOfAnotherPhoto: nas.addFile(second, size: 700, content: "d")
    case .openedFolder: try await library.open("Library/Last")
    case .anotherPhotoInItsPlace:
        nas.addFile(second, size: 700, content: "d")
        try await library.open("Library/Last")
    case .missingFolder:
        nas.remove("Library/Last")
        try await library.open("Library/Last")
    case .folderAbove:
        nas.remove("Library/Last")
        try await library.open("Library")
    case .expandedFolder:
        nas.remove("Library/Last")
        _ = try await library.indexer.updateKnownSubfolders(from: SubfolderListing(
            folder: library.folder("Library"), subfolders: [], changed: [], absent: [library.folder("Library/Last")]
        ))
    case .indexing:
        _ = try queueFolders(library.catalog, [library.folder("Library/Last").id])
        _ = try await library.indexer.runNextJob()
    case .labeledTwin:
        nas.addFile(second, size: 500, content: "d")
        try await library.labelAndRead(second)
    }
    #expect(try await library.run(rescan, lookups: .max).isDone)

    #expect(try library.labels(newCopy) == [nil])
    #expect(try library.items(oldPlace).map(\.colorLabel) == [.red])
    #expect(try library.labels("Library/New/50.jpg") == [.red])
}

/// What happens after a photo came into the library, to a place where an interrupted check has been.
private enum Continuation: CaseIterable {
    case goesOn
    /// The daily check, and one that I start.
    case dailyCheck, checkIStart
    /// They notice that the NAS is gone, and then the same check goes on.
    case outageInCheck, outageInOpenedFolder, outageInExpandedFolder, outageWhileLabeling
}

/// The photo was away, and takes the place of another one that was looked up. Its copy was new before.
/// Nothing shows that, so if the check goes on, the copy gets the label. That is accepted, but only then
/// (decision 0017): the two have the same content, and otherwise a large move might never be recognized.
@Test(arguments: Continuation.allCases)
private func aCopyGetsTheLabelOfAPhotoFromOutsideOnlyIfTheSameCheckGoesOn(_ continuation: Continuation) async throws {
    let library = try await MoveLibrary.withOldCopies(100, reader: NASReader(maxReads: 1))
    let (nas, clock) = (library.nas, library.clock)
    nas.move(oldPlace, to: "Elsewhere")
    nas.addFile(newCopy, size: 500, content: "a")
    try await library.open("Library/Old", "Library/B", "Library/New")
    var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
    for limit in [70, 30] {
        let part = try await library.run(rescan, lookups: limit)
        #expect(!part.isDone)
        rescan = part.rescan
    }
    let place = "Library/Stay/62.jpg"
    #expect(nas.lookups.suffix(30).contains(place))
    #expect(try library.item(newCopy).isProvisional)

    nas.remove(place)
    nas.move("Elsewhere", to: place)
    let day: Int64 = 24 * 60 * 60 * 1_000
    switch continuation {
    case .goesOn: break
    case .dailyCheck:
        clock.advance(by: day)
        rescan = ScheduledRescan(goingOnSince: clock.nowMilliseconds())
    case .checkIStart: rescan = ScheduledRescan()
    case .outageInCheck:
        nas.setConnected(false)
        await #expect(throws: IndexingError.self) { try await library.run(rescan, lookups: .max) }
    case .outageInOpenedFolder:
        nas.setMounted(false)
        await #expect(throws: IndexingError.self) { try await library.open("Library/Later") }
    case .outageInExpandedFolder:
        nas.setMounted(false)
        let listing = try SubfolderListing(
            folder: library.folder("Library"), subfolders: [], changed: [], absent: [library.folder("Library/Last")]
        )
        await #expect(throws: IndexingError.self) { try await library.indexer.updateKnownSubfolders(from: listing) }
    case .outageWhileLabeling:
        nas.setMounted(false)
        // It has a twin, so it is read once more.
        try await library.labelAndRead("Library/Stay/5.jpg")
    }
    nas.setConnected(true)
    nas.setMounted(true)
    #expect(try await library.run(rescan, lookups: .max).isDone)

    #expect(try library.labels(newCopy) == [continuation == .goesOn ? .red : nil])
    #expect(try library.items(oldPlace).map(\.colorLabel) == (continuation == .goesOn ? [] : [.red]))
    #expect(try library.labels("Library/New/50.jpg") == [.red])
}

/// The photo was away, and comes back to a place where the check has been already, together with a copy.
@Test func aCopyThatIsNewSinceTheInterruptionGetsNoLabel() async throws {
    let library = try await MoveLibrary.withOldCopies(100)
    library.nas.move(oldPlace, to: "Elsewhere")
    try await library.open("Library/Old", "Library/B", "Library/New")
    var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
    for _ in 0..<2 {
        let part = try await library.run(rescan, lookups: 70)
        #expect(!part.isDone)
        rescan = part.rescan
    }

    library.nas.move("Elsewhere", to: "Library/Stay/0.jpg")
    library.nas.addFile("Library/Later/copy.jpg", size: 500, content: "a")
    try await library.open("Library/Later")
    #expect(try await library.run(rescan, lookups: .max).isDone)

    #expect(try library.labels("Library/Later/copy.jpg") == [nil])
    #expect(try library.items(oldPlace).map(\.colorLabel) == [.red])
    #expect(try library.labels("Library/New/50.jpg") == [.red])
}

/// The check has seen the photo in its place, and then I move it away.
@Test func aPhotoThatMovesDuringAnInterruptionKeepsItsLabel() async throws {
    let library = try await MoveLibrary.withOldCopies(100)
    library.nas.addFile(newCopy, size: 500, content: "a")
    try await library.open("Library/Old", "Library/New")
    var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
    for _ in 0..<2 {
        let part = try await library.run(rescan, lookups: 170)
        #expect(!part.isDone)
        rescan = part.rescan
    }
    #expect(try !library.item(newCopy).isProvisional)

    library.nas.move(oldPlace, to: "Library/Later/moved.jpg")
    try await library.open("Library/Later")
    #expect(try await library.run(rescan, lookups: .max).isDone)

    #expect(try library.labels("Library/Later/moved.jpg") == [.red])
    #expect(try library.labels(newCopy) == [nil])
}

/// What a check has looked up says nothing in the next one once its matching has finished, also if that
/// had to leave some photos undecided.
@Test func theNextCheckLooksUpEverythingAgain() async throws {
    let library = try await MoveLibrary.withOldCopies(20)
    let nas = library.nas
    nas.move(oldPlace, to: "Elsewhere")
    nas.addFile(newCopy, size: 500, content: "a")
    // Nobody can tell whether these photos are back, so their new ones stay new.
    let oldPlaces = [oldPlace, "Library/Old/0.jpg"]
    try await library.open("Library/Old", "Library/B", "Library/New")
    for path in oldPlaces { nas.failLookup(of: path, .permissionDenied) }
    for _ in 0..<2 { try await library.indexer.fingerprintWhatIsLeft() }
    #expect(try library.item(newCopy).isProvisional)

    nas.move("Elsewhere", to: "Library/Stay/0.jpg")
    for path in oldPlaces { nas.failLookup(of: path, nil) }
    try await library.indexer.fingerprintWhatIsLeft()

    #expect(try library.labels(newCopy) == [nil])
    #expect(try library.items(oldPlace).map(\.colorLabel) == [.red])
}
