// Covers index jobs, checks and fingerprints that make way for what the user waits for in
// features/indexing/making-way.feature.
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

enum BackgroundWork: CaseIterable, Sendable {
    case indexJob, scheduledCheck, openedFolder, fingerprints
}

@Suite(.timeLimit(.minutes(1)))
struct MakingWayIndexingTests {
    private let longestDelay = ManualTimeLimit()
    private let timeLimit = ManualTimeLimit()
    private let userWaits: UserWaits
    private let reader: NASReader

    init() {
        userWaits = UserWaits { [longestDelay] in longestDelay.schedule($0) }
        // One at a time, so that the test knows when none is running.
        reader = NASReader(maxReads: 1, maxThreads: 4, makesWayFor: userWaits) { [timeLimit] in
            timeLimit.schedule($0)
        }
    }

    /// An indexed library that changed since: a photo is gone, one is damaged, one is new, and
    /// one moved after it got a label.
    private func makeChangedLibrary() async throws -> MoveLibrary {
        let library = try MoveLibrary(reader: reader)
        library.nas.addFolders("Library/A", "Library/B")
        for (name, content) in [("gone", "b"), ("moved", "c"), ("still", "e")] as [(String, Character)] {
            library.nas.addPhoto("Library/A/\(name).jpg", content)
        }
        // Enough that a connection check doesn't happen to find only files that are gone by now.
        for number in 1...20 { library.nas.addFile("Library/Other/\(number).jpg", modified: Int64(number) * 5_000) }
        try await library.indexEverything()
        try await library.rescanAll()
        try await library.labelAndRead("Library/A/moved.jpg")
        library.nas.remove("Library/A/gone.jpg")
        library.nas.move("Library/A/moved.jpg", to: "Library/B/moved.jpg")
        library.nas.addPhoto("Library/B/new.jpg", "f")
        library.nas.addPhoto("Library/B/damaged.jpg", "d")
        library.nas.setUnreadable("Library/B/damaged.jpg")
        return library
    }

    private func start(_ work: BackgroundWork, in library: MoveLibrary) async throws -> Task<Void, any Error> {
        switch work {
        case .indexJob:
            return Task { try await library.indexEverything() }
        case .scheduledCheck:
            return Task { try await library.rescanAll() }
        case .openedFolder:
            return Task { _ = try await library.rescan("Library/B", policy: .folderOpen) }
        case .fingerprints:
            try library.label("Library/Other/known.jpg")
            let id = try library.item("Library/Other/known.jpg").id
            try await library.catalog.database.write { db in
                try db.execute(sql: "UPDATE media_items SET quick_hash = NULL WHERE id = ?", arguments: [id])
            }
            return Task {
                await library.indexer.readFingerprints(ofItems: [id])
                await library.indexer.waitForFingerprints()
            }
        }
    }

    /// What a finished check says about every photo.
    private func summary(of library: MoveLibrary) throws -> [String] {
        try library.allItems().map {
            "\($0.path.displayPath) \($0.kind) \($0.isMissing) \($0.colorLabel != nil) \($0.contentFingerprint != nil)"
        }.sorted() + library.catalog.database.folders().map {
            "\($0.path.displayPath) \($0.indexState) \($0.isMissing) \($0.failure == nil)"
        }.sorted()
    }

    @Test(arguments: BackgroundWork.allCases)
    func workMakesWayAndGoesOnAfterwards(work: BackgroundWork) async throws {
        let library = try await makeChangedLibrary()
        let whileWaiting = Mutex(0)
        let note: @Sendable (String) -> Void = { [userWaits] _ in
            if userWaits.isWaiting { whileWaiting.withLock { $0 += 1 } }
        }
        library.nas.setAfterListing(note)
        library.nas.setBeforeLookup(note)
        library.nas.setBeforeMetadata(note)
        library.nas.setBeforeHash(note)
        let wait = userWaits.makeWait()
        wait.set(isWaiting: true)
        let task = try await start(work, in: library)
        try await waitUntil { longestDelay.waitingCount == 1 }
        // However long that takes, it isn't an outage.
        for _ in 1...3 { timeLimit.pass() }
        #expect(reader.waitingCount == 1)
        wait.set(isWaiting: false)
        try await task.value
        #expect(whileWaiting.withLock { $0 } == 0)
        #expect(longestDelay.waitingCount == 1, "nothing else had to make way")
    }

    /// The connection checks, and the lookups of what may be gone, make way too. None of that may
    /// look like an outage or a missing photo.
    @Test(arguments: BackgroundWork.allCases)
    func workEndsWithTheSameResultAlthoughSomethingIsAlwaysAwaited(work: BackgroundWork) async throws {
        let undisturbed = try await makeChangedLibrary()
        try await start(work, in: undisturbed).value

        let library = try await makeChangedLibrary()
        let wait = userWaits.makeWait()
        wait.set(isWaiting: true)
        let task = try await start(work, in: library)
        let hasEnded = Mutex(false)
        let end = Task {
            defer { hasEnded.withLock { $0 = true } }
            try await task.value
        }
        while !hasEnded.withLock({ $0 }) {
            // Then only this test can let it start.
            if reader.runningCount == 0, reader.waitingCount == 1 {
                timeLimit.pass()
                longestDelay.pass()
            }
            await Task.yield()
        }
        try await end.value
        #expect(userWaits.isWaiting)
        #expect(try summary(of: library) == summary(of: undisturbed))
        if work == .scheduledCheck {
            #expect(try library.missingPaths() == ["Library/A/gone.jpg"])
            #expect(try library.labels("Library/B/moved.jpg") == [.red])
        }
        wait.set(isWaiting: false)
    }
}
