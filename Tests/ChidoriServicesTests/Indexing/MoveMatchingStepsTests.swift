// Covers "I open a folder while chidori looks for moved photos" and "Quitting while
// copies are compared" in features/indexing/folder-rescan.feature.
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

extension MoveLibrary {
    /// Another indexer for the same library that reads the catalog through `store`.
    fileprivate func indexer(reading store: CountingStore, batchSize: Int) -> CatalogIndexer {
        makeIndexer(
            catalog: catalog,
            fileSystem: nas,
            decoder: nas,
            connection: nas,
            batchSize: batchSize,
            contentHasher: nas,
            clock: clock,
            store: store
        )
    }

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
