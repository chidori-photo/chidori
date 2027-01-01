// Covers "Slow folders are tried once more" in features/indexing/slow-folders.feature.
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// A NAS on which a test decides how each listing of a folder ends. Without an answer left,
/// it lists the folder.
private final class SlowNAS: FileSystem, @unchecked Sendable {
    enum Answer: Equatable, CaseIterable {
        case lists
        /// The time limit passes, but the NAS answers otherwise.
        case tooSlow
        case denied
        /// The time limit passes, because the NAS is gone.
        case outage
        /// The user pauses meanwhile, or quits.
        case paused
    }

    let files = TestFileSystem()
    private let connection: FakeVolumeConnection
    private let lock = NSLock()
    private var answers: [String: [Answer]] = [:]
    private var listed: [String] = []
    private var beforeAnswer: (@Sendable (String) -> Answer?)?

    init(connection: FakeVolumeConnection) {
        self.connection = connection
    }

    /// Every folder that was listed, by its path in the root folder. That one is "".
    var listings: [String] { lock.withLock { listed } }

    func answer(_ answers: Answer..., for path: String) {
        lock.withLock { self.answers[path] = answers }
    }

    /// Runs before each answer. What it returns comes before the answers for that folder.
    func setBeforeAnswer(_ action: @escaping @Sendable (String) -> Answer?) {
        lock.withLock { beforeAnswer = action }
    }

    /// Adds folders with one photo each, and those above them.
    func addFolders(_ paths: [String]) {
        for path in [""] + paths {
            let inside = paths.filter { $0.split(separator: "/").dropLast().joined(separator: "/") == path }
            files.set(
                absolute(path.isEmpty ? "Library" : "Library/" + path),
                [file("photo.jpg")] + inside.map { directory(String($0.split(separator: "/").last ?? "")) })
        }
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        let folder = String(path.dropFirst(absolute("Library").count).drop { $0 == "/" })
        let chosen = lock.withLock { beforeAnswer }?(folder)
        let answer = lock.withLock {
            listed.append(folder)
            guard chosen == nil, let next = answers[folder]?.first else {
                return chosen ?? .lists
            }
            answers[folder]?.removeFirst()
            return next
        }
        switch answer {
        case .lists: return try files.listDirectory(atPath: path)
        case .tooSlow: throw FileSystemError.timedOut
        case .denied: throw FileSystemError.permissionDenied
        case .paused: throw CancellationError()
        case .outage:
            connection.setResult(.failed)
            throw FileSystemError.timedOut
        }
    }

    func entryKind(atPath path: String) throws -> FileEntryKind? { try files.entryKind(atPath: path) }
    func entry(atPath path: String) throws -> FileEntry? { try files.entry(atPath: path) }
    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        try entry(atPath: path)
    }
    func folderModificationTime(atPath path: String) throws -> Int64? { nil }
}

struct SlowFolderTests {
    private let catalog: TestCatalog
    private let connection = FakeVolumeConnection(mountResolver: FakeMountResolver(path: testMountPath))
    private let nas: SlowNAS
    private let slowFolders = EphemeralSlowFolderStore()
    private let indexer: CatalogIndexer

    init() throws {
        catalog = try makeCatalog()
        nas = SlowNAS(connection: connection)
        indexer = makeIndexer(
            catalog: catalog, fileSystem: nas, decoder: FakeDecoder(), connection: connection,
            slowFolderStore: slowFolders)
    }

    private typealias App = (catalog: TestCatalog, indexer: CatalogIndexer)

    /// chidori after quitting, with what the catalog and the settings remember.
    private func reopened(_ catalog: TestCatalog) throws -> App {
        let catalog = try catalog.reopened()
        return (catalog, makeIndexer(
            catalog: catalog, fileSystem: nas, decoder: FakeDecoder(), connection: connection,
            slowFolderStore: slowFolders))
    }

    private func folder(_ name: String, in catalog: TestCatalog? = nil) throws -> Folder {
        try #require(try (catalog ?? self.catalog).database.folders().first { $0.displayName == name })
    }

