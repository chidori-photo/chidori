// Covers fingerprints of labeled photos in
// features/labeling/labels-and-moves.feature.
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// How chidori finds out where the photo went.
enum MoveDiscovery: CaseIterable, Sendable {
    case wholeLibrary, openedNewFolderFirst, openedOldFolderFirst, newPhotosOnly, onlyNewFolderWithinTheLimit
}

/// An indexed library whose photos `Library/Inbox/<name>` have no fingerprint.
/// `hasher` reads the fingerprints and can block.
private func makeInbox(
    _ names: [String], hasher: StalledReads, reader: NASReader = NASReader()
) async throws -> MoveLibrary {
    let library = try MoveLibrary(hasher: hasher, reader: reader)
    library.nas.addFolders("Library/Inbox")
    for name in names { library.nas.addFile("Library/Inbox/" + name) }
    try await library.indexEverything()
    return library
}

private extension MoveLibrary {
    func ids(_ names: [String]) throws -> [Int64] {
        let names = Set(names)
        return try allItems().filter { names.contains($0.displayName) }.map(\.id)
    }

    /// The names in the inbox that have a fingerprint.
    func hashedNames() throws -> [String] {
        try allItems().filter { $0.contentFingerprint != nil }.map(\.displayName).sorted()
    }
}

// MARK: - Right after labeling

@Test(.timeLimit(.minutes(1)), arguments: MoveDiscovery.allCases)
func labelFollowsAPhotoThatMovesBeforeAnyCheck(discovery: MoveDiscovery) async throws {
    let library = try await makeLabeledInbox(isHashed: false)
    let id = try library.item(inbox).id
    try await library.labelAndRead(inbox)
    library.nas.move(inbox, to: archive)

    let archiveID = try library.folder("Library/Archive").id
    switch discovery {
    case .wholeLibrary:
        break
    case .openedNewFolderFirst:
        _ = try await library.rescan("Library/Archive", policy: .folderOpen)
    case .openedOldFolderFirst:
        _ = try await library.rescan("Library/Inbox", policy: .folderOpen)
    case .newPhotosOnly:
        // The old folder isn't checked, so both items still count as present.
        var rescan = ScheduledRescan(newPhotosIn: [archiveID], since: 1)
        try await library.indexer.rescanScheduledFolders(&rescan)
    case .onlyNewFolderWithinTheLimit:
        library.nas.addPhoto("Library/Archive/z.jpg", "z")
        try library.catalog.database.write { db in
            try db.execute(sql: "UPDATE folders SET last_checked_at = 0 WHERE id = ?", arguments: [archiveID])
        }
        _ = try await library.rescan("Library/Archive", policy: .folderOpen)
        try await library.indexer.rescanScheduledFolders(hashingLimit: 1)
    }
    try await library.rescanAll()

    #expect(try library.item(archive).id == id)
    #expect(try library.labels(archive) == [.red])
    #expect(try library.items(inbox).isEmpty)
}

/// Two labeled copies aren't a move.
@Test(.timeLimit(.minutes(1)))
func aCopyOfALabeledPhotoStaysACopy() async throws {
    let library = try await makeLabeledInbox(isHashed: false)
    try await library.labelAndRead(inbox)
    #expect(try library.item(inbox).contentFingerprint != nil)
    library.nas.addPhoto(archive, "a")
    _ = try await library.rescan("Library/Archive", policy: .folderOpen)
    var rescan = ScheduledRescan(newPhotosIn: [try library.folder("Library/Archive").id], since: 1)
    try await library.indexer.rescanScheduledFolders(&rescan)
    try await library.rescanAll()
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.labels(archive) == [nil])
}

/// Many labeled photos would hold up the next check for long.
@Test(.timeLimit(.minutes(1)))
func aLabeledPhotoIsLookedUpOnlyIfThereIsAnotherLikeIt() async throws {
    let library = try await makeLabeledInbox(isHashed: false)
    try await library.labelAndRead(inbox)
    try await library.rescanAll()
    #expect(library.nas.lookups.isEmpty)
    #expect(try !library.item(inbox).isProvisional)
}

