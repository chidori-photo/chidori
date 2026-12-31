import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices

/// The names of the files that were read for a fingerprint. Some can't be read,
/// although the NAS is there. One can be held up until the test releases it.
final class HashedFiles: @unchecked Sendable {
    private let lock = NSLock()
    private let test = TestInCharge()
    private var names: [String] = []
    private var unreadable: Set<String> = []
    private var held: (name: String, gate: TestGate)?

    func setUnreadable(_ names: Set<String>) {
        lock.withLock { unreadable = names }
    }

    /// Holds up the next read of the file.
    func hold(_ name: String) {
        lock.withLock { held = (name, TestGate(test: test)) }
    }

    func release() {
        lock.withLock {
            held?.gate.open()
            held = nil
        }
    }

    func waitUntilHeld() async throws {
        try await waitUntil { self.lock.withLock { self.held.map { self.names.contains($0.name) } ?? false } }
    }

    func read(_ path: String) throws {
        let name = String(path.split(separator: "/").last ?? "")
        let (isUnreadable, gate) = lock.withLock {
            names.append(name)
            return (unreadable.contains(name), held?.name == name ? held?.gate : nil)
        }
        gate?.wait()
        if isUnreadable {
            throw ContentHashingError.permissionDenied
        }
    }

    var readNames: [String] { lock.withLock { names } }

    func takeNames() -> [String] {
        lock.withLock {
            defer { names = [] }
            return names
        }
    }
}

/// What one check did.
struct FinishedCheck: Equatable {
    /// The folders it listed, such as "New".
    var folders: [String]
    /// The files it read for a fingerprint.
    var hashed: [String]
}

/// A library with one indexed photo, `Library/A/a.jpg`, that no check has seen yet. It has
/// changed since, so the first check reads it for a fingerprint.
struct CheckedLibrary {
    static let startTime: Int64 = 1_800_000_000_000

    let nas = FakeNAS()
    let clock = FakeClock(Self.startTime)
    let files = HashedFiles()
    let pauses = CheckPauses()
    let events = CheckEvents()
    let catalog: TestCatalog
    let store: CountingStore
    let indexer: CatalogIndexer

    init() async throws {
        catalog = try makeCatalog()
        store = CountingStore(base: catalog.database)
        indexer = makeIndexer(
            catalog: catalog, fileSystem: nas, decoder: nas.decoder, connection: nas,
            contentHasher: nas, clock: clock, store: store
        )
        nas.setBeforeHash { [files] in try files.read($0) }
        try await index("A", ["a.jpg"])
        changePhoto("Library/A/a.jpg")
    }

    /// A check of all folders reads only photos that are new or changed. Indexed ones wait.
    func changePhoto(_ path: String) {
        nas.addFile(path, modified: 2_000)
    }

    /// What chidori has after it was opened, without any memory of earlier checks.
    func open(store: (any CatalogStore)? = nil, hashingLimit: Int = 50_000) -> ChangeChecks {
        ChangeChecks(
            store: store ?? self.store, indexer: indexer, clock: clock, hashingLimit: hashingLimit,
            pauseBeforeContinuing: { [pauses] in try await pauses.pause() },
            report: { [events] in await events.receive($0) }
        )
    }

    /// Adds a folder with these photos and indexes it.
    func index(_ name: String, _ photos: [String]) async throws {
        nas.addFolders("Library/" + name)
        for photo in photos {
            nas.addFile("Library/\(name)/\(photo)")
        }
        let folder = try catalog.database.upsertFolder(
            volumeID: catalog.root.volumeID, parentID: catalog.root.id,
            path: try RelativePath("Library/" + name), foundBy: .other
        )
        _ = try queueFolders(catalog, [folder.id])
        _ = try await indexer.runNextJob()
    }

    func folder(_ name: String) throws -> Folder {
        try #require(try catalog.database.folders().first { $0.displayName == name })
    }

    var savedTime: Int64? {
        get throws { try catalog.database.lastScheduledRescanAt(volumeID: catalog.root.volumeID) }
    }

    /// Runs the check that is due to its end, or returns nil if none is due.
    @discardableResult
    func runDueCheck(_ checks: ChangeChecks) async throws -> FinishedCheck? {
        guard let check = await checks.dueCheck() else {
            return nil
        }
        _ = files.takeNames()
        let listed = nas.listings.count
        #expect(await checks.run(check, isAutomatic: true) != nil)
        return FinishedCheck(folders: listedFolders(after: listed), hashed: files.takeNames())
    }

    /// Runs all checks that are due one after the other, until every photo that can be read has a
    /// fingerprint.
    ///
    /// Returns the files that they read for a fingerprint.
    @discardableResult
    func runAllDueChecks(_ checks: ChangeChecks) async throws -> [String] {
        var hashed: [String] = []
        var count = 0
        while let check = try await runDueCheck(checks) {
            hashed += check.hashed
            count += 1
            try #require(count < 20, "Checks start again and again")
        }
        return hashed
    }

