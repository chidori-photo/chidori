// Covers features/catalog/catalog-backup.feature.
#if DEBUG
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import ChidoriFileSystem
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// A NAS that isn't connected. Counts how often chidori looks for it.
private final class AbsentNAS: VolumeConnection, Sendable {
    let lookups = Mutex(0)

    func currentMount(of volume: Volume) -> VolumeMount? {
        lookups.withLock { $0 += 1 }
        return nil
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult { .failed }
}

/// What can be in the place of a catalog that is gone.
enum LostCatalog: CaseIterable {
    case missing, folderMissing, onlyLog, empty, emptyWithLog

    var error: AppStartupError {
        switch self {
        case .missing, .folderMissing, .onlyLog: .catalogMissing
        case .empty, .emptyWithLog: .catalogEmpty
        }
    }

    fileprivate func makeFiles(in folder: URL) throws {
        guard self != .folderMissing else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let catalog = folder.appendingPathComponent("catalog.sqlite")
        if self == .empty || self == .emptyWithLog {
            try Data().write(to: catalog)
        }
        if self == .onlyLog || self == .emptyWithLog {
            try Data("left over".utf8).write(to: URL(fileURLWithPath: catalog.path + "-wal"))
        }
    }
}

/// What tells that there was a catalog.
enum CatalogMemory: CaseIterable {
    case library, backupFolder, backupFolderThatIsOff, backup, iCloudCopies, earlierICloudCopy

    fileprivate func save(in settings: EphemeralCatalogBackupSettingsStore) throws {
        switch self {
        case .library: settings.saveHadLibrary()
        case .backupFolder, .backupFolderThatIsOff:
            settings.saveHistory(CatalogBackupHistory(timeLeftWhileOff: self == .backupFolderThatIsOff ? 0 : nil))
            settings.saveFolder(FolderLocation(
                volumeIdentity: try #require(VolumeIdentity(networkServer: "server", share: "share")),
                relativePath: try RelativePath("backups")))
        case .backup: settings.saveHistory(CatalogBackupHistory(lastBackup: backupTime))
        case .iCloudCopies: settings.saveICloudCopies(ICloudCopyHistory(turnedOn: backupTime))
        case .earlierICloudCopy: settings.saveICloudCopies(ICloudCopyHistory(lastCopy: backupTime))
        }
    }
}

private let backupTime = Date(timeIntervalSince1970: 1_800_000_000)

/// The release as it opens the catalog in a temporary folder.
@MainActor
private struct ReleaseApp {
    let directory: URL
    let settings = EphemeralCatalogBackupSettingsStore()
    let nas = AbsentNAS()
    var catalog: URL { directory.appendingPathComponent("Chidori/catalog.sqlite") }

    init() throws { directory = try makeTemporaryDirectory() }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    nonisolated static func open(
        _ catalog: URL, _ settings: EphemeralCatalogBackupSettingsStore
    ) throws -> AppEnvironment {
        let location = FolderLocation(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            relativePath: try RelativePath("Library"))
        return try AppEnvironment.open(
            databaseURL: catalog,
            fileSystem: FakeFileSystem([:]),
            mountResolver: FakeMountResolver(path: "/Volumes/Test"),
            volumeMonitor: FakeVolumeMonitor(),
            workActivity: FakeWorkActivity(),
            folderLocationResolver: FakeFolderLocationResolver(outcomes: ["/nas/Library": .success(location)]),
            thumbnailCacheDirectoryURL: nil,
            observeMemoryPressure: { _ in 0 },
            backupStores: .inside(catalog.deletingLastPathComponent().deletingLastPathComponent()),
            catalogBackupSettings: settings)
    }

    /// A new one stands for chidori after it was opened again.
    func makeModel() -> AppModel {
        let (catalog, settings, nas, directory) = (catalog, settings, nas, directory)
        return AppModel(
            openEnvironment: { try Self.open(catalog, settings) },
            folderPicker: FakeFolderPicker([URL(fileURLWithPath: "/nas/Library", isDirectory: true)]),
            scheduledRescansEnabled: false,
            makeBackupsWithoutCatalog: { isDamaged in
                CatalogBackups(
                    store: nil, copier: nil, files: SystemBackupFileStore(temporaryDirectory: directory),
                    iCloud: SystemICloudCopyStore(
                        drive: directory.appendingPathComponent("icloud"), isSignedIn: { false }),
                    connection: nas, settings: settings, clock: FakeClock(1_800_000_100_000),
                    isCatalogDamaged: isDamaged, randomSeed: 1)
            },
            makeNewCatalog: { try AppEnvironment.startAnew(at: catalog) },
            // Without the daily backup.
            catalogBackupLaunchDelay: .seconds(86_400)
        )
    }

    /// Every file and folder, and what is in the files.
    func contents() throws -> [String: Data?] {
        var contents: [String: Data?] = [:]
        for name in try FileManager.default.subpathsOfDirectory(atPath: directory.path) {
            contents[name] = .some(FileManager.default.contents(atPath: directory.appendingPathComponent(name).path))
        }
        return contents
    }
}

private extension AppModel {
    var startupError: AppStartupError? {
        if case .failed(let error) = phase { error } else { nil }
    }