/// It hasn't been compared with the others yet, and may be a moved photo itself.
@Test(.timeLimit(.minutes(1)))
func aLabeledNewPhotoCanStillBeRecognizedAsAMovedOne() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive")
    library.nas.addPhoto(inbox, "a")
    try await library.indexEverything()
    try await library.rescanAll()
    let id = try library.item(inbox).id
    library.nas.move(inbox, to: archive)
    _ = try await library.rescan("Library/Archive", policy: .folderOpen)

    try await library.labelAndRead(archive)
    #expect(try library.item(archive).contentFingerprint != nil)
    try await library.rescanAll()
    #expect(try library.item(archive).id == id)
    #expect(try library.labels(archive) == [.red])
}

@Test(.timeLimit(.minutes(1)))
func aPhotoReplacedWhileItIsReadGetsNoFingerprint() async throws {
    let library = try await makeLabeledInbox(isHashed: false)
    library.nas.addPhoto("Library/Inbox/b.jpg", "b")
    try await library.indexEverything()
    library.nas.setAfterReading { path in
        if path == inbox { library.nas.addFile(inbox, size: 197, modified: 500_000, content: "c") }
    }
    try await library.labelAndRead(inbox, "Library/Inbox/b.jpg")

    #expect(try library.item(inbox).contentFingerprint == nil)
    #expect(try library.item("Library/Inbox/b.jpg").contentFingerprint != nil)
}

/// The catalog notices it, because the read had already ended.
@Test(.timeLimit(.minutes(1)))
func aPhotoWhosePlaceAnotherTookMeanwhileGetsNoFingerprint() async throws {
    let hasher = StalledReads()
    defer { hasher.open() }
    let library = try await makeInbox(["1.jpg"], hasher: hasher)
    let ids = try library.ids(["1.jpg"])
    await library.indexer.readFingerprints(ofItems: ids)
    try await hasher.waitForBlocked(1)
    // Without a label, the item takes over the new file.
    library.nas.addFile("Library/Inbox/1.jpg", size: 200, modified: 9_000)
    _ = try await library.rescan("Library/Inbox", policy: .folderOpen)
    hasher.release(1)
    await library.indexer.waitForFingerprints()
    let item = try library.item("Library/Inbox/1.jpg")
    #expect(item.id == ids[0] && item.fileSize == 200)
    #expect(item.contentFingerprint == nil)

    hasher.letNewReadsPass()
    library.nas.addFile("Library/Inbox/1.jpg", modified: 9_000)
    _ = try await library.rescan("Library/Inbox", policy: .folderOpen)
    await library.indexer.readFingerprints(ofItems: ids)
    await library.indexer.waitForFingerprints()
    #expect(try library.hashedNames() == ["1.jpg"])
}

/// One at a time, so nothing else waits long for its turn.
@Test(.timeLimit(.minutes(1)))
func manyPhotosAreReadOneAtATimeAndEachOnlyOnce() async throws {
    let names = (0..<450).map { "\($0).jpg" }
    let hasher = StalledReads()
    defer { hasher.open() }
    let reader = NASReader(maxReads: 2, maxThreads: 4)
    let library = try await makeInbox(names, hasher: hasher, reader: reader)
    let ids = try library.ids(names)

    await library.indexer.readFingerprints(ofItems: ids)
    await library.indexer.readFingerprints(ofItems: ids)
    try await hasher.waitForBlocked(1)
    #expect(reader.runningCount == 1 && reader.waitingCount == 0)
    await library.indexer.readFingerprints(ofItems: ids)

    // Opening a folder and indexing go on beside it.
    library.nas.addFile("Library/Other/new.jpg")
    #expect(try await library.rescan("Library/Other", policy: .folderOpen).addedItemCount == 1)
    try await library.indexEverything()
    #expect(hasher.blockedCount == 1)

    hasher.open()
    await library.indexer.waitForFingerprints()
    await library.indexer.readFingerprints(ofItems: ids)
    await library.indexer.waitForFingerprints()
    #expect(hasher.maxBlockedCount == 1)
    #expect(hasher.startedCount == names.count)
    #expect(try library.hashedNames().count == names.count)
}