    private func failures(in catalog: TestCatalog? = nil) throws -> [String: FolderFailure] {
        try Dictionary(uniqueKeysWithValues: (catalog ?? self.catalog).database.failedFolders().map {
            ($0.displayName, try #require($0.failure))
        })
    }

    private func isAllIndexed(_ catalog: TestCatalog? = nil) throws -> Bool {
        try (catalog ?? self.catalog).database.folders().allSatisfy { $0.indexState == .indexed }
    }

    // MARK: - The second try

    @Test func aFolderThatAnswersTheSecondTimeIsNeverAProblem() async throws {
        nas.addFolders(["A", "Slow", "Slow/Inner", "Z"])
        nas.answer(.tooSlow, for: "Slow")
        let failedMeanwhile = Failures()
        nas.setBeforeAnswer { [catalog] _ in
            failedMeanwhile.add((try? catalog.database.failedFolders().count) ?? 1)
            return nil
        }
        _ = try queueEverything(catalog)

        let report = try #require(try await indexer.runNextJob())

        #expect(nas.listings == ["", "A", "Slow", "Z", "Slow", "Slow/Inner"])
        #expect(failedMeanwhile.count == 0)
        #expect(report.processedFolderCount == 5)
        #expect(report.indexed?.hasUnreadable == false)
        #expect(report.indexed?.photoAndVideoCount == 5)
        #expect(try isAllIndexed())
        #expect(try catalog.database.activeIndexJob() == nil)
    }

    @Test func aFolderThatTakesTooLongAgainIsAProblemOnce() async throws {
        nas.addFolders(["A", "Slow", "Slow/Inner", "Z"])
        nas.answer(.tooSlow, .tooSlow, for: "Slow")
        _ = try queueEverything(catalog)

        let report = try #require(try await indexer.runNextJob())

        #expect(nas.listings == ["", "A", "Slow", "Z", "Slow"])
        #expect(try failures() == ["Slow": .timedOut])
        #expect(try folder("Slow").indexState == .notIndexed)
        #expect(report.indexed?.hasUnreadable == true)
        #expect(try catalog.database.activeIndexJob() == nil)
        #expect(try await indexer.runNextJob() == nil)
    }

    /// Otherwise one that only answered slowly would bring back what the user dismissed.
    @Test(arguments: [1, 2])
    func aSlowFolderHasATimeOnlyOnceItFailed(slowAnswers: Int) async throws {
        nas.addFolders(["Slow", "Z"])
        if slowAnswers == 1 { nas.answer(.tooSlow, for: "Slow") } else { nas.answer(.tooSlow, .tooSlow, for: "Slow") }
        let clock = FakeClock()
        let indexer = makeIndexer(
            catalog: catalog, fileSystem: nas, decoder: FakeDecoder(), connection: connection, clock: clock,
            slowFolderStore: slowFolders)
        let timesMeanwhile = Failures()
        nas.setBeforeAnswer { _ in
            timesMeanwhile.add(indexer.failureTimes.count)
            clock.advance(by: 100)
            return nil
        }
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()

        #expect(nas.listings == ["", "Slow", "Z", "Slow"])
        #expect(timesMeanwhile.count == 0, "not after the first try")
        #expect(indexer.failureTimes == (slowAnswers == 1 ? [:] : [try folder("Slow").id: 5_400]))
    }

    @Test(arguments: [(FileSystemError.permissionDenied, FolderFailure.permissionDenied), (.ioFailure(5), .unreadable)])
    func aFolderWithAnotherReasonIsNotTriedAgain(error: FileSystemError, failure: FolderFailure) async throws {
        nas.addFolders(["Bad", "Z"])
        nas.files.fail(absolute("Library/Bad"), error)
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        #expect(nas.listings == ["", "Bad", "Z"])
        #expect(try failures() == ["Bad": failure])
    }

    /// Whatever ends the second try is the reason.
    @Test func theSecondTryCanFailForAnotherReason() async throws {
        nas.addFolders(["Slow", "Z"])
        nas.answer(.tooSlow, .denied, for: "Slow")
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        #expect(nas.listings == ["", "Slow", "Z", "Slow"])
        #expect(try failures() == ["Slow": .permissionDenied])
    }

    /// Also one that only turns up in the second try of another. Each comes after all that
    /// answered.
    @Test func slowFoldersAreTriedAgainOneAfterTheOther() async throws {
        nas.addFolders(["B", "B/Inner", "B/Other", "C", "D"])
        nas.answer(.tooSlow, for: "B")
        nas.answer(.tooSlow, for: "B/Inner")
        nas.answer(.tooSlow, for: "C")
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        #expect(nas.listings == ["", "B", "C", "D", "B", "B/Inner", "B/Other", "C", "B/Inner"])
        #expect(try isAllIndexed())
    }

    /// Folders inside it can be known, because it was expanded or indexed before.
    @Test func nothingInsideASlowFolderIsReadBeforeIt() async throws {
        nas.addFolders(["Slow", "Slow/Known", "Slow/Known/Deep", "Z"])
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        let before = nas.listings.count
        nas.answer(.tooSlow, for: "Slow")
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        #expect(nas.listings.dropFirst(before)
            == ["", "Slow", "Z", "Slow", "Slow/Known", "Slow/Known/Deep"])
        #expect(try isAllIndexed())
    }

