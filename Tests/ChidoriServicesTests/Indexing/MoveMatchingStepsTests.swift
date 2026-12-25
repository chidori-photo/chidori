// Covers "I open a folder while chidori looks for moved photos" and "Quitting while
// copies are compared" in features/indexing/folder-rescan.feature.
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

extension MoveLibrary {
    /// Saves the fingerprints of new photos without comparing them, as after an
    /// earlier check that was interrupted.
    fileprivate func saveFingerprints(_ paths: String...) throws {
        for path in paths {
            let item = try item(path)
            let fingerprint = try nas.quickFingerprint(
                atPath: testMountPath + "/" + path, size: item.fileSize, modifiedAt: item.modifiedAt
            )
            #expect(try catalog.database.saveFingerprint(fingerprint, of: item))
        }
    }
}

@Test(arguments: [true, false])
func matchingReadsOnlyAFewPhotosAtOnce(haveSameSize: Bool) async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Src", "Library/New")
    // Another photo of its size comes first, so that the moved one isn't in the first step.
    library.nas.addFile("Library/Src/first.jpg", content: "0")
    library.nas.addFile("Library/Src/old.jpg", content: "f")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/old.jpg")
    let old = try library.item("Library/Src/old.jpg")

    library.nas.move("Library/Src/old.jpg", to: "Library/New/moved.jpg")
    for (number, content) in "bcdeb".enumerated() {
        library.nas.addFile(
            "Library/New/\(number).jpg", size: haveSameSize ? 100 : 101 + Int64(number), content: content
        )
    }
    let store = CountingStore(base: library.catalog.database)
    let folder = try library.folder("Library/New")
    let report = try await library.indexer(reading: store, batchSize: 2)
        .rescanFolder(folder.id, policy: .scheduled)

    #expect(report.adoptedRenameMoveCount == 1)
    #expect(try library.item("Library/New/moved.jpg").id == old.id)
    #expect(try library.item("Library/New/moved.jpg").colorLabel == .red)
    let new = try library.catalog.database.mediaItems(inFolder: folder.id)
    #expect(new.count == 6)
    #expect(new.allSatisfy { !$0.isProvisional && $0.contentFingerprint != nil })
    let counts = store.matchingReads.compactMap { read in
        if case .items(let count) = read { count } else { nil }
    }
    #expect(counts.contains(2))
    #expect(counts.allSatisfy { $0 <= 2 }, "\(counts)")
}

/// Matches photos of three sizes, two at a time, and opens a folder after the read with
/// that number. Returns all reads.
private func readsOfMatching(openingAFolderAfter number: Int?) async throws -> [CountingStore.MatchingRead] {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/New", "Library/Opened")
    for (path, size, content) in [("1", 100, "b"), ("2", 100, "c"), ("3", 100, "d"), ("4", 200, "b"), ("5", 300, "b")] {
        library.nas.addFile("Library/New/\(path).jpg", size: Int64(size), content: Character(content))
    }
    try await library.indexEverything()
    try library.saveFingerprints(
        "Library/New/1.jpg", "Library/New/2.jpg", "Library/New/3.jpg", "Library/New/4.jpg",
        "Library/New/5.jpg", "Library/Other/known.jpg"
    )
    library.nas.addFile("Library/Opened/new.jpg")
    let opened = try library.folder("Library/Opened").id
    let store = CountingStore(base: library.catalog.database)
    let indexer = library.indexer(reading: store, batchSize: 2)
    let opening = Mutex<Task<RescanReport, any Error>?>(nil)
    store.setAfterMatchingRead { _ in
        guard store.matchingReads.count == number else { return }
        // This runs in the middle of the indexer's work, so on its actor, which the
        // compiler can't see. A task made there lines up for the actor at once, as
        // the click of a user would. No time passes in which matching could go on.
        indexer.assumeIsolated { indexer in
            let task = Task { try await indexer.rescanFolder(opened, policy: .folderOpen) }
            opening.withLock { $0 = task }
        }
    }

    var rescan = ScheduledRescan()
    var wasCanceled = false
    do {
        try await indexer.matchLeftovers(&rescan)
    } catch is CancellationError {
        wasCanceled = true
    }
    let task = opening.withLock { $0 }
    #expect(wasCanceled == (number != nil))
    #expect((task != nil) == (number != nil))
    if let task {
        #expect(try await task.value.addedItemCount == 1)
    }
    return store.matchingReads
}