/// Pausing the job ends its own reads, but not this one.
@Test(.timeLimit(.minutes(1)))
func pausingAnIndexJobDoesNotEndTheReading() async throws {
    let hasher = StalledReads()
    let decoder = StalledReads { $0.hasSuffix("new.jpg") }
    defer { hasher.open(); decoder.open() }
    let library = try await makeInbox(["1.jpg", "2.jpg"], hasher: hasher)
    let indexer = makeIndexer(
        catalog: library.catalog, fileSystem: library.nas, decoder: decoder,
        connection: library.nas, contentHasher: hasher, reader: NASReader()
    )
    await indexer.readFingerprints(ofItems: try library.ids(["1.jpg", "2.jpg"]))
    try await hasher.waitForBlocked(1)

    library.nas.addFile("Library/Inbox/new.jpg")
    _ = try queueEverything(library.catalog)
    let job = Task { try await indexer.runNextJob() }
    try await decoder.waitForBlocked(1)
    job.cancel()
    await #expect(throws: CancellationError.self) { try await job.value }

    hasher.open()
    await indexer.waitForFingerprints()
    #expect(try library.hashedNames() == ["1.jpg", "2.jpg"])
}

// MARK: - When reading fails

@Test(.timeLimit(.minutes(1)))
func anUnreadablePhotoDoesNotHoldUpTheOthers() async throws {
    let hasher = StalledReads()
    defer { hasher.open() }
    let names = ["1.jpg", "2.jpg"]
    let library = try await makeInbox(names, hasher: hasher)
    await library.indexer.readFingerprints(ofItems: try library.ids(names))
    try await hasher.waitForBlocked(1)
    hasher.release(1, throwing: ContentHashingError.permissionDenied)
    try await hasher.waitForRead(2)
    hasher.release(2)
    await library.indexer.waitForFingerprints()
    #expect(hasher.startedCount == 2)
    #expect(try library.hashedNames() == ["2.jpg"])
}

/// For example, because they were moved before their turn.
@Test(.timeLimit(.minutes(1)))
func manyUnreadablePhotosDoNotHoldUpTheOthers() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox")
    let bad = (0..<5).map { "Library/Inbox/a\($0).jpg" }
    let good = (10..<30).map { "Library/Inbox/b\($0).jpg" }
    for path in bad + good { library.nas.addFile(path) }
    try await library.indexEverything()
    let tried = Mutex<[String]>([])
    library.nas.setBeforeHash { path in
        tried.withLock { $0.append(path) }
        if bad.contains(path) { throw ContentHashingError.notFound }
    }
    for path in bad + good { try library.label(path) }
    let ids = try (bad + good).map { try library.item($0).id }
    await library.indexer.readFingerprints(ofItems: ids)
    await library.indexer.waitForFingerprints()
    #expect(tried.withLock { $0.sorted() } == bad + good)
    #expect(try good.allSatisfy { try library.item($0).contentFingerprint != nil })
}

enum ReadingOutage: CaseIterable, Sendable {
    case unavailable, noAnswer, everyFileFails
}