    @Test func aNewJobTriesTwiceAgain() async throws {
        nas.addFolders(["Slow"])
        nas.answer(.tooSlow, .tooSlow, .tooSlow, for: "Slow")
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        #expect(try failures() == ["Slow": .timedOut])

        _ = try ChooseIndexScope(store: catalog.database, writer: catalog.database).executeFailed()
        _ = try await indexer.runNextJob()
        #expect(nas.listings == ["", "Slow", "Slow", "Slow", "Slow"])
        #expect(try isAllIndexed())
    }

    /// Another catalog can have had a job with the same number.
    @Test func whatIsLeftOfAnotherCatalogDoesNotCountForANewJob() async throws {
        nas.addFolders(["Slow", "Z"])
        nas.answer(.tooSlow, for: "Slow")
        let slow = try catalog.database.upsertFolder(
            volumeID: catalog.root.volumeID, parentID: catalog.root.id,
            path: try RelativePath("Library/Slow"), foundBy: .other)
        let job = try queueEverything(catalog)
        slowFolders.save(SlowFolders(jobID: job.id, folderIDs: [slow.id]))
        _ = try await indexer.runNextJob()
        #expect(nas.listings == ["", "Slow", "Z", "Slow"])
        #expect(try isAllIndexed())
    }

    /// A restored catalog can have a paused job, and the settings know a later one.
    @Test func theSlowFoldersOfAnotherJobDoNotCount() async throws {
        nas.addFolders(["Slow", "Z"])
        nas.answer(.paused, .tooSlow, for: "Slow")
        let job = try queueEverything(catalog)
        await #expect(throws: CancellationError.self) { try await indexer.runNextJob() }
        slowFolders.save(SlowFolders(jobID: job.id + 1, folderIDs: [try folder("Slow").id]))
        _ = try await indexer.runNextJob()
        #expect(nas.listings == ["", "Slow", "Slow", "Z", "Slow"])
        #expect(try isAllIndexed())
    }

    // MARK: - What the user has

    /// Neither try says anything about what is in the folder.
    @Test(arguments: [1, 2])
    func aSlowFolderKeepsItsPhotosAndLabels(slowAnswers: Int) async throws {
        nas.addFolders(["Slow", "Slow/Inner", "Z"])
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        let items = try catalog.database.mediaItems(inFolder: folder("Slow").id)
        let labeled = try catalog.database.setMediaItemColorLabels(items, label: .red).items

        if slowAnswers == 1 { nas.answer(.tooSlow, for: "Slow") } else { nas.answer(.tooSlow, .tooSlow, for: "Slow") }
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()

        #expect(nas.listings.count { $0 == "Slow" } == 3)
        #expect(try catalog.database.mediaItems(inFolder: folder("Slow").id) == labeled)
        #expect(try catalog.database.folders().allSatisfy { !$0.isMissing })
        #expect(try folder("Slow").indexState == (slowAnswers == 1 ? .indexed : .stale))
    }

    @Test func theJobSaysThatSomethingIsLeft() async throws {
        nas.addFolders(["Slow", "Z"])
        nas.answer(.tooSlow, for: "Slow")
        let seen = Seen()
        nas.setBeforeAnswer { [catalog] path in
            seen.add(path, catalog)
            return nil
        }
        _ = try queueEverything(catalog)
        seen.indexer = indexer
        _ = try await indexer.runNextJob()

        #expect(seen.paths == ["", "Slow", "Z", "Slow"])
        // Slow isn't done while Z is read, nor while it is tried again.
        #expect(seen.progress.map(\.finishedFolderCount) == [0, 1, 1, 2])
        #expect(seen.progress.map(\.foundFolderCount) == [1, 3, 3, 3])
        #expect(seen.progress.map(\.finishedShare) == [0, 0, 0, 0.5])
        let slow = try folder("Slow").id
        #expect(seen.progress.map { $0.readingFolderIDs.contains(slow) } == [false, true, false, true])
        // While Z is read, it waits like any other folder that wasn't read yet.
        #expect(seen.slowMarks[2] == .waiting(.nothing))
    }