@Test func openingAFolderEndsMatchingAfterTheStepItIsIn() async throws {
    let all = try await readsOfMatching(openingAFolderAfter: nil).count
    #expect(all > 8)
    // After the last read there is nothing left to end.
    for number in 1..<all {
        let reads = try await readsOfMatching(openingAFolderAfter: number)
        // Looking for the next size takes a moment, and belongs to the step before.
        let later = reads.dropFirst(number).filter { if case .items = $0 { true } else { false } }
        #expect(later.isEmpty, "opened after read \(number)")
    }
}

/// Each match is a write of its own, and a single step can find hundreds of them.
@Test func openingAFolderEndsMatchingBetweenTwoMatches() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Src", "Library/New", "Library/Opened")
    let photos: [(name: String, content: Character)] = [("1.jpg", "b"), ("2.jpg", "c")]
    for photo in photos { library.nas.addFile("Library/Src/\(photo.name)", content: photo.content) }
    try await library.indexEverything()
    try await library.rescanAll()
    let old = try photos.map { try library.item("Library/Src/\($0.name)").id }
    for photo in photos { library.nas.move("Library/Src/\(photo.name)", to: "Library/New/\(photo.name)") }
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    try library.saveFingerprints("Library/New/1.jpg", "Library/New/2.jpg")

    let opened = try library.folder("Library/Opened").id
    let opening = Mutex<Task<RescanReport, any Error>?>(nil)
    library.catalog.writer.setBeforeMatch {
        // As above, on the indexer's actor.
        library.indexer.assumeIsolated { indexer in
            let task = Task { try await indexer.rescanFolder(opened, policy: .folderOpen) }
            opening.withLock { $0 = $0 ?? task }
        }
    }
    var rescan = ScheduledRescan()
    var wasCanceled = false
    do {
        try await library.indexer.matchLeftovers(&rescan)
    } catch is CancellationError {
        wasCanceled = true
    }
    _ = try await opening.withLock { $0 }?.value
    #expect(wasCanceled)
    #expect(try photos.map { try library.item("Library/New/\($0.name)").id == old[0] } == [true, false])

    library.catalog.writer.setBeforeMatch(nil)
    try await library.rescanAll()
    #expect(try photos.map { try library.item("Library/New/\($0.name)").id } == old)
}

/// The user gives a moved photo a keyword, and its fingerprint is read, while matching
/// runs. By then matching has looked up on the NAS which photos are gone. It must not
/// take the photo for a new one, because it hasn't looked for the photo's old place.
@Test(arguments: [100, 200])
func aFingerprintReadDuringMatchingWaitsForTheNextTime(sizeOfOther: Int64) async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Src", "Library/New")
    library.nas.addFile("Library/Src/old.jpg", content: "b")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/old.jpg")
    let old = try library.item("Library/Src/old.jpg")
    library.nas.move("Library/Src/old.jpg", to: "Library/New/moved.jpg")
    library.nas.addFile("Library/New/other.jpg", size: sizeOfOther, content: "c")
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    try library.saveFingerprints("Library/New/other.jpg")

    let store = CountingStore(base: library.catalog.database)
    let indexer = library.indexer(reading: store, batchSize: 2)
    let saved = Mutex(false)
    store.setAfterMatchingRead { read in
        guard read == .nextSize(nil) else { return }
        try? library.saveFingerprints("Library/New/moved.jpg")
        saved.withLock { $0 = true }
    }
    var rescan = ScheduledRescan()
    try await indexer.matchLeftovers(&rescan)
    #expect(saved.withLock { $0 })
    #expect(try library.item("Library/New/moved.jpg").contentFingerprint != nil)
    #expect(try library.item("Library/New/moved.jpg").isProvisional)

    try await library.rescanAll()
    #expect(try library.item("Library/New/moved.jpg").id == old.id)
    #expect(try library.item("Library/New/moved.jpg").colorLabel == .red)
}