/// It gives up at once if the NAS is gone, and otherwise tries each photo once. The
/// next scheduled rescan reads what is left.
@Test(.timeLimit(.minutes(1)), arguments: ReadingOutage.allCases)
func anOutageLeavesTheRestToTheNextCheck(outage: ReadingOutage) async throws {
    let hasher = StalledReads()
    defer { hasher.open() }
    let timeLimit = ManualTimeLimit()
    let names = (0..<9).map { "\($0).jpg" }
    let library = try await makeInbox(names, hasher: hasher, reader: NASReader(maxReads: 16, maxThreads: 64) {
        timeLimit.schedule($0)
    })
    let ids = try library.ids(names)
    for name in names { try library.label("Library/Inbox/" + name) }
    await library.indexer.readFingerprints(ofItems: ids)
    try await hasher.waitForBlocked(1)

    switch outage {
    case .unavailable:
        hasher.release(1, throwing: ContentHashingError.unavailable)
    case .noAnswer:
        library.nas.setConnected(false)
        timeLimit.pass()
    case .everyFileFails:
        // Something else can still be read, so this doesn't count as an outage.
        for number in 1...names.count {
            try await hasher.waitForRead(number)
            hasher.release(number, throwing: ContentHashingError.ioFailure(5))
        }
    }
    await library.indexer.waitForFingerprints()
    #expect(hasher.startedCount == (outage == .everyFileFails ? names.count : 1))
    #expect(try library.hashedNames().isEmpty)
    #expect(try library.folder("Library/Inbox").indexState == .indexed)

    library.nas.setConnected(true)
    hasher.open()
    try await library.rescanAll()
    #expect(try library.hashedNames().count == names.count + 1)
}

/// The volume isn't mounted when the label is given, and later it is.
@Test(.timeLimit(.minutes(1)))
func photosLabeledWithoutTheVolumeAreReadLater() async throws {
    let hasher = StalledReads(blocks: { _ in false })
    let library = try await makeInbox(["1.jpg"], hasher: hasher)
    let mount = MutableMount()
    let indexer = makeIndexer(
        catalog: library.catalog, fileSystem: library.nas, decoder: library.nas,
        mountResolver: mount, contentHasher: hasher
    )
    let ids = try library.ids(["1.jpg"])
    await indexer.readFingerprints(ofItems: ids)
    await indexer.waitForFingerprints()
    #expect(hasher.readPaths.isEmpty)

    mount.path = testMountPath
    await indexer.readFingerprints(ofItems: ids)
    await indexer.waitForFingerprints()
    #expect(try library.hashedNames() == ["1.jpg"])

    // Now there is nothing to read, so the volume isn't needed.
    let lookups = mount.lookupCount
    await indexer.readFingerprints(ofItems: ids)
    await indexer.waitForFingerprints()
    #expect(mount.lookupCount == lookups)
}

private final class MutableMount: VolumeMountResolver, @unchecked Sendable {
    var path: String?
    var lookupCount = 0
    func mountPath(for volume: Volume) -> String? {
        lookupCount += 1
        return path
    }
}

@Test(.timeLimit(.minutes(1)))
func missingPhotosAreNotRead() async throws {
    let hasher = StalledReads(blocks: { _ in false })
    let names = (0..<7).map { "\($0).jpg" }
    let library = try await makeInbox(names, hasher: hasher)
    let ids = try library.ids(names)
    try library.catalog.database.markMediaItemsMissing(ids: Array(ids.dropLast()))
    await library.indexer.readFingerprints(ofItems: ids)
    await library.indexer.waitForFingerprints()
    #expect(hasher.readPaths.count == 1)
    #expect(try library.hashedNames() == ["6.jpg"])
}

// MARK: - Labeled photos first

@Test(.timeLimit(.minutes(1)))
func aCheckReadsLabeledPhotosFirst() async throws {
    let hasher = StalledReads(blocks: { _ in false })
    let library = try await makeInbox(["1.jpg", "2.jpg", "3.jpg"], hasher: hasher)
    try library.label("Library/Inbox/3.jpg")
    try await library.indexer.rescanScheduledFolders(hashingLimit: 1)
    #expect(try library.hashedNames() == ["3.jpg"])
    try await library.indexer.rescanScheduledFolders(hashingLimit: 1)
    #expect(try library.hashedNames().count == 2)
}

