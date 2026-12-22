// Covers features/catalog/catalog-backup.feature.
import Darwin
import Foundation
import Testing
import ChidoriDomain
import ChidoriFileSystem
import ChidoriServices
@testable import ChidoriApp

/// Settings in memory instead of a file in the user's Library.
private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]

    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}

/// The real files, which also notes whether the main thread was used.
private final class ObservedBackupFiles: BackupFileStore, @unchecked Sendable {
    private let files: SystemBackupFileStore
    private let lock = NSLock()
    private var calls = 0
    private var onMainThread = false
    private var failure: CatalogBackupError?

    init(temporaryDirectory: URL) {
        files = SystemBackupFileStore(temporaryDirectory: temporaryDirectory)
    }

    var callCount: Int { lock.withLock { calls } }
    var usedMainThread: Bool { lock.withLock { onMainThread } }
    func setFailure(_ error: CatalogBackupError?) { lock.withLock { failure = error } }

    private func observed(failing: Bool = false) throws -> SystemBackupFileStore {
        try lock.withLock {
            calls += 1
            onMainThread = onMainThread || Thread.isMainThread
            if failing, let failure { throw failure }
            return files
        }
    }

    func makeTemporaryFolder() throws -> String { try observed().makeTemporaryFolder() }
    func removeTemporaryFolder(atPath path: String) throws {
        try observed().removeTemporaryFolder(atPath: path)
    }
    func readTemporaryFile(atPath path: String, from offset: Int64, count: Int) throws -> Data {
        try observed().readTemporaryFile(atPath: path, from: offset, count: count)
    }
    func openBackupFolder(on mount: VolumeMount) throws -> [String] {
        try observed(failing: true).openBackupFolder(on: mount)
    }
    func write(_ data: Data, to name: String, at offset: Int64, on mount: VolumeMount) throws {
        try observed().write(data, to: name, at: offset, on: mount)
    }
    func read(_ name: String, from offset: Int64, count: Int, on mount: VolumeMount) throws -> Data {
        try observed().read(name, from: offset, count: count, on: mount)
    }
    func rename(_ name: String, to newName: String, on mount: VolumeMount) throws {
        try observed().rename(name, to: newName, on: mount)
    }
    func remove(_ name: String, on mount: VolumeMount) throws {
        try observed().remove(name, on: mount)
    }
}

private struct TemporaryVolume: VolumeConnection {
    let url: URL

    func currentMount(of volume: Volume) -> VolumeMount? {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return nil }
        let high = UInt32(bitPattern: info.f_fsid.val.0)
        let low = UInt32(bitPattern: info.f_fsid.val.1)
        return VolumeMount(path: url.path, sessionID: UInt64(high) << 32 | UInt64(low))
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult { .succeeded }
}

/// A model that backs up a real catalog to a temporary folder.
@MainActor
private struct BackupApp {
    let directory: URL
    let model: AppModel
    let files: ObservedBackupFiles
    let clock = FakeClock(value: 1_800_000_000_000)

    init(checkInterval: Duration = .milliseconds(2)) throws {
        directory = try makeTemporaryDirectory()
        files = ObservedBackupFiles(temporaryDirectory: directory)
        var environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite")
        )
        try addLibraryRoot(to: environment)
        environment.catalogBackups = CatalogBackups(
            store: environment.catalogStore,
            copier: try #require(environment.catalogStore as? any CatalogCopier),
            files: files,
            connection: TemporaryVolume(url: directory),
            history: EphemeralCatalogBackupHistoryStore(),
            clock: clock
        )
        let opened = environment
        model = AppModel(
            openEnvironment: { opened },
            scheduledRescansEnabled: false,
            catalogBackupLaunchDelay: checkInterval,
            catalogBackupCheckInterval: checkInterval
        )
    }

    func backupCount() -> Int {
        let folder = directory.appendingPathComponent("chidori backups").path
        return (try? FileManager.default.contentsOfDirectory(atPath: folder))?.count ?? 0
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

/// Points Application Support and Caches at a temporary folder.
private final class LibraryFileManager: FileManager, @unchecked Sendable {
    let library: URL

    init(library: URL) {
        self.library = library
        super.init()
    }

    override func urls(
        for directory: FileManager.SearchPathDirectory, in domainMask: FileManager.SearchPathDomainMask
    ) -> [URL] {
        [library.appendingPathComponent("\(directory.rawValue)", isDirectory: true)]
    }
}

@Test func onlyTheReleaseBacksUpItsCatalog() throws {
    let library = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: library) }
    func open(_ build: AppBuild) throws -> AppEnvironment {
        try AppEnvironment.openDefault(
            build: build,
            thumbnailCacheSettingsStore: .ephemeral(),
            fileManager: LibraryFileManager(library: library)
        )
    }

    #expect(try open(.release).catalogBackups != nil)
    #expect(try open(.development).catalogBackups == nil)
    try #require(AppBuild.current == .development)
    #expect(try AppEnvironment.openDefault(
        thumbnailCacheSettingsStore: .ephemeral(), fileManager: LibraryFileManager(library: library)
    ).catalogBackups == nil)
}