    var asksForLibrary: Bool {
        if case .ready = phase, case .noRootFolder = libraryState { true } else { false }
    }
}

@MainActor
@Test(arguments: LostCatalog.allCases)
func aCatalogThatIsGoneIsNotReplacedByANewOne(lost: LostCatalog) async throws {
    let app = try ReleaseApp()
    defer { app.remove() }
    app.settings.saveHadLibrary()
    try lost.makeFiles(in: app.catalog.deletingLastPathComponent())
    let before = try app.contents()

    let model = app.makeModel()
    await model.start()

    #expect(model.startupError == lost.error)
    #expect(try app.contents() == before)
}

/// The files alone show that something was there. An empty one can also be from a first launch
/// that was interrupted.
@MainActor
@Test(arguments: [(LostCatalog.onlyLog, AppStartupError.catalogMissing),
    (.empty, .catalogNeverFinished), (.emptyWithLog, .catalogNeverFinished)])
func whatIsLeftOfACatalogIsEnoughToAsk(lost: LostCatalog, error: AppStartupError) async throws {
    let app = try ReleaseApp()
    defer { app.remove() }
    try lost.makeFiles(in: app.catalog.deletingLastPathComponent())
    let before = try app.contents()
    let model = app.makeModel()
    await model.start()
    #expect(model.startupError == error)
    #expect(try app.contents() == before)
}

/// It can be empty, and opening it would then make a new catalog.
@MainActor
@Test(arguments: ["Chidori/catalog.sqlite", "Chidori"])
func aFileThatCannotBeLookedAtIsNotReplaced(unreadable: String) async throws {
    let app = try ReleaseApp()
    defer { app.remove() }
    try LostCatalog.emptyWithLog.makeFiles(in: app.catalog.deletingLastPathComponent())
    let before = try app.contents()
    let path = app.directory.appendingPathComponent(unreadable).path
    let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)

    let model = app.makeModel()
    await model.start()

    #expect(model.startupError == .catalogReadFailed)
    try FileManager.default.setAttributes([.posixPermissions: try #require(permissions)], ofItemAtPath: path)
    #expect(try app.contents() == before)
}

@MainActor
@Test(arguments: CatalogMemory.allCases)
func aMissingCatalogIsNoticedWithoutTheNAS(memory: CatalogMemory) async throws {
    let app = try ReleaseApp()
    defer { app.remove() }
    try memory.save(in: app.settings)
    let model = app.makeModel()
    await model.start()
    #expect(model.startupError == .catalogMissing)
    #expect(app.nas.lookups.withLock { $0 } == 0)
}

@MainActor
@Test func aNewInstallationAsksForTheLibraryAndRemembersIt() async throws {
    let app = try ReleaseApp()
    defer { app.remove() }
    let model = app.makeModel()
    await model.start()
    #expect(model.asksForLibrary)
    #expect(!app.settings.rememberCatalog, "there is nothing to lose yet")

    await model.addRootFolder()
    #expect(model.hasLibrary)
    #expect(app.settings.rememberCatalog)
}

/// Its library is from before chidori remembered that.
@MainActor
@Test func aLibraryFromAnEarlierVersionIsRememberedAtLaunch() async throws {
    let app = try ReleaseApp()
    defer { app.remove() }
    try addLibraryRoot(to: ReleaseApp.open(app.catalog, app.settings))
    #expect(!app.settings.rememberCatalog)
    let model = app.makeModel()
    await model.start()
    #expect(model.hasLibrary)
    #expect(app.settings.rememberCatalog)
}

/// It has no backups, and is often reset by deleting its folder.
@Test func aDevelopmentBuildMakesANewCatalogAsAlways() throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = EphemeralCatalogBackupSettingsStore()
    settings.saveHadLibrary()
    let environment = try AppEnvironment.open(
        databaseURL: directory.appendingPathComponent("catalog.sqlite"), thumbnailCacheDirectoryURL: nil,
        catalogBackupSettings: settings)
    #expect(try environment.catalogStore.rootFolder() == nil)
}

@MainActor
@Test(arguments: LostCatalog.allCases)
func iCanStartWithAnEmptyCatalog(lost: LostCatalog) async throws {
    let app = try ReleaseApp()
    defer { app.remove() }
    app.settings.saveHadLibrary()
    try lost.makeFiles(in: app.catalog.deletingLastPathComponent())
    let before = try app.contents().filter { $0.key.contains(".sqlite") }
    let model = app.makeModel()
    await model.start()

    await model.startAnew()

    #expect(model.asksForLibrary)
    let after = try app.contents()
    let aside = after.filter { $0.key.contains("/Set aside ") && $0.key.contains(".sqlite") }
    #expect(Dictionary(uniqueKeysWithValues: aside.map { (URL(fileURLWithPath: $0.key).lastPathComponent, $0.value) })
        == Dictionary(uniqueKeysWithValues: before.map { (URL(fileURLWithPath: $0.key).lastPathComponent, $0.value) }))

    // Nothing is asked twice.
    let reopened = app.makeModel()
    await reopened.start()
    #expect(reopened.asksForLibrary)
}