/// Only for new photos, it leaves other folders alone.
@Test(.timeLimit(.minutes(1)))
func aCheckOfNewPhotosReadsOnlyLabeledPhotosInItsFolders() async throws {
    let hasher = StalledReads(blocks: { _ in false })
    let library = try await makeInbox(["1.jpg", "2.jpg"], hasher: hasher)
    try library.label("Library/Inbox/2.jpg")
    try library.label("Library/Other/known.jpg")
    var rescan = ScheduledRescan(
        newPhotosIn: [try library.folder("Library/Inbox").id], since: 1, hashingLimit: 1
    )
    try await library.indexer.rescanScheduledFolders(&rescan)
    #expect(try library.hashedNames() == ["2.jpg"])
}

@Test(.timeLimit(.minutes(1)))
func anInterruptedCheckGoesOnWithTheOtherLabeledPhotos() async throws {
    let hasher = StalledReads { $0.hasSuffix("3.jpg") }
    defer { hasher.open() }
    let library = try await makeInbox(["1.jpg", "2.jpg", "3.jpg", "4.jpg"], hasher: hasher)
    for name in ["2.jpg", "3.jpg", "4.jpg"] { try library.label("Library/Inbox/" + name) }
    let check = Task {
        var rescan = ScheduledRescan(hashingLimit: 4)
        await #expect(throws: CancellationError.self) {
            try await library.indexer.rescanScheduledFolders(&rescan)
        }
        return rescan
    }
    try await hasher.waitForBlocked(1)
    check.cancel()
    var rescan = await check.value
    #expect(try library.hashedNames() == ["2.jpg"])

    hasher.open()
    try await library.indexer.rescanScheduledFolders(&rescan)
    // The read that was cut off counts too.
    #expect(hasher.readPaths.count == 4)
    #expect(try library.hashedNames() == ["2.jpg", "3.jpg", "4.jpg"])
}

@Test(.timeLimit(.minutes(1)))
func aCheckTriesALabeledPhotoThatCannotBeReadOnlyOnce() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox")
    library.nas.addFile(inbox)
    try await library.indexEverything()
    try library.label(inbox)
    let tried = Mutex<[String]>([])
    library.nas.setBeforeHash { path in
        tried.withLock { $0.append(path) }
        if path == inbox { throw ContentHashingError.permissionDenied }
    }
    try await library.rescanAll()
    #expect(tried.withLock { $0 } == [inbox, "Library/Other/known.jpg"])
}

@Test(.timeLimit(.minutes(1)))
func aCheckFindsOutThatALabeledPhotoWasReplacedWhileItWasRead() async throws {
    let library = try await makeLabeledInbox(isHashed: false)
    let first = try library.item(inbox)
    library.nas.setAfterReading { path in
        if path == inbox {
            library.nas.addFile(inbox, size: first.fileSize, modified: 200_000, content: "b")
        }
    }
    try await library.rescanAll()
    let items = try library.items(inbox)
    #expect(items.map(\.colorLabel) == [.red, nil])
    #expect(items.map(\.isMissing) == [true, false])
    #expect(items.first?.contentFingerprint == nil)
}

/// The check makes way after a labeled photo couldn't be read.
@Test(.timeLimit(.minutes(1)))
func anInterruptedCheckDoesNotTryAnUnreadableLabeledPhotoAgain() async throws {
    let hasher = StalledReads()
    defer { hasher.open() }
    let names = ["1.jpg", "2.jpg"]
    let library = try await makeInbox(names, hasher: hasher)
    for name in names { try library.label("Library/Inbox/" + name) }
    let check = Task {
        var rescan = ScheduledRescan()
        await #expect(throws: CancellationError.self) {
            try await library.indexer.rescanScheduledFolders(&rescan)
        }
        return rescan
    }
    try await hasher.waitForBlocked(1)
    hasher.release(1, throwing: ContentHashingError.permissionDenied)
    try await hasher.waitForRead(2)
    check.cancel()
    var rescan = await check.value

    hasher.open()
    try await library.indexer.rescanScheduledFolders(&rescan)
    #expect(hasher.readPaths.filter { $0.hasSuffix("/1.jpg") }.count == 1)
    #expect(try library.hashedNames() == ["2.jpg", "known.jpg"])
}