    // MARK: - Many in a row

    @Test func fiveSlowFoldersInARowPauseTheJobInBothTries() async throws {
        let slow = (1...5).map { "S\($0)" }
        nas.addFolders(slow + ["Z"])
        for name in slow { nas.answer(.tooSlow, .tooSlow, for: name) }
        let job = try queueEverything(catalog)

        await #expect(throws: IndexingError.tooManyFolderFailures) { try await indexer.runNextJob() }
        #expect(nas.listings == [""] + slow)
        #expect(try failures().isEmpty)

        await #expect(throws: IndexingError.tooManyFolderFailures) { try await indexer.runNextJob() }
        #expect(nas.listings == [""] + slow + ["Z"] + slow)
        #expect(try failures().count == 5)

        #expect(try await indexer.runNextJob()?.jobID == job.id)
        #expect(nas.listings.count == 12)
        #expect(try folder("Z").indexState == .indexed)
    }

    /// Four are too few to pause a job, also if each fails twice.
    @Test func aFolderCountsOnceInARow() async throws {
        let slow = (1...4).map { "S\($0)" }
        nas.addFolders(slow)
        for name in slow { nas.answer(.tooSlow, .tooSlow, for: name) }
        _ = try queueEverything(catalog)
        _ = try #require(try await indexer.runNextJob())
        #expect(nas.listings == [""] + slow + slow)
        #expect(try failures().count == 4)
    }

    // MARK: - Interruptions

    enum Interruption: CaseIterable, Sendable {
        case pause, quit, outage
    }

    /// `S` is interrupted in its second try, and `T` waits for its own.
    @Test(arguments: Interruption.allCases)
    func anInterruptedSecondTryIsMadeUpFor(by interruption: Interruption) async throws {
        nas.addFolders(["A", "S", "T"])
        nas.answer(.tooSlow, interruption == .outage ? .outage : .paused, .tooSlow, for: "S")
        nas.answer(.tooSlow, for: "T")
        let job = try queueEverything(catalog)

        await #expect(throws: (any Error).self) { try await indexer.runNextJob() }
        #expect(nas.listings == ["", "A", "S", "T", "S"])
        #expect(try failures().isEmpty)
        #expect(try catalog.database.activeIndexJob()?.status == .interrupted)

        connection.setResult(.succeeded)
        let app: App = interruption == .quit ? try reopened(catalog) : (catalog, indexer)
        #expect(try await app.indexer.runNextJob()?.jobID == job.id)
        #expect(nas.listings == ["", "A", "S", "T", "S", "S", "T"])
        #expect(try failures(in: app.catalog) == ["S": .timedOut])
        #expect(try folder("T", in: app.catalog).indexState == .indexed)
    }

    /// The slow folder isn't the first one to be read again. It waits for the end.
    @Test(arguments: [Interruption.pause, .quit])
    func aSlowFolderIsRememberedUntilItsSecondTry(over interruption: Interruption) async throws {
        nas.addFolders(["S", "T", "U"])
        nas.answer(.tooSlow, .tooSlow, for: "S")
        nas.answer(.paused, for: "T")
        _ = try queueEverything(catalog)
        await #expect(throws: CancellationError.self) { try await indexer.runNextJob() }
        #expect(try failures().isEmpty)

        let app: App = interruption == .quit ? try reopened(catalog) : (catalog, indexer)
        _ = try #require(try await app.indexer.runNextJob())
        #expect(nas.listings == ["", "S", "T", "T", "U", "S"])
        #expect(try failures(in: app.catalog) == ["S": .timedOut])
    }

    /// chidori crashed, so nothing interrupted the job.
    @Test func aCrashChangesNothing() async throws {
        nas.addFolders(["S", "T"])
        nas.answer(.tooSlow, .tooSlow, for: "S")
        nas.answer(.paused, for: "T")
        _ = try queueEverything(catalog)
        catalog.writer.setInterruptFailure(true)
        await #expect(throws: IndexingError.interruptionFailed) { try await indexer.runNextJob() }
        #expect(try catalog.database.activeIndexJob()?.status == .running)

        let app = try reopened(catalog)
        _ = try #require(try await app.indexer.runNextJob())
        #expect(nas.listings == ["", "S", "T", "T", "S"])
        #expect(try failures(in: app.catalog) == ["S": .timedOut])
    }