/// Two copies replaced a labeled photo, so nobody knows which of them it is. Every write
/// in turn is the last one before chidori quits. If only one copy were marked as compared,
/// the other would look like the only new photo next time, and get the label.
@Test func quittingWhileCopiesAreComparedMatchesNoneOfThem() async throws {
    var writes = 0
    var isInterrupted = true
    while isInterrupted {
        try #require(writes < 100)
        let library = try MoveLibrary(batchSize: 1)
        library.nas.addFolders("Library/Src", "Library/New")
        library.nas.addFile("Library/Src/old.jpg", content: "b")
        try await library.indexEverything()
        try await library.rescanAll()
        try library.label("Library/Src/old.jpg")
        library.nas.move("Library/Src/old.jpg", to: "Library/New/1.jpg")
        library.nas.addFile("Library/New/2.jpg", content: "b")
        // Now the catalog knows both, so the first one waits for the second.
        _ = try await library.rescan("Library/New", policy: .folderOpen)

        library.catalog.writer.setWritesLeft(writes)
        do {
            try await library.rescanAll()
            isInterrupted = false
        } catch {}
        library.catalog.writer.setWritesLeft(nil)
        try await library.rescanAll()
        #expect(try library.item("Library/Src/old.jpg").colorLabel == .red, "after \(writes) writes")
        #expect(try library.item("Library/Src/old.jpg").isMissing, "after \(writes) writes")
        let copies = try ["1", "2"].map { try library.item("Library/New/\($0).jpg") }
        #expect(copies.allSatisfy { !$0.isProvisional && $0.colorLabel == nil }, "after \(writes) writes")
        writes += 1
    }
    #expect(writes > 3)
}

/// Matching looks up a photo on the NAS, because a new one has the same content, and finds
/// another file there: a missing labeled photo that was moved into its place. That file has
/// another size than all new photos that matching knew when it began.
@Test(arguments: [true, false])
func aFileFoundDuringMatchingIsComparedToo(isReadable: Bool) async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Src", "Library/New")
    nas.addFile("Library/Src/photo.jpg", content: "b")
    nas.addFile("Library/Src/labeled.jpg", size: 200, content: "c")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/labeled.jpg")
    let labeled = try library.item("Library/Src/labeled.jpg")
    nas.remove("Library/Src/labeled.jpg")
    _ = try await library.rescan("Library/Src")
    nas.addFile("Library/New/copy.jpg", content: "b")
    if !isReadable {
        // It may be the labeled photo, and so may the file that can't be read.
        nas.addFile("Library/New/other.jpg", size: 200, content: "c")
        nas.setBeforeHash { if $0 == "Library/Src/photo.jpg" { throw ContentHashingError.ioFailure(5) } }
    }
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    try library.saveFingerprints("Library/New/copy.jpg")
    if !isReadable {
        try library.saveFingerprints("Library/New/other.jpg")
    }
    nas.addFile("Library/Src/photo.jpg", size: 200, modified: 2_000, content: "c")

    var rescan = ScheduledRescan()
    try await library.indexer.matchLeftovers(&rescan)

    #expect(try !library.item("Library/New/copy.jpg").isProvisional)
    if isReadable {
        #expect(try library.item("Library/Src/photo.jpg").id == labeled.id)
        #expect(try library.item("Library/Src/photo.jpg").colorLabel == .red)
    } else {
        #expect(try library.item("Library/New/other.jpg").isProvisional)
        #expect(try library.item("Library/Src/labeled.jpg").id == labeled.id)
        #expect(try library.item("Library/Src/labeled.jpg").isMissing)
    }
}

/// When the user labels a new photo, its fingerprint is saved at any moment, also between
/// two reads of the same size.
private enum PhotoLabeledMeanwhile: CaseIterable {
    /// It has no fingerprint, so its size waits.
    case isNew
    /// The check couldn't read it before, so its size doesn't wait for it.
    case couldNotBeRead
    /// As above, and a photo with a label is found gone during the lookups. That one is no
    /// longer new, so the number of new photos stays the same.
    case couldNotBeReadAndAnotherIsGone
}