@MainActor
@Test func aDevelopmentBuildSaysThatItMakesNoBackups() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite")
    )
    let model = AppModel(openEnvironment: { environment })
    #expect(model.backsUpCatalog, "not known yet")

    await model.start()
    await model.refreshCatalogBackupStatus()
    await model.backUpCatalog()

    #expect(!model.backsUpCatalog)
    #expect(model.catalogBackupStatus == nil)
    #expect(model.catalogBackupNotice == nil)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func theDailyBackupIsMadeSoonAfterLaunchAndOffTheMainThread() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    let model = app.model
    // Like in the window, where both start at the same time.
    let schedule = Task { await model.runScheduledCatalogBackups() }
    defer { schedule.cancel() }
    await model.start()

    await waitUntil { model.catalogBackupStatus?.lastBackup != nil }

    #expect(model.catalogBackupStatus == CatalogBackupStatus(
        lastBackup: Date(timeIntervalSince1970: 1_800_000_000)
    ))
    #expect(app.backupCount() == 1)
    #expect(!app.files.usedMainThread)
    schedule.cancel()
    await schedule.value
}

@MainActor
@Test func iCanMakeABackupMyself() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    await app.model.start()
    await app.model.refreshCatalogBackupStatus()
    #expect(app.model.catalogBackupStatus == CatalogBackupStatus())

    await app.model.backUpCatalog()
    #expect(app.backupCount() == 1)
    await app.model.backUpCatalog()

    #expect(app.backupCount() == 2)
    #expect(app.model.catalogBackupStatus?.lastBackup == Date(timeIntervalSince1970: 1_800_000_000))
    #expect(!app.model.isBackingUpCatalog)
}

@MainActor
@Test func aFailedBackupIsShownUntilOneWorks() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    await app.model.start()
    app.files.setFailure(.noPermission)

    await app.model.backUpCatalog()
    #expect(app.model.catalogBackupNotice?.contains("no permission to write to “chidori backups”") == true)

    app.files.setFailure(nil)
    await app.model.backUpCatalog()
    #expect(app.model.catalogBackupNotice == nil)
}

/// The window's tasks end when it closes.
@MainActor
@Test(.timeLimit(.minutes(1)))
func closingTheWindowLetsARunningBackupFinish() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    let model = app.model
    await model.start()

    let backup = Task { await model.backUpCatalog() }
    backup.cancel()
    await backup.value

    #expect(model.catalogBackupStatus?.failure == nil)
    #expect(app.backupCount() == 1)
}

@Test func aNASThatIsOnlyAwayForAWhileIsNotReported() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(CatalogBackupText.notice(CatalogBackupStatus(lastBackup: now)) == nil)
    #expect(CatalogBackupText.notice(CatalogBackupStatus(lastBackup: now, failure: .notConnected)) == nil)
    #expect(CatalogBackupText.notice(CatalogBackupStatus(lastBackup: now, failure: .nasFull))
        == "The catalog couldn't be backed up. There isn't enough space on the NAS. Free some space, then try again.")
}

@Test func missingBackupsAreReportedWithTheReason() throws {
    let last = Date(timeIntervalSince1970: 1_800_000_000)
    let overdue = try #require(CatalogBackupText.notice(
        CatalogBackupStatus(lastBackup: last, isOverdue: true, failure: .notConnected)
    ))
    #expect(overdue.hasPrefix("The last backup of your catalog is from "))
    #expect(overdue.contains("2027"))
    #expect(overdue.contains("The NAS isn't connected. Connect it in Finder"))
    #expect(CatalogBackupText.notice(CatalogBackupStatus(isOverdue: true))
        == "Your catalog has never been backed up.")
}

@Test func theLastBackupIsRememberedInTheSettings() throws {
    let defaults = try #require(MemoryDefaults(suiteName: nil))
    let store = UserDefaultsCatalogBackupHistoryStore(defaults: defaults)
    #expect(store.load() == CatalogBackupHistory())
    let history = CatalogBackupHistory(
        lastBackup: Date(timeIntervalSince1970: 1_800_000_000),
        firstUse: Date(timeIntervalSince1970: 1_700_000_000)
    )

    store.save(history)

    #expect(UserDefaultsCatalogBackupHistoryStore(defaults: defaults).load() == history)
}