    /// An outage says nothing about the folder, so it isn't its first try.
    @Test func anOutageDoesNotLookLikeASlowFolder() async throws {
        nas.addFolders(["A", "S", "Z"])
        nas.answer(.outage, .tooSlow, for: "S")
        _ = try queueEverything(catalog)
        let failed = try await #require(throws: IndexingError.self) { try await indexer.runNextJob() }
        #expect(failed == .volumeDisconnected(folderID: try folder("S").id))
        #expect(slowFolders.load() == nil)

        connection.setResult(.succeeded)
        _ = try await indexer.runNextJob()
        #expect(nas.listings == ["", "A", "S", "S", "Z", "S"])
        #expect(try isAllIndexed())
    }

    @Test func abandoningTheJobLeavesNoProblem() async throws {
        nas.addFolders(["A", "S"])
        nas.answer(.tooSlow, .paused, .tooSlow, for: "S")
        _ = try queueEverything(catalog)
        await #expect(throws: CancellationError.self) { try await indexer.runNextJob() }
        #expect(try await indexer.abandonJob())
        #expect(try failures().isEmpty)
        #expect(try folder("S").indexState == .notIndexed)
        #expect(try folder("A").indexState == .indexed)

        _ = try queueFolders(catalog, [folder("S").id])
        _ = try await indexer.runNextJob()
        #expect(nas.listings == ["", "A", "S", "S", "S", "S"])
        #expect(try isAllIndexed())
    }

    // MARK: - Anything in any order

    /// Lets the NAS answer at random, and interrupts the job at random. After every step, it
    /// compares the catalog with a model that knows only the rules.
    @Test(arguments: 0..<150)
    func randomAnswersAndInterruptions(seed: UInt64) async throws {
        var random = SplitMix64(seed: seed)
        var paths = ["A", "B", "C", "D", "E", "F"]
        for path in ["A/1", "A/1/x", "A/2", "B/1"]
        where paths.contains(String(path.dropLast(2))) && Bool.random(using: &random) {
            paths.append(path)
        }
        nas.addFolders(paths)
        var catalog = catalog
        var indexer = indexer
        if Bool.random(using: &random) {
            // Then the folders are known, and their photos have labels.
            _ = try queueEverything(catalog)
            _ = try await indexer.runNextJob()
            for folder in try catalog.database.folders() {
                _ = try catalog.database.setMediaItemColorLabels(
                    catalog.database.mediaItems(inFolder: folder.id), label: .red)
            }
        }
        let labeled = try Self.presentLabeledItems(in: catalog)
        let model = Model(
            random: random, folders: paths, known: Set(try catalog.database.folders().map(Self.name)))
        nas.setBeforeAnswer { model.answer(for: $0) }
        let job = try queueEverything(catalog)

        for _ in 0..<200 {
            model.begin()
            let end: Model.End
            do {
                let report = try await indexer.runNextJob()
                #expect(report?.jobID == job.id)
                end = .completed
            } catch IndexingError.tooManyFolderFailures {
                end = .tooManyFailures
            } catch IndexingError.volumeDisconnected {
                end = .outage
            } catch is CancellationError {
                end = .paused
            }
            #expect(model.expectedEnd == end)
            let folders = try catalog.database.folders()
            let failed = Dictionary(uniqueKeysWithValues: folders.compactMap { folder in
                folder.failure.map { (Self.name(folder), $0) }
            })
            #expect(failed == model.failed)
            #expect(folders.allSatisfy { !$0.isMissing })
            #expect(Set(folders.filter { $0.indexState == .indexed }.map(Self.name)).isSuperset(of: model.done))
            #expect(try Self.presentLabeledItems(in: catalog) == labeled)
            connection.setResult(.succeeded)
            if end == .completed {
                #expect(model.waiting.isEmpty)
                #expect(try catalog.database.activeIndexJob() == nil)
                break
            }
            if model.quits() {
                (catalog, indexer) = try reopened(catalog)
            }
        }
        #expect(try catalog.database.activeIndexJob() == nil)
        #expect(model.problems == [])
    }

    private static func name(_ folder: Folder) -> String {
        String(folder.path.displayPath.dropFirst("Library".count).drop { $0 == "/" })
    }