/// Matches photos of one size, two at a time, and saves a fingerprint after the read with
/// that number, or when a photo is looked up on the NAS if that is 0. Returns how many reads
/// there were.
///
/// The photo was moved, but still counts as present in its old place. With `hasTwin`, a missing
/// one has the same content, so only looking up the old place shows that it could be either.
/// Without, it must not count as compared before that, or it never gets its label back.
private func readsOfMatching(
    savingAFingerprintAfter number: Int?, of photo: PhotoLabeledMeanwhile, hasTwin: Bool
) async throws -> Int {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Src", "Library/New", "Library/Third")
    nas.addFile("Library/Src/original.jpg", content: "b")
    nas.addFile("Library/Src/twin.jpg", content: hasTwin ? "b" : "e")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/original.jpg", .red)
    try library.label("Library/Src/twin.jpg", .blue)
    let twin = try library.item("Library/Src/twin.jpg")
    nas.remove("Library/Src/twin.jpg")
    _ = try await library.rescan("Library/Src")

    // The one that is gone has a time of its own. Otherwise matching would read the photo
    // itself, as a twin.
    // The photo has the last fingerprint but one, so that it can also be on a later page.
    for content in "01c" { nas.addFile("Library/New/\(content).jpg", content: content) }
    if photo == .couldNotBeReadAndAnotherIsGone { nas.addFile("Library/New/gone.jpg", modified: 7_000, content: "d") }
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    try library.saveFingerprints("Library/New/0.jpg", "Library/New/1.jpg", "Library/New/c.jpg")
    if photo == .couldNotBeReadAndAnotherIsGone {
        try library.saveFingerprints("Library/New/gone.jpg")
        try library.label("Library/New/gone.jpg", .green)
        nas.move("Library/New/gone.jpg", to: "Library/Third/copy.jpg")
        _ = try await library.rescan("Library/Third", policy: .folderOpen)
        try library.saveFingerprints("Library/Third/copy.jpg")
    }
    let moved = "Library/New/moved.jpg"
    nas.move("Library/Src/original.jpg", to: moved)
    // Without this, opening the folder would mark it missing before matching looks it up.
    if photo == .couldNotBeReadAndAnotherIsGone { nas.addFile("Library/New/gone.jpg", modified: 7_000, content: "d") }
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    if photo == .couldNotBeReadAndAnotherIsGone { nas.remove("Library/New/gone.jpg") }

    let store = CountingStore(base: library.catalog.database)
    let isSaved = Mutex(false)
    @Sendable func save() {
        guard isSaved.withLock({ let wasSaved = $0; $0 = true; return !wasSaved }) else { return }
        #expect(throws: Never.self) { try library.saveFingerprints(moved) }
    }
    if number == 0 {
        nas.setBeforeLookup { if $0 == "Library/New/gone.jpg" { save() } }
    }
    store.setAfterMatchingRead { _ in
        if store.matchingReads.count == number { save() }
    }
    var rescan = ScheduledRescan()
    if photo != .isNew { rescan.recordHashFailure(of: try RelativePath(moved).canonicalKey) }
    try await library.indexer(reading: store, batchSize: 2).matchLeftovers(&rescan)

    #expect(isSaved.withLock { $0 } == (number != nil))
    let missing = try library.items("Library/Src/twin.jpg")
    #expect(missing.map(\.id) == [twin.id], "\(photo), saved after read \(number ?? -1)")
    #expect(missing.map(\.isMissing) == [true])
    let reads = store.matchingReads.count
    // The next check looks up the old place. With the twin, there are two photos it could be.
    store.setAfterMatchingRead(nil)
    nas.setBeforeLookup(nil)
    try await library.rescanAll()
    #expect(try library.labels("Library/Src/original.jpg") == (hasTwin ? [.red] : []))
    #expect(try library.labels(moved) == [hasTwin ? nil : .red], "\(photo), saved after read \(number ?? -1)")
    #expect(try library.labels("Library/Src/twin.jpg") == [.blue])
    #expect(try !library.item(moved).isProvisional)
    return reads
}

@Test(arguments: PhotoLabeledMeanwhile.allCases, [true, false])
private func aFingerprintSavedBetweenTwoReadsWaitsForTheNextTime(
    photo: PhotoLabeledMeanwhile, hasTwin: Bool
) async throws {
    let all = try await readsOfMatching(savingAFingerprintAfter: nil, of: photo, hasTwin: hasTwin)
    #expect(all > 5)
    for number in 1...all {
        _ = try await readsOfMatching(savingAFingerprintAfter: number, of: photo, hasTwin: hasTwin)
    }
    if photo == .couldNotBeReadAndAnotherIsGone {
        _ = try await readsOfMatching(savingAFingerprintAfter: 0, of: photo, hasTwin: hasTwin)
    }
}

