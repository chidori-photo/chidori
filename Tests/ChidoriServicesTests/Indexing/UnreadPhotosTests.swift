// Covers photos that no check reads in features/labeling/labels-and-moves.feature.
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence
@testable import ChidoriServices

/// Why nothing seems to read the other photo.
private enum UnreadReason: CaseIterable {
    case jobWasAbandoned, folderFailedBeforeItWasDone, folderFailedLater
}

private enum NextCheck: CaseIterable {
    case ofAllFolders, onlyReading
}

private let unread = "Library/Unread/1.jpg"

/// The library of `makeLabeledInbox` and a folder `Unread`, whose first photo was indexed and has
/// the size of the labeled one, but no fingerprint.
private func makeLibrary(_ reason: UnreadReason, content: Character) async throws -> MoveLibrary {
    let library = try MoveLibrary(batchSize: 1)
    let nas = library.nas
    nas.addFolders("Library/Inbox", "Library/Archive")
    nas.addPhoto(inbox, "a")
    try await library.indexEverything()
    try await library.rescanAll()
    try await library.labelAndRead(inbox)

    nas.addFolders("Library/Unread")
    nas.addFile(unread, size: try library.item(inbox).fileSize, modified: 1_000, content: content)
    nas.addFile("Library/Unread/2.jpg", size: 900)
    let folder = try library.catalog.database.upsertFolder(
        volumeID: library.catalog.root.volumeID, parentID: library.catalog.root.id,
        path: try RelativePath("Library/Unread"), foundBy: .other
    )
    _ = try queueFolders(library.catalog, [folder.id])
    if reason != .folderFailedLater {
        // The user pauses the job once the first photo is saved, and while it reads the second one.
        let gate = TestGate()
        let reads = ReadLog()
        nas.setBeforeMetadata { path in
            guard path.hasSuffix("2.jpg") else { return }
            reads.add(path)
            gate.wait()
        }
        let job = Task { try await library.indexer.runNextJob() }
        try await waitUntil { !reads.paths.isEmpty && (try? library.items(unread).count) == 1 }
        job.cancel()
        gate.open()
        await #expect(throws: CancellationError.self) { _ = try await job.value }
        nas.setBeforeMetadata(nil)
    }
    switch reason {
    case .jobWasAbandoned:
        #expect(try await library.indexer.abandonJob())
    case .folderFailedLater:
        _ = try await library.indexer.runNextJob()
        _ = try queueFolders(library.catalog, [folder.id])
        fallthrough
    case .folderFailedBeforeItWasDone:
        nas.failListing(of: "Library/Unread", .permissionDenied)
        _ = try await library.indexer.runNextJob()
        #expect(try library.folder("Library/Unread").failure != nil)
    }
    #expect(try library.folder("Library/Unread").wasNeverFinished == (reason != .folderFailedLater))
    #expect(try library.item(unread).contentFingerprint == nil)
    return library
}

extension MoveLibrary {
    /// Opens the folders of the moved photo, and then reads only the photos that are left.
    fileprivate func seeMoveAndReadWhatIsLeft() async throws {
        for folder in ["Library/Inbox", "Library/Archive"] { _ = try await rescan(folder, policy: .folderOpen) }
        try await indexer.fingerprintWhatIsLeft()
    }
}

/// The new photo waited for the other one, which never got a fingerprint.
@Test(
    .timeLimit(.minutes(1)),
    arguments: [UnreadReason.jobWasAbandoned, .folderFailedBeforeItWasDone], NextCheck.allCases
)
private func aPhotoThatNoCheckReadsDoesNotHoldUpALabel(_ reason: UnreadReason, _ next: NextCheck) async throws {
    let library = try await makeLibrary(reason, content: "b")
    library.nas.move(inbox, to: archive)
    switch next {
    case .ofAllFolders: try await library.rescanAll()
    case .onlyReading: try await library.seeMoveAndReadWhatIsLeft()
    }
    #expect(try library.labels(archive) == [.red])
    #expect(try library.labels(unread) == [nil])
    #expect(try library.missingPaths().isEmpty)
    // A folder that failed before it was done is left to index jobs, with its photos.
    #expect(try (library.item(unread).contentFingerprint != nil) == (reason == .jobWasAbandoned))
}

/// Only its listing fails, so the check of all folders can still read the photo.
@Test(.timeLimit(.minutes(1)))
func aLabelWaitsForTheCheckThatReadsAFolderThatFailedLater() async throws {
    let library = try await makeLibrary(.folderFailedLater, content: "b")
    library.nas.move(inbox, to: archive)
    try await library.seeMoveAndReadWhatIsLeft()
    #expect(try library.labels(archive) == [nil])
    #expect(try library.labels(inbox) == [.red])
    try await library.rescanAll()
    #expect(try library.labels(archive) == [.red])
    #expect(try library.missingPaths().isEmpty)
}

/// Either of the two may be the photo that I labeled.
@Test(.timeLimit(.minutes(1)), arguments: [UnreadReason.jobWasAbandoned, .folderFailedLater])
private func anUnreadCopyIsComparedWithAMovedPhoto(_ reason: UnreadReason) async throws {
    let library = try await makeLibrary(reason, content: "a")
    library.nas.move(inbox, to: archive)
    try await library.seeMoveAndReadWhatIsLeft()
    for _ in 1...2 {
        #expect(try library.labels(archive) == [nil])
        #expect(try library.labels(unread) == [nil])
        #expect(try library.labels(inbox) == [.red])
        #expect(try library.item(inbox).isMissing)
        try await library.rescanAll()
    }
    #expect(try library.labels(archive) == [nil])
    #expect(try library.labels(unread) == [nil])
    #expect(try library.labels(inbox) == [.red])
}

/// Otherwise nothing would start to read them.
@Test(.timeLimit(.minutes(1)))
func photosOfAnAbandonedJobAreReadSoon() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runAllDueChecks(checks)
    try await library.index("New", ["new.jpg"])
    try library.catalog.database.write { db in
        try db.execute(
            sql: "UPDATE folders SET index_state = 'stale', last_checked_at = NULL WHERE display_name = 'New'"
        )
    }
    #expect(try await library.runDueCheck(checks) == FinishedCheck(folders: [], hashed: ["new.jpg"]))
}