@MainActor
@Test func aBackupRestoredMeanwhileIsNotReplaced() async throws {
    let app = try ReleaseApp()
    defer { app.remove() }
    app.settings.saveHadLibrary()
    let model = app.makeModel()
    await model.start()
    try #require(model.startupError == .catalogMissing)
    let other = EphemeralCatalogBackupSettingsStore()
    try addLibraryRoot(to: ReleaseApp.open(app.catalog, other))

    await model.startAnew()

    #expect(model.hasLibrary)
}

@MainActor
@Test func aDamagedBackupRestoredMeanwhileIsCalledDamaged() async throws {
    let app = try ReleaseApp()
    defer { app.remove() }
    app.settings.saveHadLibrary()
    let model = app.makeModel()
    await model.start()
    try #require(model.startupError == .catalogMissing)
    let damaged = Data(repeating: 0xAB, count: 8_192)
    try FileManager.default.createDirectory(
        at: app.catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
    try damaged.write(to: app.catalog)

    await model.startAnew()

    #expect(model.startupError == .catalogDamaged)
    #expect(model.isCatalogDamaged)
    #expect(try Data(contentsOf: app.catalog) == damaged)
}

/// Otherwise a damaged catalog could be replaced.
@MainActor
@Test(arguments: [
    AppStartupError.catalogDamaged, .catalogOpenFailed, .catalogReadFailed, .catalogHasUnknownChanges,
])
func onlyALostCatalogCanBeReplaced(error: AppStartupError) async throws {
    let calls = Mutex(0)
    let model = AppModel(
        openEnvironment: { throw error }, scheduledRescansEnabled: false,
        makeNewCatalog: { calls.withLock { $0 += 1 } })
    await model.start()
    await model.startAnew()
    #expect(model.startupError == error)
    #expect(calls.withLock { $0 } == 0)
}

@MainActor
@Test func aNewCatalogThatCannotBeMadeIsReported() async throws {
    let model = AppModel(
        openEnvironment: { throw AppStartupError.catalogMissing }, scheduledRescansEnabled: false,
        makeNewCatalog: { throw AppStartupError.catalogOpenFailed })
    await model.start()
    await model.startAnew()
    #expect(model.startupError == .catalogOpenFailed)
}

/// The backups are where they were.
@MainActor
@Test(arguments: [CatalogMemory.backupFolderThatIsOff, .earlierICloudCopy])
func withoutTheCatalogBackupsInAPlaceThatIsOffAreStillOffered(memory: CatalogMemory) async throws {
    let app = try ReleaseApp()
    defer { app.remove() }
    try memory.save(in: app.settings)
    let model = app.makeModel()
    await model.start()
    try #require(model.startupError == .catalogMissing)
    #expect(model.offersBackupsInFinder)
}

extension WindowTests {
    @Test(.timeLimit(.minutes(5)), arguments: [true, false])
    func theWindowHelpsWithACatalogThatIsGone(hasBackup: Bool) async throws {
        let app = try ReleaseApp()
        defer { app.remove() }
        app.settings.saveHadLibrary()
        if hasBackup {
            try CatalogMemory.backupFolder.save(in: app.settings)
            try CatalogMemory.backup.save(in: app.settings)
        }
        let model = app.makeModel()
        await model.start()
        let window = OffscreenWindow(AppShellView(model: model))
        defer { window.close() }

        let text = CatalogBackupText.startupMessage(.catalogMissing, model.catalogBackupStatus)
        #expect(text.contains("chidori made it on") == hasBackup)
        #expect(text.contains("If you have a backup") == !hasBackup)
        #expect(window.spokenNames(.staticText) == ["Can't open chidori. \(text)", CatalogBackupText.startingAnew])
        #expect(window.spokenNames(.button) == (hasBackup ? ["Show Backups in Finder"] : [])
            + ["How to Restore", "Start with an Empty Catalog"])

        try #require(window.pressButton("Start with an Empty Catalog"))
        await waitUntil { model.asksForLibrary }
        #expect(window.spokenNames(.button) == ["Choose Folder"])
    }

    /// It is only sure that the file is empty, not that anything was lost.
    @Test(.timeLimit(.minutes(5))) func theWindowDoesNotCallAnInterruptedFirstLaunchALoss() async throws {
        let app = try ReleaseApp()
        defer { app.remove() }
        try LostCatalog.empty.makeFiles(in: app.catalog.deletingLastPathComponent())
        let model = app.makeModel()
        await model.start()
        let window = OffscreenWindow(AppShellView(model: model))
        defer { window.close() }

        let text = CatalogBackupText.startupMessage(.catalogNeverFinished, model.catalogBackupStatus)
        #expect(!text.contains("labels"))
        #expect(window.spokenNames(.staticText) == ["Can't open chidori. \(text)", CatalogBackupText.startingAnew])
        #expect(window.spokenNames(.button) == ["How to Restore", "Start with an Empty Catalog"])

        try #require(window.pressButton("Start with an Empty Catalog"))
        await waitUntil { model.asksForLibrary }
    }
}
#endif