/// The second of two copies couldn't be read before, so the first one looks like the only
/// new photo. Then the user labels the second one.
@Test func aCopyWhoseFingerprintIsSavedRightBeforeTheMatchPreventsIt() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Src", "Library/New")
    library.nas.addFile("Library/Src/old.jpg", content: "b")
    try await library.indexEverything()
    try await library.rescanAll()
    let old = try library.item("Library/Src/old.jpg")
    library.nas.move("Library/Src/old.jpg", to: "Library/New/1.jpg")
    _ = try await library.rescan("Library/Src")
    library.nas.addFile("Library/New/2.jpg", content: "b")
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    try library.saveFingerprints("Library/New/1.jpg")

    let store = CountingStore(base: library.catalog.database)
    store.setAfterMatchingRead { read in
        // The lookups read three photos of this size and the known one, and matching reads
        // them again. The only read of a single one is that of the photos to match.
        guard read == .items(count: 1) else { return }
        #expect(throws: Never.self) { try library.saveFingerprints("Library/New/2.jpg") }
    }
    var rescan = ScheduledRescan()
    rescan.recordHashFailure(of: try RelativePath("Library/New/2.jpg").canonicalKey)
    try await library.indexer(reading: store, batchSize: 200).matchLeftovers(&rescan)

    #expect(try library.item("Library/New/2.jpg").contentFingerprint != nil)
    #expect(try library.items("Library/Src/old.jpg").map(\.id) == [old.id])
}

/// Two copies were compared and wait to be marked, when the user labels a third one that
/// couldn't be read before. If only the third one stayed new, it would get the label of the
/// missing photo the next time, although each of them may be that photo.
///
/// The fingerprint is saved after a read that comes after all lookups:
/// - With 200 photos at once, reads 1 and 2 are those of the first size. The third is the
///   first one of the second size, while the copies wait for the end.
/// - With 3 at once, reads 1 to 3 look for missing photos, and the fifth is the second one
///   of photos to match. The match after it notices the new fingerprint and leaves the size.
@Test(arguments: [(batchSize: 200, read: 3), (batchSize: 3, read: 5)])
func copiesStayNewIfAnotherOneGetsItsFingerprintBeforeTheyAreMarked(batchSize: Int, read: Int) async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Src", "Library/New")
    nas.addFile("Library/Src/twin.jpg", size: 300, content: "b")
    nas.addFile("Library/Src/old.jpg", size: 300, content: "c")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/twin.jpg", .red)
    try library.label("Library/Src/old.jpg", .blue)
    let twin = try library.item("Library/Src/twin.jpg")
    nas.remove("Library/Src/twin.jpg")
    nas.move("Library/Src/old.jpg", to: "Library/New/moved.jpg")
    _ = try await library.rescan("Library/Src")
    let copies = ["Library/New/1.jpg", "Library/New/2.jpg", "Library/New/3.jpg"]
    for copy in copies { nas.addFile(copy, size: 300, content: "b") }
    nas.addFile("Library/New/other.jpg", size: 300, content: "d")
    nas.addFile("Library/New/larger.jpg", size: 400, content: "b")
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    try library.saveFingerprints(
        copies[0], copies[1], "Library/New/moved.jpg", "Library/New/other.jpg", "Library/New/larger.jpg"
    )

    let store = CountingStore(base: library.catalog.database)
    store.setAfterMatchingRead { _ in
        let afterLookups = store.matchingReads.split(separator: .nextSize(nil), omittingEmptySubsequences: false)
        guard afterLookups.count == 2, afterLookups[1].count == read else { return }
        #expect(throws: Never.self) { try library.saveFingerprints(copies[2]) }
    }
    var rescan = ScheduledRescan()
    rescan.recordHashFailure(of: try RelativePath(copies[2]).canonicalKey)
    try await library.indexer(reading: store, batchSize: batchSize).matchLeftovers(&rescan)

    #expect(try library.item(copies[2]).contentFingerprint != nil)
    #expect(try copies.map { try library.item($0).isProvisional } == [true, true, true])
    // Only the second case leaves the size before its last match.
    #expect(try library.item("Library/New/moved.jpg").isProvisional == (batchSize == 3))
    // Another size doesn't wait for them.
    #expect(try !library.item("Library/New/larger.jpg").isProvisional)

    store.setAfterMatchingRead(nil)
    try await library.rescanAll()
    #expect(try library.items("Library/Src/twin.jpg").map(\.id) == [twin.id])
    #expect(try library.items("Library/Src/twin.jpg").map(\.isMissing) == [true])
    #expect(try copies.flatMap { try library.labels($0) } == [nil, nil, nil])
    #expect(try copies.allSatisfy { try !library.item($0).isProvisional })
    #expect(try library.labels("Library/New/moved.jpg") == [.blue])
}

