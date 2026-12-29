// Covers that photos that can be copies are read before the rest in features/app/scheduled-rescans.feature.
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence
@testable import ChidoriServices

/// With a limit of 1, each photo takes a check of its own, and each one has to find its place anew.
@Test(.timeLimit(.minutes(1)), arguments: [50_000, 1])
func photosThatCanBeCopiesAreReadAfterThoseThatLabelsNeedAndBeforeTheRest(hashingLimit: Int) async throws {
    let library = try await CheckedLibrary()
    let checks = library.open(hashingLimit: hashingLimit)
    try await library.runAllDueChecks(checks)
    let nas = library.nas
    nas.addFile("Library/New/1-alone.jpg", size: 500)
    nas.addFile("Library/New/2-copy.jpg", size: 900)
    nas.addFile("Library/New/3-labeled.jpg", size: 700)
    // It may be `a.jpg`, which is gone.
    nas.addFile("Library/New/4-moved.jpg", modified: 9_000)
    // These two have only their size in common.
    nas.addFile("Library/New/5-wide.jpg", size: 800)
    nas.addFile("Library/New/8-narrow.jpg", size: 800)
    nas.setWidth(10, of: "Library/New/8-narrow.jpg")
    nas.addFile("Library/New/6-copy.jpg", size: 900)
    nas.addFile("Library/New/7-copy.jpg", size: 900)
    try await library.index("New", [])
    nas.remove("Library/A/a.jpg")
    _ = try await library.indexer.rescanFolder(library.folder("A").id, policy: .folderOpen)
    let labeled = try library.catalog.database.mediaItems(inFolder: library.folder("New").id)
        .filter { $0.displayName == "3-labeled.jpg" }
    _ = try library.catalog.database.setMediaItemColorLabels(labeled, label: .red)

    #expect(try await library.runAllDueChecks(checks) == [
        "3-labeled.jpg", "4-moved.jpg",
        "2-copy.jpg", "6-copy.jpg", "7-copy.jpg",
        "1-alone.jpg", "5-wide.jpg", "8-narrow.jpg",
    ])
}

/// The one with a fingerprint was compared already, so nothing else waits for the new one.
@Test(.timeLimit(.minutes(1)))
func aPhotoThatCanBeACopyOfOneWithAFingerprintIsReadFirst() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runAllDueChecks(checks)
    library.nas.addFile("Library/New/1-alone.jpg", size: 500)
    library.nas.addFile("Library/New/2-copy.jpg", modified: 9_000)
    try await library.index("New", [])
    #expect(try await library.runDueCheck(checks)?.hashed == ["2-copy.jpg", "1-alone.jpg"])
}

extension CheckedLibrary {
    /// Adds photos to folder `A` that have a fingerprint, so nothing reads them. Their dimensions
    /// are others than those of the photos on the NAS.
    fileprivate func addPhotosWithFingerprints(ofSize size: Int64, count: Int) throws {
        let folderID = try folder("A").id
        try catalog.database.write { db in
            try db.execute(sql: """
                WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(count))
                INSERT INTO media_items (folder_id, kind, display_name, canonical_name, width, height, file_size,
                    modified_at, date_added, quick_hash)
                SELECT \(folderID), 'photo', 'raw' || \(size) || '-' || n || '.jpg',
                    'raw' || \(size) || '-' || n || '.jpg', 10, 10, \(size), 1000, 1, randomblob(32)
                FROM numbers
                """)
        }
    }

    /// Runs the check, or what is left of it, until it ends or `store` cancels it in a step of the
    /// search. Returns whether it got to its end.
    fileprivate func runPart(of rescan: inout ScheduledRescan) async throws -> Bool {
        let part = Task { [rescan, indexer] in
            var rescan = rescan
            do {
                try await indexer.rescanScheduledFolders(&rescan)
                return (rescan, true)
            } catch is CancellationError {
                return (rescan, false)
            }
        }
        let isAtEnd: Bool
        (rescan, isAtEnd) = try await part.value
        return isAtEnd
    }