    private static func presentLabeledItems(in catalog: TestCatalog) throws -> Set<Int64> {
        Set(try catalog.database.folders().flatMap { try catalog.database.mediaItems(inFolder: $0.id) }
            .filter { $0.colorLabel == .red && !$0.isMissing }.map(\.id))
    }
}

/// What has to be true of a job, whatever order it reads folders in: how often it may try
/// each folder, when, and what is a problem then.
private final class Model: @unchecked Sendable {
    enum End { case completed, tooManyFailures, outage, paused }

    private let lock = NSLock()
    private var random: SplitMix64
    private let folders: [String]
    /// Folders the job has to read, as far as it knows.
    private var left: Set<String>
    private var inARow: Set<String> = []
    private(set) var done: Set<String> = []
    private(set) var waiting: Set<String> = []
    private(set) var failed: [String: FolderFailure] = [:]
    private(set) var expectedEnd = End.completed
    /// What the job did against the rules.
    private(set) var problems: [String] = []

    init(random: SplitMix64, folders: [String], known: Set<String>) {
        self.random = random
        self.folders = folders
        left = known
    }

    /// The job starts or goes on.
    func begin() {
        lock.withLock {
            expectedEnd = .completed
            inARow = []
        }
    }

    func quits() -> Bool { lock.withLock { Bool.random(using: &random) } }

    private func isInside(_ path: String, _ folders: some Sequence<String>) -> Bool {
        folders.contains { path.hasPrefix($0 + "/") }
    }

    func answer(for path: String) -> SlowNAS.Answer {
        lock.withLock {
            if expectedEnd != .completed { problems.append("\(path) after the end") }
            if done.contains(path) || failed[path] != nil { problems.append("\(path) once too often") }
            if isInside(path, waiting) || isInside(path, failed.keys) {
                problems.append("\(path) before the folder it is in")
            }
            if waiting.contains(path) {
                let first = left.filter { !waiting.contains($0) && !isInside($0, waiting) }
                if !first.isEmpty { problems.append("\(path) before \(first.sorted())") }
            }
            // The root folder is the volume's problem, not a slow folder.
            let answer: SlowNAS.Answer = switch Int.random(in: 0..<20, using: &random) {
            case 0..<8: .lists
            case 8..<16: path.isEmpty ? .lists : .tooSlow
            case 16: path.isEmpty ? .lists : .denied
            case 17: .outage
            default: .paused
            }
            switch answer {
            case .lists:
                left.remove(path)
                waiting.remove(path)
                done.insert(path)
                inARow = []
                left.formUnion(folders.filter { folder in
                    folder.hasPrefix(path.isEmpty ? "" : path + "/") && !done.contains(folder)
                        && !folder.dropFirst(path.isEmpty ? 0 : path.count + 1).contains("/")
                })
            case .tooSlow where !waiting.contains(path):
                waiting.insert(path)
                left.insert(path)
                inARow.insert(path)
            case .tooSlow, .denied:
                waiting.remove(path)
                failed[path] = answer == .denied ? .permissionDenied : .timedOut
                left = left.filter { $0 != path && !$0.hasPrefix(path + "/") }
                inARow.insert(path)
            case .outage: expectedEnd = .outage
            case .paused: expectedEnd = .paused
            }
            if inARow.count == IndexJobWork.maxFailuresInARow { expectedEnd = .tooManyFailures }
            return answer
        }
    }
}

/// The largest number of failed folders that was seen.
private final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var most = 0
    var count: Int { lock.withLock { most } }
    func add(_ count: Int) { lock.withLock { most = max(most, count) } }
}

/// What the window can show each time a folder is listed.
private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var source: CatalogIndexer?
    private(set) var paths: [String] = []
    private(set) var progress: [IndexProgress] = []
    private(set) var slowMarks: [FolderMark?] = []

    var indexer: CatalogIndexer? {
        get { lock.withLock { source } }
        set { lock.withLock { source = newValue } }
    }

    func add(_ path: String, _ catalog: TestCatalog) {
        guard let current = indexer?.progress, let folders = try? catalog.database.folders() else { return }
        let slow = folders.first { $0.displayName == "Slow" }
        let mark = slow.map { FolderTreeMarks(parentFirst: folders).mark(for: $0) }
        lock.withLock {
            paths.append(path)
            progress.append(current)
            slowMarks.append(mark)
        }
    }
}