/// Following a photo reads only items with its fingerprint. A new photo of the same size
/// without one still holds up that size, also if it gets its fingerprint right after that.
@Test(arguments: [true, false])
func aNewPhotoOfASizeThatIsFoundLateHoldsItUp(getsFingerprint: Bool) async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Src", "Library/New")
    nas.addFile("Library/Src/place.jpg", content: "b")
    nas.addFile("Library/Src/labeled.jpg", size: 200, modified: 2_000, content: "c")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/labeled.jpg")
    nas.move("Library/Src/place.jpg", to: "Library/New/moved.jpg")
    nas.move("Library/Src/labeled.jpg", to: "Library/Src/place.jpg")
    // With the time of the labeled photo it would be a twin, and read at once.
    nas.addFile("Library/New/copy.jpg", size: 200, modified: 3_000, content: "c")
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    try library.saveFingerprints("Library/New/moved.jpg")

    let store = CountingStore(base: library.catalog.database)
    let isSaved = Mutex(false)
    store.setAfterMatchingRead { _ in
        // The first read after the search for sizes is the one that follows the photo.
        guard getsFingerprint, store.matchingReads.dropLast().last == .nextSize(nil) else { return }
        #expect(throws: Never.self) { try library.saveFingerprints("Library/New/copy.jpg") }
        isSaved.withLock { $0 = true }
    }
    var rescan = ScheduledRescan()
    try await library.indexer(reading: store).matchLeftovers(&rescan)

    #expect(isSaved.withLock { $0 } == getsFingerprint)
    #expect(try !library.item("Library/New/moved.jpg").isProvisional)
    #expect(try library.item("Library/Src/place.jpg").isProvisional)
    #expect(try library.item("Library/New/copy.jpg").isProvisional)
    #expect(try library.item("Library/Src/labeled.jpg").isMissing)

    // Either of the two may be the labeled photo.
    try await library.rescanAll()
    #expect(try library.labels("Library/Src/labeled.jpg") == [.red])
    #expect(try library.labels("Library/Src/place.jpg") == [nil])
    #expect(try library.labels("Library/New/copy.jpg") == [nil])
}

/// Matching reads the items in steps, and gives way before each. If the user takes back a
/// label that prevented a match meanwhile, the catalog allows it.
@Test func aLabelRemovedDuringMatchingNoLongerPreventsIt() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Src", "Library/New")
    library.nas.addFile("Library/Src/old.jpg", content: "b")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Src/old.jpg", .red)
    let old = try library.item("Library/Src/old.jpg")
    library.nas.move("Library/Src/old.jpg", to: "Library/New/moved.jpg")
    _ = try await library.rescan("Library/Src")
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    try library.saveFingerprints("Library/New/moved.jpg")
    try library.label("Library/New/moved.jpg", .blue)

    let store = CountingStore(base: library.catalog.database)
    store.setAfterMatchingRead { read in
        // The only read of a single photo is that of the photos to match.
        guard read == .items(count: 1) else { return }
        #expect(throws: Never.self) { try library.label("Library/New/moved.jpg", nil) }
    }
    var rescan = ScheduledRescan()
    try await library.indexer(reading: store, batchSize: 200).matchLeftovers(&rescan)

    #expect(try library.item("Library/New/moved.jpg").id == old.id)
    #expect(try library.labels("Library/New/moved.jpg") == [.red])
}