    /// Makes each part of the check give way after one step of the search.
    fileprivate func cancelInEachStep() {
        store.setBeforeSharedSizesStep { withUnsafeCurrentTask { $0?.cancel() } }
    }
}

/// A library with two photos that can be copies. The search has to take more than one step from one
/// to the other, because so many photos with other dimensions have their size.
private func makeLibraryWithManyPhotosOfOneSize() async throws -> CheckedLibrary {
    let library = try await CheckedLibrary()
    try await library.runAllDueChecks(library.open())
    library.nas.addFile("Library/New/1-alone.jpg", size: 500)
    library.nas.addFile("Library/New/2-copy.jpg", size: 900)
    try await library.index("New", [])
    try library.addPhotosWithFingerprints(ofSize: 900, count: CatalogIndexer.sharedSizesStepSize + 1)
    library.nas.addFile("Library/Newer/3-copy.jpg", size: 900)
    try await library.index("Newer", [])
    _ = library.files.takeNames()
    return library
}

@Test(.timeLimit(.minutes(1)))
func photosThatCanBeCopiesAreFoundHoweverManyHaveTheirSize() async throws {
    let library = try await makeLibraryWithManyPhotosOfOneSize()
    var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
    try await library.indexer.rescanScheduledFolders(&rescan)
    #expect(library.files.takeNames() == ["2-copy.jpg", "3-copy.jpg", "1-alone.jpg"])
}

/// Otherwise nobody could open a folder or stop the check meanwhile.
@Test(.timeLimit(.minutes(1)))
func theSearchForPhotosThatCanBeCopiesMakesWayAfterEachStep() async throws {
    let library = try await makeLibraryWithManyPhotosOfOneSize()
    let steps = ReadLog()
    library.store.setBeforeSharedSizesStep {
        steps.add("step")
        withUnsafeCurrentTask { $0?.cancel() }
    }
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
        try await library.indexer.rescanScheduledFolders(&rescan)
    }
    await #expect(throws: CancellationError.self) { try await check.value }
    #expect(steps.paths.count == 1)
    #expect(library.files.takeNames().isEmpty)
}

/// Whatever the search would still find has to wait for the next check.
@Test(.timeLimit(.minutes(1)))
func theSearchForPhotosThatCanBeCopiesEndsAtTheHashingLimit() async throws {
    let library = try await makeLibraryWithManyPhotosOfOneSize()
    // The first step finds it, because `1-alone.jpg` is smaller than most others.
    library.nas.addFile("Library/Newest/4.jpg", size: 500)
    try await library.index("Newest", [])
    let steps = ReadLog()
    library.store.setBeforeSharedSizesStep { steps.add("step") }
    var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil, hashingLimit: 1)
    try await library.indexer.rescanScheduledFolders(&rescan)
    #expect(library.files.takeNames() == ["1-alone.jpg"])
    #expect(steps.paths.count == 1)
}

/// A library in which the search takes several steps, with less than one step for each size. The
/// two photos that can be copies come last.
private func makeLibraryWithManySizes() async throws -> CheckedLibrary {
    let library = try await CheckedLibrary()
    try await library.runAllDueChecks(library.open())
    for size: Int64 in [600, 700, 800, 900] {
        try library.addPhotosWithFingerprints(ofSize: size, count: CatalogIndexer.sharedSizesStepSize * 3 / 5)
    }
    library.nas.addFile("Library/New/1-alone.jpg", size: 500)
    library.nas.addFile("Library/New/2-copy.jpg", size: 1_000)
    library.nas.addFile("Library/New/3-copy.jpg", size: 1_000)
    try await library.index("New", [])
    _ = library.files.takeNames()
    _ = library.store.takeSharedSizesSteps()
    return library
}