    /// The names of the folders that were listed after the first `count` listings.
    func listedFolders(after count: Int) -> [String] {
        nas.listings.dropFirst(count).map { String($0.split(separator: "/").last ?? "") }
    }

    /// Starts a check of all folders, and stops it while it lists one.
    func stopACheck(_ checks: ChangeChecks) async throws {
        let gate = TestGate()
        defer {
            gate.open()
            nas.setAfterListing(nil)
        }
        nas.setAfterListing { _ in gate.wait() }
        let listed = nas.listings.count
        let check = Task { await checks.run(ScheduledRescan(), isAutomatic: false) }
        try await waitUntil { nas.listings.count > listed }
        await checks.stop(.allFolders)
        guard case .stopped = await check.value else {
            Issue.record("The check wasn't stopped")
            return
        }
    }
}

/// Stands for the pauses before a check that made way goes on, or those between two looks
/// at whether one is due. Each one lasts until the test ends it.
final class CheckPauses: @unchecked Sendable {
    private let lock = NSLock()
    private var started: [Duration] = []
    private var ended = 0

    var lengths: [Duration] { lock.withLock { started } }
    var startedCount: Int { lengths.count }

    /// Ends one more pause, also if it hasn't started yet.
    func endNext() {
        lock.withLock { ended += 1 }
    }

    func waitForPause(_ number: Int) async throws {
        try await waitUntil { self.startedCount >= number }
    }

    func pause(_ length: Duration = ChangeChecks.pauseLength) async throws {
        let number = lock.withLock {
            started.append(length)
            return started.count
        }
        while lock.withLock({ ended }) < number {
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

/// What checks said, without `statusChanged`. A test can also act on an event, which
/// the check waits for.
final class CheckEvents: @unchecked Sendable {
    enum Kind: Equatable {
        case started(isAutomatic: Bool)
        case startedFolders(isAutomatic: Bool)
        case checkedFolders(FolderCheckReport)
        case found(Set<Int64>)
        case ended(End)
        case over(End)
    }

    /// `ChangeChecks.End` without its errors, which can't be compared.
    enum End {
        case gotThrough, stopped, lostVolume, failed

        init(_ end: ChangeChecks.End) {
            self = switch end {
            case .gotThrough: .gotThrough
            case .stopped: .stopped
            case .lostVolume: .lostVolume
            case .failed: .failed
            }
        }
    }

    private let lock = NSLock()
    private var kinds: [Kind] = []
    private var action: (@Sendable (ChangeChecks.Event) async -> Void)?

    var received: [Kind] { lock.withLock { kinds } }

    func setAction(_ action: (@Sendable (ChangeChecks.Event) async -> Void)?) {
        lock.withLock { self.action = action }
    }

    func receive(_ event: ChangeChecks.Event) async {
        let kind: Kind? = switch event {
        case .started(let isAutomatic, _): .started(isAutomatic: isAutomatic)
        case .startedFolders(let isAutomatic): .startedFolders(isAutomatic: isAutomatic)
        case .checkedFolders(let report): .checkedFolders(report)
        case .statusChanged: nil
        case .found(let changes): .found(changes.itemFolderIDs)
        case .ended(let end): .ended(End(end))
        case .over(let end): .over(End(end))
        }
        let action = lock.withLock {
            if let kind {
                kinds.append(kind)
            }
            return self.action
        }
        await action?(event)
    }
}

/// Work next to which no check may run. It goes on until the test ends it.
final class OngoingWork: @unchecked Sendable {
    private let lock = NSLock()
    private var foundStatus: ChangeChecks.Status?
    private var isEnded = false
    private var task: Task<Void, Never>?

    init(_ kind: ChangeChecks.Work, _ checks: ChangeChecks) {
        task = Task {
            await checks.during(kind) {
                let status = checks.status
                self.lock.withLock { self.foundStatus = status }
                while !self.lock.withLock({ self.isEnded }) {
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
        }
    }

    /// What checks were doing when the work started, or nil before that.
    var statusAtStart: ChangeChecks.Status? { lock.withLock { foundStatus } }

    func waitUntilStarted() async throws {
        try await waitUntil { self.statusAtStart != nil }
    }

    func end() async {
        lock.withLock { isEnded = true }
        await task?.value
    }
}

/// Something that happens once, and that others can wait for.
final class TestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private let test = TestInCharge()
    private var isSet = false

    var hasBeenSet: Bool { lock.withLock { isSet } }

    func set() {
        lock.withLock { isSet = true }
    }

    /// Also in a canceled task, where a sleep returns at once. Gives up after the
    /// hang limit and records the issue for the test that made the flag.
    func wait(sourceLocation: SourceLocation = #_sourceLocation) async {
        let deadline = ContinuousClock.now + hangLimit
        while !hasBeenSet {
            guard ContinuousClock.now < deadline else {
                test.record("\(test.name): the flag was never set", sourceLocation: sourceLocation)
                return
            }
            await pauseBetweenPolls()
        }
    }
}