/// Otherwise the search would never end while I open one folder after the other, and no other photo
/// would be read.
@Test(.timeLimit(.minutes(1)))
func theSearchForPhotosThatCanBeCopiesGoesOnWhereItGaveWay() async throws {
    let library = try await makeLibraryWithManySizes()
    var check = ScheduledRescan(readingWhatIsLeftAfter: nil)
    library.cancelInEachStep()
    // Each part begins with the size in which the one before ended, and with none before that.
    for sizes: [Int64] in [[600, 700], [700, 800], [800, 900]] {
        #expect(try await library.runPart(of: &check) == false)
        #expect(library.store.takeSharedSizesSteps() == [sizes])
    }
    #expect(library.files.takeNames().isEmpty)
    library.store.setBeforeSharedSizesStep(nil)
    #expect(try await library.runPart(of: &check))
    #expect(library.store.takeSharedSizesSteps() == [[900, 1_000]])
    #expect(library.files.takeNames() == ["2-copy.jpg", "3-copy.jpg", "1-alone.jpg"])

    // The catalog can be another one by the next check, so that looks at all sizes again.
    var next = ScheduledRescan(readingWhatIsLeftAfter: check)
    #expect(try await library.runPart(of: &next))
    #expect(library.store.takeSharedSizesSteps() == [[600, 700], [700, 800, 900], [900, 1_000]])
}

/// The first of the two is in the step before it gave way, and only the second one after that.
@Test(.timeLimit(.minutes(1)))
func photosThatCanBeCopiesAreFoundAlsoIfTheSearchGaveWayBetweenThem() async throws {
    let library = try await makeLibraryWithManyPhotosOfOneSize()
    var check = ScheduledRescan(readingWhatIsLeftAfter: nil)
    library.cancelInEachStep()
    #expect(try await library.runPart(of: &check) == false)
    library.store.setBeforeSharedSizesStep(nil)
    #expect(try await library.runPart(of: &check))
    #expect(library.files.takeNames() == ["2-copy.jpg", "3-copy.jpg", "1-alone.jpg"])
}

@Test(.timeLimit(.minutes(1)))
func openingAFolderDoesNotRepeatTheSearchForPhotosThatCanBeCopiesOnceItIsDone() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runAllDueChecks(checks)
    library.nas.addFile("Library/New/1-alone.jpg", size: 500)
    library.nas.addFile("Library/New/2-copy.jpg", size: 900)
    library.nas.addFile("Library/New/3-copy.jpg", size: 900)
    try await library.index("New", [])
    _ = library.files.takeNames()
    _ = library.store.takeSharedSizesSteps()

    // It reads the rest when I open a folder.
    library.files.hold("1-alone.jpg")
    let due = try #require(await checks.dueCheck())
    let running = Task { await checks.run(due, isAutomatic: true) }
    try await library.files.waitUntilHeld()
    let opening = OngoingWork(.openedFolder, checks)
    try await opening.waitUntilStarted()
    library.files.release()
    await opening.end()
    library.pauses.endNext()
    guard case .gotThrough = await running.value else {
        Issue.record("The check didn't go on")
        return
    }
    #expect(library.files.takeNames() == ["2-copy.jpg", "3-copy.jpg", "1-alone.jpg", "1-alone.jpg"])
    #expect(library.store.takeSharedSizesSteps() == [[900]])

    // Photos that were indexed since are found by the next check.
    library.nas.addFile("Library/Newer/4-alone.jpg", size: 501)
    library.nas.addFile("Library/Newer/5-copy.jpg", size: 900)
    try await library.index("Newer", [])
    #expect(try await library.runDueCheck(checks)?.hashed == ["5-copy.jpg", "4-alone.jpg"])
}

/// Also if it finds nothing to read. The daily check begins only once this one has ended.
@Test(.timeLimit(.minutes(1)))
func theSearchForPhotosThatCanBeCopiesEndsWhenTheDailyCheckIsDue() async throws {
    let library = try await makeLibraryWithManySizes()
    let now = library.clock.nowMilliseconds()
    library.store.setBeforeSharedSizesStep { [clock = library.clock] in clock.advance(by: 1) }
    var check = ScheduledRescan(readingWhatIsLeftAfter: nil, until: now + 2)
    #expect(try await library.runPart(of: &check))
    #expect(library.store.takeSharedSizesSteps() == [[600, 700], [700, 800, 900]])
    #expect(library.files.takeNames().isEmpty)
}
