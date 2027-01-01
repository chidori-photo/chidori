// Covers features/catalog/catalog-backup.feature, and the daily backup in
// features/app/closing-the-window.feature.
import Darwin
import Foundation
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriFileSystem
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// Settings in memory instead of a file in the user's Library.
private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]

    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}

/// The real files, which also notes whether the main thread was used.
final class ObservedBackupFiles: BackupFileStore, @unchecked Sendable {
    /// Where a test can hold up a backup.
    enum Step {
        /// Looking for earlier backups, before there is a copy on the Mac.
        case listing
        /// The first part of the copy.
        case sending
        /// The last step on the NAS.
        case renaming
        /// The last one of all, once every place is done.
        case cleaningUp
    }

    private let files: SystemBackupFileStore
    private let lock = NSLock()
    private var calls = 0
    private var onMainThread = false
    private var failure: CatalogBackupError?
    private var gate: (step: Step, gate: AppTestGate)?
    private var waiting = false

    init(temporaryDirectory: URL) {
        files = SystemBackupFileStore(temporaryDirectory: temporaryDirectory)
    }

    var callCount: Int { lock.withLock { calls } }
    var usedMainThread: Bool { lock.withLock { onMainThread } }
    func setFailure(_ error: CatalogBackupError?) { lock.withLock { failure = error } }

    /// Whether a backup waits in front of the step since `hold()`.
    var isWaiting: Bool { lock.withLock { waiting } }
    /// A backup that is held already goes on until this step.
    func hold(_ step: Step = .renaming) {
        lock.withLock {
            gate?.gate.open()
            gate = (step, AppTestGate())
            waiting = false
        }
    }
    func letGo() {
        lock.withLock {
            gate?.gate.open()
            gate = nil
            waiting = false
        }
    }

    private func waitIfHeld(at step: Step) {
        let gate = lock.withLock { () -> AppTestGate? in
            let gate = self.gate?.step == step ? self.gate?.gate : nil
            waiting = gate != nil
            return gate
        }
        gate?.blockUntilOpen()
    }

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
        waitIfHeld(at: .cleaningUp)
        try observed().removeTemporaryFolder(atPath: path)
    }
    func readTemporaryFile(atPath path: String, from offset: Int64, count: Int) throws -> Data {
        try observed().readTemporaryFile(atPath: path, from: offset, count: count)
    }
    func temporaryFileSize(atPath path: String) throws -> Int64 { try observed().temporaryFileSize(atPath: path) }
    func fileNames(in folder: MountedBackupFolder) throws -> [String] {
        waitIfHeld(at: .listing)
        return try observed(failing: true).fileNames(in: folder)
    }
    func write(_ data: Data, to name: String, at offset: Int64, in folder: MountedBackupFolder) throws {
        waitIfHeld(at: .sending)
        try observed(failing: true).write(data, to: name, at: offset, in: folder)
    }
    func read(_ name: String, from offset: Int64, count: Int, in folder: MountedBackupFolder) throws -> Data {
        try observed().read(name, from: offset, count: count, in: folder)
    }
    func rename(_ name: String, to newName: String, in folder: MountedBackupFolder) throws {
        waitIfHeld(at: .renaming)
        try observed().rename(name, to: newName, in: folder)
    }
    func remove(_ name: String, in folder: MountedBackupFolder) throws {
        try observed().remove(name, in: folder)
    }
}

struct TemporaryVolume: VolumeConnection {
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

/// The real folder in a temporary iCloud Drive, whose uploads a test decides.
final class ObservedICloud: ICloudCopyStore, @unchecked Sendable {
    private let drive: URL
    private let lock = NSLock()
    private var signedIn = true
    private var upload: ICloudUpload?
    private var asks = 0
    private var gate: AppTestGate?
    private var waiting = false

    init(drive: URL) { self.drive = drive }

    var isSignedIn: Bool {
        get { lock.withLock { signedIn } }
        set { lock.withLock { signedIn = newValue } }
    }
    /// What macOS says about each copy. It uploads none from a temporary folder by itself.
    func setUpload(_ upload: ICloudUpload?) { lock.withLock { self.upload = upload } }

    /// How often chidori has looked at the copies.
    var askCount: Int { lock.withLock { asks } }
    /// Whether somebody waits for that answer since `hold()`.
    var isWaiting: Bool { lock.withLock { waiting } }
    func hold() { lock.withLock { gate = AppTestGate() } }
    func letGo() {
        lock.withLock {
            gate?.open()
            gate = nil
            waiting = false
        }
    }

    private var store: SystemICloudCopyStore {
        SystemICloudCopyStore(drive: drive, isSignedIn: { [isSignedIn] in isSignedIn })
    }

    func files() throws -> [ICloudFile] {
        let gate = lock.withLock {
            asks += 1
            waiting = self.gate != nil
            return self.gate
        }
        gate?.blockUntilOpen()
        let upload = lock.withLock { self.upload }
        return try store.files().map { ICloudFile(name: $0.name, upload: upload ?? $0.upload) }
    }
    func add(fileAtPath path: String, as name: String) throws { try store.add(fileAtPath: path, as: name) }
    func path(of name: String) -> String { store.path(of: name) }
    func remove(_ name: String) throws { try store.remove(name) }
}

/// Can't copy the catalog, usually because it is damaged.
struct DamagedCatalogCopier: CatalogCopier {
    /// What the check after the launch finds, once the gate is open.
    var check: CatalogBackupError?
    var gate: AppTestGate?
    /// Holds up copying the catalog and checking the copy.
    var copyGate: AppTestGate?
    var copying = CatalogBackupError.catalogDamaged
    let catalogFileID: UInt64? = 7

    func copyCatalog(toFileAtPath path: String) throws -> CopiedCatalog {
        copyGate?.blockUntilOpen()
        throw copying
    }
    func checkCatalog(thoroughly: Bool) throws {
        gate?.blockUntilOpen()
        if let check { throw check }
    }
}

/// Pauses that a test ends. On the main actor, so that one has started, or never will, once the
/// main thread is idle.
@MainActor
final class HeldPauses {
    private(set) var startedCount = 0
    private var current: AsyncStream<Void>.Continuation?

    func pause() async throws {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        startedCount += 1
        current = continuation
        for await _ in stream {}
        try Task.checkCancellation()
    }

    func end() { current?.finish() }
}

/// A model that backs up a real catalog to a temporary folder.
@MainActor
struct BackupApp {
    let directory: URL
    let model: AppModel
    let files: ObservedBackupFiles
    let picker: FakeFolderPicker
    let settings = EphemeralCatalogBackupSettingsStore()
    let clock: any CatalogClock
    let iCloud: ObservedICloud
    /// The pauses between two looks at a copy that macOS uploads. A test ends them.
    let uploadPauses = HeldPauses()
    /// The same for two looks at how far the running backup is.
    let progressPauses = HeldPauses()

    /// The picker returns `picking` when a backup folder is chosen.
    init(
        hasFolder: Bool = true, picking path: String? = nil, copier: (any CatalogCopier)? = nil,
        damagedCatalog: UInt64? = nil, clock: any CatalogClock = FakeClock(1_800_000_000_000)
    ) throws {
        self.clock = clock
        directory = try makeTemporaryDirectory()
        files = ObservedBackupFiles(temporaryDirectory: directory)
        iCloud = ObservedICloud(drive: directory.appendingPathComponent("icloud"))
        picker = FakeFolderPicker()
        picker.backupFolder = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
        for name in ["backups/nested", "other", "icloud"] {
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent(name), withIntermediateDirectories: true
            )
        }
        let share = try #require(VolumeIdentity(networkServer: "server", share: "share"))
        let library = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        let disk = try #require(VolumeIdentity(localUUID: UUID().uuidString))
        func at(_ volume: VolumeIdentity, _ path: String) throws -> Result<FolderLocation, FolderLocationError> {
            .success(FolderLocation(volumeIdentity: volume, relativePath: try RelativePath(path)))
        }
        settings.saveDamagedCatalog(damagedCatalog)
        if hasFolder {
            settings.saveFolder(try at(share, "backups/nested").get())
        }
        var environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            clock: clock,
            folderLocationResolver: FakeFolderLocationResolver(outcomes: [
                "/nas/backups": try at(share, "backups/nested"),
                "/nas/other": try at(share, "other"),
                "/nas/Library/a": try at(library, "Library/a"),
                "/mac": try at(disk, "backups"),
                "/nas": .failure(.volumeRootSelected),
            ]),
            catalogBackupSettings: settings
        )
        try addLibraryRoot(to: environment)
        environment.catalogBackups = CatalogBackups(
            store: environment.catalogStore,
            copier: try copier ?? #require(environment.catalogStore as? any CatalogCopier),
            files: files,
            iCloud: iCloud,
            connection: TemporaryVolume(url: directory),
            settings: settings,
            clock: clock,
            // A backup that a test holds must not fail after a minute.
            reader: NASReader(maxReads: 1, maxThreads: 4, timeLimit: .never),
            randomSeed: 1
        )
        let opened = environment
        let (uploadPauses, progressPauses) = (uploadPauses, progressPauses)
        model = AppModel(
            openEnvironment: { opened },
            folderPicker: picker,
            scheduledRescansEnabled: false,
            catalogBackupLaunchDelay: .milliseconds(2),
            catalogBackupCheckInterval: .milliseconds(2),
            pauseBetweenUploadChecks: { try await uploadPauses.pause() },
            pauseBetweenProgressChecks: { try await progressPauses.pause() }
        )
    }

    func backupCount(in folder: String = "backups/nested") -> Int {
        let folder = directory.appendingPathComponent(folder).path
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
            backupStores: .inside(library),
            fileManager: LibraryFileManager(library: library)
        )
    }

    #expect(try open(.release).catalogBackups != nil)
    #expect(try open(.development).catalogBackups == nil)
    try #require(AppBuild.current == .development)
    #expect(try AppEnvironment.openDefault(
        thumbnailCacheSettingsStore: .ephemeral(),
        backupStores: .inside(library),
        fileManager: LibraryFileManager(library: library)
    ).catalogBackups == nil)
}

/// The user would count on backups that nobody makes.
@Test func aReleaseThatKnowsNoPlacesForBackupsDoesNotOpen() throws {
    let library = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: library) }
    #expect(throws: AppStartupError.unexpected) {
        try AppEnvironment.openDefault(
            build: .release, thumbnailCacheSettingsStore: .ephemeral(), backupStores: nil,
            fileManager: LibraryFileManager(library: library))
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: library.path).isEmpty)
}

/// chidori deletes files in both places. If it chose one by itself, a test would delete the
/// maintainer's own copies.
@Test func backupsOnlyUseThePlacesThatTheCallerNames() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let drive = directory.appendingPathComponent("icloud")
    let leftover = directory.appendingPathComponent("chidori-catalog-backup-old")
    for folder in [drive, leftover] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    let stores = CatalogBackupStores.inside(directory, isSignedIn: true)
    let environment = try AppEnvironment.open(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        thumbnailCacheDirectoryURL: nil,
        observeMemoryPressure: { _ in 0 },
        backupStores: stores)
    try addLibraryRoot(to: environment)
    let backups = try #require(environment.catalogBackups)

    await backups.setCopiesToICloud(true)
    #expect(await backups.backUp())

    let copies = try FileManager.default.contentsOfDirectory(atPath: directory.path + "/" + iCloudFolder)
    let copy = try #require(copies.first)
    #expect(copies.count == 1)
    #expect(!FileManager.default.fileExists(atPath: leftover.path), "the folder for temporary files is the test's")
    #expect(await backups.newestBackup().path == stores.iCloud.path(of: copy))
    // As the app looks for it when the catalog can't be opened.
    let withoutCatalog = AppEnvironment.makeCatalogBackups(
        of: nil, in: stores, settings: EphemeralCatalogBackupSettingsStore())
    #expect(await withoutCatalog.newestBackup().path == stores.iCloud.path(of: copy))
}

@MainActor
@Test func aDevelopmentBuildSaysThatItMakesNoBackups() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite")
    )
    let model = AppModel(openEnvironment: { environment })
    #expect(model.catalogBackupUnavailableReason == "The catalog isn't open yet.")

    await model.start()
    await model.refreshCatalogBackupStatus()
    await model.backUpCatalog()

    #expect(model.catalogBackupUnavailableReason == "A development build doesn't back up its catalog.")
    #expect(model.catalogBackupStatus == nil)
    #expect(model.catalogBackupNotice == nil)
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func theDailyBackupIsMadeSoonAfterLaunchAndOffTheMainThread() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    let model = app.model
    // As in the app, where both start at the same time.
    let schedule = Task { await model.runScheduledCatalogBackups() }
    defer { schedule.cancel() }
    await model.start()

    await waitUntil { model.catalogBackupStatus?.lastBackup != nil }

    #expect(model.catalogBackupStatus == CatalogBackupStatus(
        folder: app.settings.loadFolder(),
        lastBackup: Date(timeIntervalSince1970: 1_800_000_000), lastBackupDuration: 0
    ))
    #expect(app.backupCount() == 1)
    #expect(!app.files.usedMainThread)
    schedule.cancel()
    await schedule.value
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func theDailyBackupNeedsNoWindow() async throws {
    let backups = try BackupApp()
    defer { backups.remove() }
    let model = backups.model
    let app = LaunchedApp(model)
    defer { app.quit() }
    await waitUntil { model.catalogBackupStatus?.lastBackup != nil }
    #expect(backups.backupCount() == 1)
}

@MainActor
@Test func iCanMakeABackupMyself() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    await app.model.start()
    await app.model.refreshCatalogBackupStatus()
    #expect(app.model.catalogBackupStatus == CatalogBackupStatus(folder: app.settings.loadFolder()))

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
    #expect(app.model.catalogBackupNotice?.contains("no permission to use “server/share/backups/nested”") == true)

    app.files.setFailure(nil)
    await app.model.backUpCatalog()
    #expect(app.model.catalogBackupNotice == nil)
}

/// The window's tasks end when it closes.
@MainActor
@Test(.timeLimit(.minutes(5)))
func closingTheWindowLetsARunningBackupFinish() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    let model = app.model
    await model.start()

    let backup = Task { await model.backUpCatalog() }
    backup.cancel()
    _ = await backup.value

    #expect(model.catalogBackupStatus?.failure == nil)
    #expect(app.backupCount() == 1)
}

@MainActor
@Test func withoutABackupFolderTheStatusBarAsksForOne() async throws {
    let app = try BackupApp(hasFolder: false)
    defer { app.remove() }
    #expect(app.model.catalogBackupNotice == nil)
    await app.model.start()
    await app.model.refreshCatalogBackupStatus()

    #expect(app.model.catalogBackupNotice
        == "Your keywords, color labels and everything else in the catalog aren't backed up yet. Choose a folder on the volume for the backups.")
    // Canceling the picker changes nothing.
    await app.model.chooseBackupFolder()
    #expect(app.model.backupFolderError == nil)
    #expect(app.files.callCount == 0)
}

/// There is nothing to back up yet.
@MainActor
@Test func withoutALibraryNothingIsSaidAboutBackups() async throws {
    let app = try BackupApp(hasFolder: false)
    defer { app.remove() }
    app.model.catalogBackupStatus = CatalogBackupStatus(folder: nil)
    app.model.libraryState = .noRootFolder

    #expect(app.model.catalogBackupNotice == nil)
    #expect(!app.model.hasLibrary)
}

@MainActor
@Test func choosingABackupFolderMakesABackupThere() async throws {
    let app = try BackupApp(hasFolder: false, picking: "/nas/backups")
    defer { app.remove() }
    await app.model.start()

    await app.model.chooseBackupFolder()

    #expect(app.backupCount() == 1)
    #expect(app.model.catalogBackupNotice == nil)
    let folder = try #require(app.model.catalogBackupStatus?.folder)
    #expect(CatalogBackupText.folder(folder) == "server/share/backups/nested")

    app.picker.backupFolder = URL(fileURLWithPath: "/nas/other", isDirectory: true)
    await app.model.chooseBackupFolder()
    #expect(app.backupCount(in: "other") == 1)
    #expect(app.backupCount() == 1)
}

@MainActor
@Test(arguments: [
    ("/mac", "That folder isn't on the NAS."),
    ("/nas/Library/a", "That folder is inside your photo library"),
    ("/nas", "Choose a folder inside the share"),
    ("/elsewhere", "The share with that folder isn't connected."),
])
func aFolderThatCannotBeUsedIsExplained(path: String, reason: String) async throws {
    let app = try BackupApp(picking: path)
    defer { app.remove() }
    await app.model.start()

    await app.model.chooseBackupFolder()

    #expect(app.model.backupFolderError?.userMessage.hasPrefix(reason) == true)
    #expect(app.settings.loadFolder()?.relativePath.displayPath == "backups/nested")
    #expect(app.files.callCount == 0)

    app.picker.backupFolder = URL(fileURLWithPath: "/nas/backups", isDirectory: true)
    await app.model.chooseBackupFolder()
    #expect(app.model.backupFolderError == nil)
}

@MainActor
@Test func aRefusedFolderDoesNotHideThatBackupsAreOverdue() async throws {
    let app = try BackupApp(picking: "/mac")
    defer { app.remove() }
    await app.model.start()
    await app.model.chooseBackupFolder()
    #expect(app.model.backupFolderError == .notOnNAS)

    app.settings.saveHistory(CatalogBackupHistory(lastBackup: Date(timeIntervalSince1970: 1_790_000_000)))
    await app.model.refreshCatalogBackupStatus()

    #expect(app.model.catalogBackupNotice?.hasPrefix("The last backup of your catalog in the folder is from ") == true)
    #expect(app.model.backupFolderError == .notOnNAS)
}

/// The user has dropped that choice.
@MainActor
@Test func cancelingThePickerClearsAnEarlierRefusal() async throws {
    let app = try BackupApp(picking: "/mac")
    defer { app.remove() }
    await app.model.start()
    await app.model.chooseBackupFolder()
    #expect(app.model.backupFolderError != nil)

    app.picker.backupFolder = nil
    await app.model.chooseBackupFolder()

    #expect(app.model.backupFolderError == nil)
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aFolderChosenDuringABackupIsBackedUpAsSoonAsThatOneEnds() async throws {
    let app = try BackupApp(picking: "/nas/other")
    defer { app.remove() }
    let model = app.model
    await model.start()
    app.files.hold()
    let running = Task { await model.backUpCatalogNow() }
    await waitUntil { app.files.isWaiting }

    let choice = Task { await model.chooseBackupFolder() }
    await waitUntil { model.catalogBackupStatus?.folder?.relativePath.displayPath == "other" }
    #expect(app.backupCount(in: "other") == 0)
    app.files.letGo()

    // Nothing was made in the folder that counts now.
    #expect(await running.value == nil)
    await choice.value
    #expect(app.backupCount(in: "other") == 1)
    #expect(model.catalogBackupStatus?.lastBackup != nil)
    #expect(!model.isBackingUpCatalog)
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func onlyABackupThatWasMadeIsAnnounced() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    let model = app.model
    await model.start()
    #expect(await model.backUpCatalogNow() == "The catalog is backed up.")

    // While another one is still running, this makes none.
    app.files.hold()
    let running = Task { await model.backUpCatalogNow() }
    await waitUntil { app.files.isWaiting }
    #expect(await model.backUpCatalogNow() == nil)
    app.files.letGo()
    #expect(await running.value == "The catalog is backed up.")

    app.files.setFailure(.nasFull)
    #expect(await model.backUpCatalogNow()?.hasPrefix("Problem: The catalog couldn't be backed up.") == true)
}

/// Without the form of the Settings window, which doesn't list its texts to
/// assistive apps in a window that is never shown.
struct BackupSettings: View {
    let model: AppModel
    var now: () -> Date = { .now }
    var progress: CatalogBackupProgress?

    var body: some View {
        VStack { CatalogBackupSettingsView(model: model, now: now, progress: progress) }
    }
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func settingsOpenedBeforeTheCatalogFillInOnceItIsReady() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    let opening = AppTestGate()
    defer { opening.open() }
    let open = app.model.openEnvironment
    let model = AppModel(
        openEnvironment: {
            opening.blockUntilOpen()
            return try open {}
        },
        scheduledRescansEnabled: false
    )
    let start = Task { await model.start() }
    let window = OffscreenWindow(BackupSettings(model: model))
    defer { window.close() }
    #expect(window.spokenNames(.staticText) == ["The catalog isn't open yet."])

    opening.open()
    await start.value

    await waitUntil { window.spokenNames(.staticText).contains("server/share/backups/nested") }
    #expect(window.spokenNames(.staticText).contains("server/share/backups/nested"))
    #expect(!window.spokenNames(.staticText).contains("The catalog isn't open yet."))
}

@MainActor
@Test func settingsSayThatACatalogThatCannotBeOpenedIsNotBackedUp() async throws {
    let model = AppModel(openEnvironment: { throw UnexpectedFailure() })
    await model.start()
    let window = OffscreenWindow(BackupSettings(model: model))
    defer { window.close() }

    #expect(window.spokenNames(.staticText) == ["Problem: The catalog couldn't be opened, so it isn't backed up."])
}

private let restoreButtons = ["Show Backups in Finder", "How to Restore"]

extension WindowTests {
    /// In the message and in the settings, because each has buttons of its own. The settings have
    /// them always.
    @Test func aDamagedCatalogOffersRestoringInsteadOfAnotherBackup() async throws {
        let app = try BackupApp()
        defer { app.remove() }
        let model = app.model
        await model.start()
        // It would find that this catalog is fine.
        await model.catalogCheck?.value
        let window = OffscreenWindow(VStack {
            CatalogBackupNoticeButtons(model: model)
            CatalogBackupSettingsView(model: model)
        })
        defer { window.close() }
        await model.refreshCatalogBackupStatus()
        await waitUntil { window.spokenNames(.button).contains("Back Up Now") }
        #expect(window.spokenNames(.button).filter(restoreButtons.contains) == restoreButtons, "only in Settings")

        var status = try #require(model.catalogBackupStatus)
        for (failure, iCloudFailure) in [
            (CatalogBackupError.catalogDamaged, nil), (nil, .catalog(.catalogDamaged)),
            (.catalogDamaged, .catalog(.catalogDamaged)),
            (.notConnected, nil),
        ] as [(CatalogBackupError?, ICloudCopyError?)] {
            status.isCatalogDamaged = true
            status.failure = failure
            status.iCloud = ICloudCopyStatus(isOn: iCloudFailure != nil, failure: iCloudFailure)
            model.catalogBackupStatus = status
            await waitUntil { !window.spokenNames(.button).contains("Back Up Now") }
            let names = window.spokenNames(.button)
            try #require(names.contains(restoreButtons[0]))
            for name in restoreButtons {
                #expect(names.filter { $0 == name }.count == 2, "\(name) in the message and in Settings")
            }
            #expect(!names.contains("Back Up Now"))
            #expect(window.spokenNames(.staticText).filter { $0.contains("damaged") }.count == 1)
        }
    }
}

@MainActor
@Test func finderShowsTheNewestBackupOrTheMessageSaysWhyNot() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    let model = app.model
    await model.start()
    // It would find that this catalog is fine.
    await model.catalogCheck?.value
    var shown: [String] = []
    model.showFileInFinder = { shown.append($0) }

    await model.showBackups()
    #expect(shown.isEmpty)
    #expect(model.backupsNotShown == "No backup was found.")
    await model.refreshCatalogBackupStatus()
    model.catalogBackupStatus?.failure = .noPermission
    #expect(model.catalogBackupNotice?.contains("No backup was found.") == false, "only a damaged catalog needs it")
    model.catalogBackupStatus?.isCatalogDamaged = true
    #expect(model.catalogBackupNotice?.contains("No backup was found.") == true)

    #expect(await model.backUpCatalog())
    #expect(model.backupsNotShown == nil, "now there is one")
    model.backupsNotShown = "No backup was found."
    model.catalogBackupStatus?.isCatalogDamaged = true
    await model.showBackups()
    let backup = try #require(shown.first)
    #expect(shown.count == 1)
    #expect(backup.hasPrefix(app.directory.appendingPathComponent("backups/nested/chidori-").path))
    #expect(FileManager.default.fileExists(atPath: backup))
    #expect(model.backupsNotShown == nil, "that is over")
    #expect(model.catalogBackupNotice?.contains("No backup was found.") == false)
    #expect(!app.files.usedMainThread)

    app.picker.backupFolder = URL(fileURLWithPath: "/nas/other", isDirectory: true)
    model.backupsNotShown = "About the folder before."
    await model.chooseBackupFolder()
    #expect(model.backupsNotShown == nil)
}

extension WindowTests {
    /// The status says what is wrong. This says why Finder shows nothing, until there is something.
    @Test(.timeLimit(.minutes(5)))
    func theSettingsSayWhyFinderShowsNoBackupUntilThereIsOne() async throws {
        let app = try BackupApp()
        defer { app.remove() }
        let model = app.model
        await model.start()
        // It would find that this catalog is fine.
        await model.catalogCheck?.value
        await model.refreshCatalogBackupStatus()
        var shown: [String] = []
        model.showFileInFinder = { shown.append($0) }
        let window = OffscreenWindow(BackupSettings(model: model))
        defer { window.close() }

        try #require(window.pressButton("Show Backups in Finder"))
        let reason = "Problem: No backup was found."
        await waitUntil { window.spokenNames(.staticText).contains(reason) }
        #expect(window.spokenNames(.staticText).contains(reason))
        app.files.setFailure(.nasFull)
        #expect(await !model.backUpCatalog())
        #expect(model.backupsNotShown == "No backup was found.", "there still is none")

        app.files.setFailure(nil)
        #expect(await model.backUpCatalog())
        await waitUntil { !window.spokenNames(.staticText).contains(reason) }
        #expect(!window.spokenNames(.staticText).contains(reason))
        try #require(window.pressButton("Show Backups in Finder"))
        await waitUntil { !shown.isEmpty }
        #expect(shown.count == 1)
    }
}

@Test func aDamagedCatalogIsReportedOnceWithTheNewestBackup() throws {
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    var status = CatalogBackupStatus(
        folder: try backupFolder(), lastBackup: time - 86_400, isOverdue: true, failure: .catalogDamaged,
        iCloud: ICloudCopyStatus(isOn: true, lastCopy: time, isOverdue: true, failure: .catalog(.catalogDamaged)),
        isCatalogDamaged: true)
    let newest = time.formatted(date: .abbreviated, time: .shortened)
    let text = "The catalog is damaged. Restore the newest backup before you go on, because it won't have what you add now. chidori made it on \(newest)."
    #expect(CatalogBackupText.notice(status) == text)
    #expect(CatalogBackupText.failures(status) == text)
    (status.lastBackup, status.iCloud.lastCopy) = (time, time - 86_400)
    #expect(CatalogBackupText.notice(status) == text)

    status.lastBackup = nil
    status.iCloud = ICloudCopyStatus()
    #expect(CatalogBackupText.notice(status)
        == "The catalog is damaged. Restore the newest backup before you go on, because it won't have what you add now.")
}

@Test func theMessageSaysWhyTheBackupsAreNotShown() throws {
    let status = CatalogBackupStatus(folder: try backupFolder(), isCatalogDamaged: true)
    func text(_ problem: CatalogBackupError?, showsICloudCopy: Bool = false, missesICloud: Bool = false) -> String? {
        CatalogBackupText.notShown(
            NewestBackup(path: showsICloudCopy ? "/copy" : nil, folderProblem: problem, mayMissICloudCopy: missesICloud), status)
    }
    #expect(text(.notConnected) == "The volume “server/share” with the backups wasn't mounted. Mount it in Finder, then try again.")
    #expect(text(.folderMissing)
        == "“server/share/some/Folder” wasn't there. It may have been renamed, moved or deleted.")
    #expect(text(.tookTooLong) == "The volume “server/share” with the backups didn't answer. Try again later.")
    #expect(text(.noPermission) == "chidori has no permission to open “server/share/some/Folder”. Open it in Finder yourself.")
    #expect(text(.nasFailed) == "“server/share/some/Folder” couldn't be read. Check it in Finder.")
    #expect(text(nil) == "No backup was found.")
    #expect(text(.notConnected, showsICloudCopy: true)
        == "The volume “server/share” with the backups wasn't mounted. Finder shows the newest copy in iCloud Drive instead, but the volume can have a newer one.")
    #expect(text(nil, showsICloudCopy: true) == nil)
    let iCloud = "iCloud Drive couldn't be read. A newer copy can be in its folder “Chidori Backups”."
    #expect(text(nil, missesICloud: true) == iCloud)
    #expect(text(.tookTooLong, missesICloud: true)?.hasSuffix("Try again later. \(iCloud)") == true)
}

#if DEBUG
@MainActor
func isBackUpNowInMenuEnabled(_ model: AppModel) throws -> Bool {
    let menu = NSHostingMenu(rootView: LibraryMenuItems(model: model))
    menu.update()
    return try #require(menu.items.first { $0.title == "Back Up Now" }).isEnabled
}

/// The settings show their button only with somewhere to back up. The menu's item is always
/// there, and gray instead.
@MainActor
@Test func theMenuBacksUpExactlyWhenTheSettingsDo() throws {
    let folder = CatalogBackupStatus(folder: PreviewFixtures.backupFolder)
    let iCloud = CatalogBackupStatus(folder: nil, iCloud: ICloudCopyStatus(isOn: true))
    let cases: [(status: CatalogBackupStatus?, isRunning: Bool, hasLibrary: Bool, isAvailable: Bool)] = [
        (folder, false, true, true),
        (iCloud, false, true, true),
        (CatalogBackupStatus(folder: nil), false, true, false),
        (CatalogBackupStatus(folder: PreviewFixtures.backupFolder, isFolderOff: true), false, true, false),
        (folder, true, true, false),
        (folder, false, false, false),
        (CatalogBackupStatus(folder: PreviewFixtures.backupFolder, isCatalogDamaged: true), false, true, false),
        (nil, false, true, false),
    ]
    for (index, given) in cases.enumerated() {
        let model = PreviewFixtures.makeModel()
        model.catalogBackupStatus = given.status
        model.isBackingUpCatalog = given.isRunning
        if !given.hasLibrary {
            model.libraryState = .noRootFolder
        }
        let settings = OffscreenWindow(BackupSettings(model: model))
        defer { settings.close() }
        #expect((settings.isButtonEnabled("Back Up Now") ?? false) == given.isAvailable, "settings, case \(index)")
        #expect(try isBackUpNowInMenuEnabled(model) == given.isAvailable, "menu, case \(index)")
    }
}

/// The window reads the state of the backups only after a while, or when the settings open.
@MainActor
@Test(arguments: [true, false])
func theMenuKnowsRightAfterLaunchWhetherThereIsABackupFolder(hasFolder: Bool) async throws {
    let app = try BackupApp(hasFolder: hasFolder)
    defer { app.remove() }
    await app.model.start()
    #expect(app.model.catalogBackupStatus == nil)
    #expect(try isBackUpNowInMenuEnabled(app.model) == hasFolder)
}

extension WindowTests {
    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func backUpNowInTheMenuMakesABackupAndSaysSo(isOverdue: Bool) async throws {
        let backups = try BackupApp()
        defer { backups.remove() }
        if isOverdue {
            backups.settings.saveHistory(CatalogBackupHistory(lastBackup: Date(timeIntervalSince1970: 1_799_000_000)))
        }
        // Without the daily backup, which would come in between.
        let model = AppModel(
            openEnvironment: { [open = backups.model.openEnvironment] in try open {} }, scheduledRescansEnabled: false,
            catalogBackupLaunchDelay: .seconds(86_400)
        )
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let app = await HostedApp(model)
        defer { app.close() }
        let launched = LaunchedApp(model)
        defer { launched.quit() }
        await waitUntil { model.isCatalogOpen }
        _ = await announcements.said(in: app)

        func backUp() async throws -> [String] {
            let menu = NSHostingMenu(rootView: LibraryMenuItems(model: model))
            menu.update()
            let item = try #require(menu.items.first { $0.title == "Back Up Now" })
            try #require(item.isEnabled)
            #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
            var said: [String] = []
            await waitUntil {
                said += announcements.said()
                return !said.isEmpty
            }
            return await said + announcements.said(in: app)
        }
        if isOverdue {
            // Then the message is about the last backup, with the same reason in other words.
            backups.files.setFailure(.nasFull)
            let said = try await backUp()
            let notice = try #require(model.catalogBackupNotice)
            #expect(notice.hasPrefix("The last backup of your catalog in the folder is from "))
            #expect(notice.contains("There isn't enough space on the NAS."))
            #expect(said == ["Problem: \(notice)"])
            #expect(model.problems.detailsRequest != nil, "I see what my command did")
            return
        }
        #expect(try await backUp() == ["The catalog is backed up."])
        #expect(backups.backupCount() == 1)
        #expect(model.problems.detailsRequest == nil)

        // The window also says the problem when it comes. The second time
        // it is there already, and only the result says that nothing changed.
        backups.files.setFailure(.nasFull)
        let failure = "The catalog couldn't be backed up. There isn't enough space on the NAS. Free some space, then try again."
        for _ in 1...2 {
            #expect(try await backUp() == ["Problem: \(failure)"])
            #expect(model.catalogBackupNotice == failure)
        }
    }
}

private let everyFailure: [CatalogBackupError] = [
    .notConnected, .folderMissing, .folderInsideLibrary, .tookTooLong, .noPermission, .nasFull, .nasFailed,
    .copyDamaged, .macFull, .catalogNotCopied,
]

extension WindowTests {
    /// Also if the last backup is from just now, when a NAS that is away is no problem yet.
    @Test(.timeLimit(.minutes(5)), arguments: everyFailure)
    func theDetailsSayWhyMyBackupFailedUntilTheNextOne(failure: CatalogBackupError) async throws {
        let app = try BackupApp()
        defer { app.remove() }
        let model = app.model
        await model.start()
        await model.catalogCheck?.value
        try #require(await model.backUpCatalog())
        func inDetails() -> String? { model.libraryProblems(in: model.currentSnapshot).backups }
        #expect(inDetails() == nil)

        app.files.setFailure(failure)
        await model.backUpCatalogFromMenu()
        #expect(model.problems.detailsRequest != nil)
        let status = try #require(model.catalogBackupStatus)
        try #require(status.failure == failure && !status.isOverdue)
        let reason = CatalogBackupText.failureText(failure, status)
        #expect(inDetails() == reason)
        // The window looks at the backups every few minutes.
        await model.refreshCatalogBackupStatus()
        #expect(inDetails() == reason)
        await model.backUpCatalogFromMenu()
        #expect(inDetails() == reason, "the next attempt failed too")

        // chidori leaves out a folder that has its daily backup, so that says nothing about it.
        await model.backUpCatalog(onlyWhereDue: true)
        #expect(inDetails() == reason, "nothing tried the folder")
        // This makes the first copy there, and only there.
        await model.setCopiesBackupsToICloud(true)
        #expect(model.catalogBackupStatus?.iCloud.lastCopy != nil)
        #expect(inDetails() == reason, "only iCloud Drive was tried")
        await model.setCopiesBackupsToICloud(false)
        // Once the next one is due, chidori's own attempt takes its place.
        app.settings.saveHistory(CatalogBackupHistory(lastBackup: Date(timeIntervalSince1970: 1_799_900_000)))
        await model.backUpCatalog(onlyWhereDue: true)
        #expect(inDetails() == (failure == .notConnected ? nil : reason))
        await model.backUpCatalogFromMenu()
        #expect(inDetails() == reason)
        model.problems.detailsRequest = nil
        app.files.setFailure(nil)
        await model.backUpCatalogFromMenu()
        #expect(inDetails() == nil)
        #expect(model.problems.detailsRequest == nil)
    }

    @Test(.timeLimit(.minutes(5))) func theDetailsSayWhyMyCopyToICloudFailed() async throws {
        let app = try BackupApp()
        defer { app.remove() }
        let model = app.model
        await model.start()
        await model.catalogCheck?.value
        await model.setCopiesBackupsToICloud(true)
        #expect(model.libraryProblems(in: model.currentSnapshot).backups == nil)
        app.iCloud.isSignedIn = false
        await model.backUpCatalogFromMenu()
        #expect(model.problems.detailsRequest != nil)
        #expect(model.libraryProblems(in: model.currentSnapshot).backups
            == model.catalogBackupStatus.flatMap(CatalogBackupText.failures))
        // The other reasons, which this Mac can't have in a test.
        let errors: [ICloudCopyError] = [.unavailable, .noPermission, .macFull, .catalog(.catalogNotCopied), .failed]
        for error in errors {
            let status = CatalogBackupStatus(
                folder: PreviewFixtures.backupFolder, lastBackup: .now, iCloud: ICloudCopyStatus(isOn: true, lastCopy: .now, failure: error))
            model.catalogBackupStatus = status
            #expect(model.libraryProblems(in: model.currentSnapshot).backups == CatalogBackupText.failures(status))
        }
    }

    /// VoiceOver says it at once, and the details have it when the window is back.
    @Test(.timeLimit(.minutes(5))) func myBackupWithoutTheWindowFailsForAReasonThatIsNoProblemYet() async throws {
        let backups = try BackupApp()
        defer { backups.remove() }
        let model = AppModel(
            openEnvironment: { [open = backups.model.openEnvironment] in try open {} }, scheduledRescansEnabled: false,
            catalogBackupLaunchDelay: .seconds(86_400)
        )
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let app = await HostedApp(model)
        let launched = LaunchedApp(model)
        defer { launched.quit() }
        await waitUntil { model.isCatalogOpen && model.hasLibrary }
        #expect(await model.backUpCatalog())
        app.closeForGood()
        await waitUntilMainThreadIsIdle()
        _ = await announcements.said(in: app)

        backups.files.setFailure(.notConnected)
        await model.backUpCatalogFromMenu()
        let status = try #require(model.catalogBackupStatus)
        let reason = CatalogBackupText.failureText(.notConnected, status)
        #expect(await announcements.said(in: app) == ["Problem: \(reason)"])
        let next = await HostedApp(model)
        defer { next.closeForGood() }
        #expect(await announcements.said(in: next) == [])
        #expect(model.libraryProblems(in: model.currentSnapshot).backups == reason)
    }
}

/// The same words, and the same buttons in the same order.
@MainActor
@Test func settingsShowADamagedCatalogAsTheWindowDoes() throws {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus(
        folder: PreviewFixtures.backupFolder, lastBackup: Date(timeIntervalSince1970: 1_700_000_000), isCatalogDamaged: true)
    model.backupsNotShown = "No backup was found."
    let messages = OffscreenWindow(LibraryMessages(model: model, snapshot: try #require(model.currentSnapshot)))
    defer { messages.close() }
    let settings = OffscreenWindow(BackupSettings(model: model))
    defer { settings.close() }

    let text = "Urgent: \(try #require(model.catalogBackupNotice))"
    #expect(messages.spokenNames(.staticText) == [text])
    let names = settings.spokenNames(.staticText)
    #expect(names.contains(text), "\(names)")
    #expect(!names.contains("No backup was found."), "not a second time")
    #expect(settings.spokenNames(.button).filter(restoreButtons.contains) == restoreButtons)
}

extension WindowTests {
    /// The window would say it only once it is back.
    @Test(.timeLimit(.minutes(5))) func backUpNowWithoutTheWindowSaysAtOnceThatItWorked() async throws {
        let backups = try BackupApp()
        defer { backups.remove() }
        let model = backups.model
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        await model.start()
        let app = await HostedApp(model)
        app.closeForGood()
        _ = await announcements.said(in: app)
        await model.backUpCatalogFromMenu()
        #expect(await announcements.said(in: app) == [CatalogBackupText.backedUp])
        let next = await HostedApp(model)
        defer { next.closeForGood() }
        #expect(await announcements.said(in: next) == [])
    }

    /// What can answer while the window is closed. With an overdue backup, the window has the
    /// same reason in other words.
    enum AnswerWithoutWindow: CaseIterable {
        case menu, menuWhenOverdue, settings, iCloudInSettings
    }

    @Test(.timeLimit(.minutes(5)), arguments: AnswerWithoutWindow.allCases)
    func whyABackupFailedWithoutTheWindowIsSaidOnce(answer: AnswerWithoutWindow) async throws {
        let backups = try BackupApp()
        defer { backups.remove() }
        let model = backups.model
        if answer == .menuWhenOverdue {
            backups.settings.saveHistory(CatalogBackupHistory(lastBackup: Date(timeIntervalSince1970: 1_799_000_000)))
        }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        await model.start()
        await model.refreshCatalogBackupStatus()
        let app = await HostedApp(model)
        app.closeForGood()
        _ = await announcements.said(in: app)
        let settings = OffscreenWindow(BackupSettings(model: model))
        defer { settings.close() }

        if answer == .iCloudInSettings {
            backups.iCloud.isSignedIn = false
            try #require(settings.pressCheckBox("Back up to iCloud Drive"))
        } else {
            backups.files.setFailure(.nasFull)
            if answer == .settings {
                #expect(settings.pressButton("Back Up Now"))
            } else {
                await model.backUpCatalogFromMenu()
            }
        }
        var said: [String] = []
        await waitUntil {
            said += announcements.said()
            return !said.isEmpty
        }
        let status = try #require(model.catalogBackupStatus)
        let reason = answer == .iCloudInSettings
            ? try #require(CatalogBackupText.iCloudProblem(status.iCloud)) : CatalogBackupText.failureText(.nasFull, status)
        #expect(said == ["Problem: \(reason)"])
        try #require(!model.catalogBackupProblems.isEmpty)

        let next = await HostedApp(model)
        defer { next.closeForGood() }
        #expect(await announcements.said(in: next) == [])
    }

    @Test(.timeLimit(.minutes(5))) func voiceOverSaysOnlyWhyTheBackupsAreNotShown() async throws {
        let backups = try BackupApp()
        defer { backups.remove() }
        // Without the daily backup, which would come in between.
        let model = AppModel(
            openEnvironment: { [open = backups.model.openEnvironment] in try open {} }, scheduledRescansEnabled: false,
            catalogBackupLaunchDelay: .seconds(86_400)
        )
        var shown: [String] = []
        model.showFileInFinder = { shown.append($0) }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let app = await HostedApp(model)
        defer { app.close() }
        let launched = LaunchedApp(model)
        defer { launched.quit() }
        await waitUntil { model.isCatalogOpen && model.hasLibrary }
        // It would find that this catalog is fine.
        await model.catalogCheck?.value
        model.catalogBackupStatus = CatalogBackupStatus(folder: PreviewFixtures.backupFolder, isCatalogDamaged: true)
        #expect(await announcements.said(in: app).joined().hasPrefix("Urgent: The catalog is damaged."))

        func show() async throws {
            let button = try #require(try app.element("AXButton", "Show Backups in Finder"))
            _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
        }
        for _ in 1...2 {
            try await show()
            var said: [String] = []
            await waitUntil {
                said += announcements.said()
                return !said.isEmpty
            }
            #expect(await said + announcements.said(in: app) == ["Problem: No backup was found."])
        }

        #expect(await model.backUpCatalog())
        model.catalogBackupStatus?.isCatalogDamaged = true
        _ = await announcements.said(in: app)
        try await show()
        await waitUntil { shown.count == 1 && !model.isLookingForBackups }
        #expect(model.backupsNotShown == nil)
        #expect(await announcements.said(in: app) == [])
    }

    /// Both windows say it, and VoiceOver says it once.
    @Test(.timeLimit(.minutes(5))) func aBackupFromTheSettingsThatFindsDamageIsUrgent() async throws {
        let backups = try BackupApp(copier: DamagedCatalogCopier())
        defer { backups.remove() }
        let model = AppModel(
            openEnvironment: { [open = backups.model.openEnvironment] in try open {} }, scheduledRescansEnabled: false,
            catalogBackupLaunchDelay: .seconds(86_400)
        )
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let app = await HostedApp(model)
        defer { app.close() }
        let launched = LaunchedApp(model)
        defer { launched.quit() }
        await waitUntil { model.isCatalogOpen && model.hasLibrary }
        await model.refreshCatalogBackupStatus()
        _ = await announcements.said(in: app)
        let settings = OffscreenWindow(CatalogBackupButton(model: model))
        defer { settings.close() }

        #expect(settings.pressButton("Back Up Now"))
        await waitUntil { model.catalogBackupStatus?.isCatalogDamaged == true && !model.isBackingUpCatalog }
        let danger = "Urgent: \(CatalogBackupText.damaged(try #require(model.catalogBackupStatus)))"
        #expect(await announcements.said(in: app) == [danger])
        #expect(await model.backUpCatalogNow() == danger, "also without the main window")
    }

    enum ICloudTrouble: CaseIterable {
        case findsDamage, meetsKnownDamage, iCloudIsOff
    }

    /// Both windows can say it, and VoiceOver says it once.
    @Test(.timeLimit(.minutes(5)), arguments: ICloudTrouble.allCases)
    func turningOnICloudSaysOnceWhyItFailed(trouble: ICloudTrouble) async throws {
        let backups = try BackupApp(copier: trouble == .iCloudIsOff ? nil : DamagedCatalogCopier())
        defer { backups.remove() }
        backups.iCloud.isSignedIn = trouble != .iCloudIsOff
        let model = AppModel(
            openEnvironment: { [open = backups.model.openEnvironment] in try open {} }, scheduledRescansEnabled: false,
            catalogBackupLaunchDelay: .seconds(86_400)
        )
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let app = await HostedApp(model)
        defer { app.close() }
        let launched = LaunchedApp(model)
        defer { launched.quit() }
        await waitUntil { model.isCatalogOpen && model.hasLibrary }
        if trouble == .meetsKnownDamage {
            await model.backUpCatalog()
            try #require(model.isCatalogDamaged)
        } else {
            await model.refreshCatalogBackupStatus()
        }
        _ = await announcements.said(in: app)
        let settings = OffscreenWindow(BackupSettings(model: model))
        defer { settings.close() }

        Announcement.post("Sorted by capture date")
        let before = model.newestCatalogBackup?.task
        try #require(settings.pressCheckBox("Back up to iCloud Drive"))
        await waitUntil { model.newestCatalogBackup?.task != before && !model.isBackingUpCatalog }
        let status = try #require(model.catalogBackupStatus)
        let expected = trouble == .iCloudIsOff
            ? "Problem: \(try #require(CatalogBackupText.iCloudProblem(status.iCloud)))"
            : "Urgent: \(CatalogBackupText.damaged(status))"
        #expect(await announcements.said(in: app) == [trouble == .iCloudIsOff
            ? "Sorted by capture date. \(expected)" : "\(expected) Sorted by capture date."])
        #expect(await model.setCopiesBackupsToICloud(true) == expected, "also without the main window")
    }
}

/// Each place also offers the picker once, by the name that is on the button, so
/// that "Click Choose Backup Folder" works with Voice Control.
@MainActor
@Test func aRefusalHidesNoWarningAboutBackups() throws {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = PreviewFixtures.overdueCatalogBackupStatus
    model.backupFolderError = .notOnNAS
    let notice = try #require(model.catalogBackupNotice)
    let refusal = BackupFolderActionError.notOnNAS.userMessage
    let bar = OffscreenWindow(LibraryMessages(
        model: model, snapshot: try #require(model.currentSnapshot)
    ))
    defer { bar.close() }
    let details = OffscreenWindow(LibraryDetails(
        model: model, snapshot: try #require(model.currentSnapshot)
    ) { _ in })
    defer { details.close() }
    let settings = OffscreenWindow(BackupSettings(model: model))
    defer { settings.close() }

    #expect(notice != refusal)
    // One is about what I just did, the other about the library.
    #expect(bar.spokenNames(.staticText) == ["Problem: \(refusal)"])
    #expect(details.spokenNames(.staticText).contains("Problem: \(notice)"))
    #expect(settings.spokenNames(.staticText).filter { ["Problem: \(notice)", "Problem: \(refusal)"].contains($0) }.count == 2)
    for window in [bar, details, settings] {
        #expect(window.spokenNames(.button).filter { $0.contains("Backup Folder") } == ["Choose Backup Folder…"])
    }

    // What the advice names is there without a refusal too.
    model.backupFolderError = nil
    #expect(bar.spokenNames(.staticText) == [])
    #expect(details.spokenNames(.button).contains("Choose Backup Folder…"))
}
#endif

private func backupFolder() throws -> FolderLocation {
    FolderLocation(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "server", share: "share")),
        relativePath: try RelativePath("some/Folder")
    )
}

@Test func aNASThatIsOnlyAwayForAWhileIsNotReported() throws {
    let folder = try backupFolder()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(CatalogBackupText.notice(CatalogBackupStatus(folder: folder, lastBackup: now)) == nil)
    #expect(CatalogBackupText.notice(CatalogBackupStatus(folder: folder, lastBackup: now, failure: .notConnected)) == nil)
    #expect(CatalogBackupText.notice(CatalogBackupStatus(folder: folder, lastBackup: now, failure: .nasFull))
        == "The catalog couldn't be backed up. There isn't enough space on the NAS. Free some space, then try again.")
}

/// A share that isn't connected and a folder that was moved need different steps.
@Test func aMissingFolderIsNotMistakenForAMissingShare() throws {
    let folder = try backupFolder()
    #expect(CatalogBackupText.notice(CatalogBackupStatus(folder: folder, failure: .folderMissing))
        == "The catalog couldn't be backed up. The NAS share “server/share” is connected, but “server/share/some/Folder” isn't there. It may have been renamed, moved or deleted. Put it back or choose another folder.")
}

@Test func missingBackupsAreReportedWithTheReason() throws {
    let folder = try backupFolder()
    let last = Date(timeIntervalSince1970: 1_800_000_000)
    let overdue = try #require(CatalogBackupText.notice(
        CatalogBackupStatus(folder: folder, lastBackup: last, isOverdue: true, failure: .notConnected)
    ))
    #expect(overdue.hasPrefix("The last backup of your catalog in the folder is from "))
    #expect(overdue.contains("2027"))
    #expect(overdue.contains("The NAS share “server/share” isn't connected. Connect it in Finder"))
    // A share that was renamed on the NAS never comes back under its old name.
    #expect(overdue.contains("choose another folder"))
    #expect(CatalogBackupText.notice(CatalogBackupStatus(folder: folder, isOverdue: true))
        == "Your catalog has not been backed up to the chosen folder yet.")
}

@Test func theFolderIsShownAsItIsSpelledOnTheNAS() throws {
    let store = UserDefaultsCatalogBackupSettingsStore(
        defaults: try #require(MemoryDefaults(suiteName: nil))
    )
    let share = try #require(VolumeIdentity(networkServer: "Server.local", share: "Some Share"))
    store.saveFolder(FolderLocation(volumeIdentity: share, relativePath: try RelativePath("My Backups/Chidori")))

    // Also after chidori was opened again.
    let folder = try #require(store.loadFolder())
    #expect(CatalogBackupText.folder(folder) == "Server.local/Some Share/My Backups/Chidori")
    #expect(folder.volumeIdentity == share)
    #expect(CatalogBackupText.failureText(.notConnected, CatalogBackupStatus(folder: folder))
        .contains("“Server.local/Some Share”"))
}

@Test func theFolderAndTheLastBackupAreRememberedInTheSettings() throws {
    let defaults = try #require(MemoryDefaults(suiteName: nil))
    let store = UserDefaultsCatalogBackupSettingsStore(defaults: defaults)
    #expect(store.loadFolder() == nil)
    #expect(store.loadHistory() == CatalogBackupHistory())
    let history = CatalogBackupHistory(
        lastBackup: Date(timeIntervalSince1970: 1_800_000_000),
        folderChosen: Date(timeIntervalSince1970: 1_700_000_000), workAtBackup: 77
    )

    store.saveFolder(try backupFolder())
    store.saveHistory(history)
    #expect(store.loadDamagedCatalog() == nil)
    store.saveDamagedCatalog(7)
    #expect(!store.loadHadLibrary())
    store.saveHadLibrary()
    #expect(store.loadWork() == CatalogWork())
    let work = CatalogWork(
        photoCount: 1_234, lastChange: Date(timeIntervalSince1970: 1_800_000_500), catalogFileID: 12_345_678_901)
    store.saveWork(work)

    let reopened = UserDefaultsCatalogBackupSettingsStore(defaults: defaults)
    #expect(try reopened.loadFolder() == backupFolder())
    #expect(reopened.loadFolder()?.relativePath.displayPath == "some/Folder")
    #expect(reopened.loadHistory() == history)
    #expect(reopened.loadDamagedCatalog() == 7)
    #expect(reopened.loadHadLibrary())
    #expect(reopened.loadWork() == work)
    reopened.saveDamagedCatalog(nil)
    #expect(store.loadDamagedCatalog() == nil)
}

// MARK: - After a launch

/// The check that begins then is held up, so only the one before can have said so.
@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [(7, true), (7, false), (6, false)] as [(UInt64, Bool)])
func damageFoundBeforeIsKnownAsSoonAsTheLibraryIsThere(damagedFile: UInt64, isStillDamaged: Bool) async throws {
    let gate = AppTestGate()
    defer { gate.open() }
    let app = try BackupApp(
        copier: DamagedCatalogCopier(check: isStillDamaged ? .catalogDamaged : nil, gate: gate),
        damagedCatalog: damagedFile)
    defer { app.remove() }
    let model = app.model
    #expect(!model.isCatalogDamaged)
    await model.start()

    #expect(model.isCatalogOpen && model.hasLibrary, "it opens all the same")
    #expect(model.isCatalogDamaged == (damagedFile == 7), "a restored catalog is another file")
    #expect(model.catalogBackupNotice?.hasPrefix("The catalog is damaged.") == (damagedFile == 7 ? true : nil))
    gate.open()
    await model.catalogCheck?.value
    #expect(model.isCatalogDamaged == isStillDamaged)
    #expect(app.files.callCount == 0, "no backup was made for this")
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [nil, .catalogNotCopied, .catalogDamaged] as [CatalogBackupError?])
func theCheckAfterTheLaunchShowsOnlyDamage(finding: CatalogBackupError?) async throws {
    let app = try BackupApp(hasFolder: false, copier: DamagedCatalogCopier(check: finding))
    defer { app.remove() }
    await app.model.start()
    try await #require(app.model.catalogCheck).value

    #expect(app.model.isCatalogDamaged == (finding == .catalogDamaged))
    // Everything else about backups can wait until the first photos are there.
    #expect((app.model.catalogBackupStatus == nil) == (finding != .catalogDamaged))
}

#if DEBUG
extension WindowTests {
    /// Also if the library couldn't be read, and if only the settings are open.
    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func damageFoundAfterTheLaunchIsSaidInEveryWindow(isInSettings: Bool) async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        let app = try BackupApp(copier: DamagedCatalogCopier(check: .catalogDamaged, gate: gate))
        defer { app.remove() }
        let model = app.model
        await model.start()
        model.libraryState = .failed(.catalogReadFailed)
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let window = isInSettings ? OffscreenWindow(BackupSettings(model: model)) : OffscreenWindow(AppShellView(model: model))
        defer { window.close() }
        #expect(!window.spokenNames(.staticText).contains { $0.contains("damaged") })
        #expect(announcements.said() == [])

        gate.open()
        try await #require(model.catalogCheck).value
        let status = try #require(model.catalogBackupStatus)
        let danger = "Urgent: \(CatalogBackupText.damaged(status))"
        // In place of the library, nobody can go on.
        let shown = isInSettings ? danger : "Urgent: \(CatalogBackupText.startupMessage(.catalogDamaged, status))"
        var said: [String] = []
        await waitUntil {
            said += announcements.said()
            return !said.isEmpty && window.spokenNames(.staticText).contains(shown)
        }
        #expect(said == [danger])
        #expect(window.spokenNames(.button).filter(restoreButtons.contains) == restoreButtons)
    }
}
#endif

// MARK: - iCloud Drive

private let iCloudFolder = "icloud/\(SystemICloudCopyStore.folderName)"

@MainActor
@Test func turningOnICloudMakesTheFirstCopyAtOnce() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    let model = app.model
    await model.start()
    await model.backUpCatalog()

    await model.setCopiesBackupsToICloud(true)

    #expect(app.backupCount(in: iCloudFolder) == 1)
    // The NAS already has today's backup.
    #expect(app.backupCount() == 1)
    #expect(model.catalogBackupStatus?.iCloud.isOn == true)
    #expect(model.catalogBackupNotice == nil)
    #expect(await model.backUpCatalogNow() == "The catalog is backed up.")
    #expect(app.backupCount(in: iCloudFolder) == 2)
    #expect(app.backupCount() == 2)

    #expect(await model.setCopiesBackupsToICloud(false) == "Copies that are already in iCloud Drive stay.")
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(model.catalogBackupStatus?.iCloud == ICloudCopyStatus(lastCopy: time, lastCopyDuration: 0))
    #expect(app.backupCount(in: iCloudFolder) == 2)
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func settingsOfferICloudDriveAndSayWhenItIsOff() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    let model = app.model
    await model.start()
    await model.refreshCatalogBackupStatus()
    let window = OffscreenWindow(BackupSettings(model: model))
    defer { window.close() }
    #expect(window.spokenNames(.checkBox) == ["Back up to a folder on the volume", "Back up to iCloud Drive"])

    app.iCloud.isSignedIn = false
    let failure = await model.setCopiesBackupsToICloud(true)

    let reason = "The catalog couldn't be copied to iCloud Drive. iCloud Drive is off on this Mac. Turn it on in System Settings, or turn off the backup to iCloud Drive in chidori's Settings."
    try #require(model.catalogBackupNotice == reason)
    #expect(failure == "Problem: \(reason)")
    await waitUntil { window.spokenNames(.staticText).first == "Problem: \(reason)" }
    #expect(window.spokenNames(.staticText).first == "Problem: \(reason)")
    #expect(app.backupCount() == 1)
    #expect(await model.backUpCatalogNow() == "Problem: \(reason)")
}

@Test func iCloudIsReportedNextToTheNAS() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func notice(_ iCloud: ICloudCopyStatus, folder: FolderLocation?, failure: CatalogBackupError? = nil) -> String? {
        CatalogBackupText.notice(
            CatalogBackupStatus(folder: folder, lastBackup: now, failure: failure, iCloud: iCloud)
        )
    }
    let folder = try backupFolder()
    // A Mac that is offline for a while is normal.
    #expect(notice(ICloudCopyStatus(isOn: true, lastCopy: now, upload: .waiting), folder: folder) == nil)
    #expect(notice(ICloudCopyStatus(isOn: true, lastCopy: now, upload: .iCloudFull), folder: folder)?
        .contains("your iCloud storage is full") == true)
    #expect(notice(ICloudCopyStatus(isOn: true, lastCopy: now, upload: .waiting, isOverdue: true), folder: folder)
        == "No copy of your catalog has been uploaded to iCloud yet. Check in Finder whether iCloud Drive is up to date.")
    // One place never hides the other.
    let both = try #require(notice(ICloudCopyStatus(isOn: true, failure: .noPermission), folder: folder, failure: .nasFull))
    #expect(both.contains("enough space on the NAS") && both.contains("couldn't be copied to iCloud Drive"))
    // iCloud Drive alone is a choice.
    #expect(notice(ICloudCopyStatus(isOn: true, lastCopy: now, upload: .done), folder: nil) == nil)
}

@Test func theICloudCopiesAreRememberedInTheSettings() throws {
    let defaults = try #require(MemoryDefaults(suiteName: nil))
    let store = UserDefaultsCatalogBackupSettingsStore(defaults: defaults)
    #expect(!store.loadICloudCopies().isOn)
    let history = ICloudCopyHistory(
        turnedOn: Date(timeIntervalSince1970: 1_700_000_000),
        lastCopy: Date(timeIntervalSince1970: 1_800_000_000),
        lastUploaded: Date(timeIntervalSince1970: 1_790_000_000),
        waitingSince: Date(timeIntervalSince1970: 1_795_000_000), workAtCopy: 78
    )

    store.saveICloudCopies(history)
    #expect(UserDefaultsCatalogBackupSettingsStore(defaults: defaults).loadICloudCopies() == history)

    store.saveICloudCopies(ICloudCopyHistory())
    #expect(!store.loadICloudCopies().isOn)
}

// MARK: - The switches

@MainActor
@Test func switchingTheFolderOffKeepsItsBackupsAndSwitchingItOnGoesOn() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    let model = app.model
    await model.start()
    #expect(await model.backUpCatalog())

    #expect(await model.setBacksUpToFolder(false) == "Backups that are already in the folder stay.")
    #expect(model.catalogBackupStatus?.isFolderOn == false)
    #expect(model.catalogBackupNotice == CatalogBackupText.bothOff)
    #expect(!model.canBackUpCatalog)
    #expect(await model.backUpCatalogNow() == nil)
    #expect(app.backupCount() == 1)

    // Today's backup is there.
    #expect(await model.setBacksUpToFolder(true) == nil)
    #expect(model.catalogBackupNotice == nil)
    #expect(app.backupCount() == 1)

    await model.setBacksUpToFolder(false)
    app.settings.saveHistory(CatalogBackupHistory(
        lastBackup: Date(timeIntervalSince1970: 1_799_000_000), timeLeftWhileOff: 0))
    await model.setBacksUpToFolder(true)
    #expect(app.backupCount() == 2)

    await model.setBacksUpToFolder(false)
    app.settings.saveHistory(CatalogBackupHistory(timeLeftWhileOff: 0))
    app.files.setFailure(.nasFull)
    #expect(await model.setBacksUpToFolder(true)
        == "Problem: The catalog couldn't be backed up. There isn't enough space on the NAS. Free some space, then try again.")
}

/// It is about a folder that nobody wants to use now.
@MainActor
@Test func switchingTheFolderOffDropsARefusedChoice() async throws {
    let app = try BackupApp(picking: "/mac")
    defer { app.remove() }
    await app.model.start()
    await app.model.chooseBackupFolder()
    try #require(app.model.backupFolderError != nil)
    await app.model.setBacksUpToFolder(false)
    #expect(app.model.backupFolderError == nil)
}

/// Copies were off for less than a day, so none is made that would show it.
@MainActor
@Test func turningICloudOnAgainSaysAtOnceThatItCannotBeUsed() async throws {
    let app = try BackupApp(hasFolder: false)
    defer { app.remove() }
    let model = app.model
    await model.start()
    await model.setCopiesBackupsToICloud(true)
    await model.setCopiesBackupsToICloud(false)
    app.iCloud.isSignedIn = false
    let news = await model.setCopiesBackupsToICloud(true)
    #expect(news?.contains("iCloud Drive is off on this Mac.") == true)
    #expect(app.backupCount(in: iCloudFolder) == 1)
}

/// With the folder as well, there is a backup whatever becomes of the upload.
@MainActor
@Test func backUpNowSaysThatACopyInICloudDriveAloneIsNotUploadedYet() async throws {
    let app = try BackupApp(hasFolder: false)
    defer { app.remove() }
    let model = app.model
    await model.start()
    await model.setCopiesBackupsToICloud(true)
    #expect(await model.backUpCatalogNow()
        == "The catalog is copied to iCloud Drive. macOS uploads the copy by itself.")
    await model.backUpCatalogFromMenu()
    #expect(model.problems.detailsRequest == nil, "nothing is wrong")
    #expect(app.backupCount(in: iCloudFolder) == 3)
}

/// The message about it is the one of the folder.
@MainActor
@Test func turningICloudOnSaysThatTheCatalogCannotBeCopied() async throws {
    let app = try BackupApp(copier: DamagedCatalogCopier(copying: .catalogNotCopied))
    defer { app.remove() }
    await app.model.start()
    let reason = "The catalog couldn't be backed up. The catalog couldn't be copied on this Mac. Reopen chidori, then try again."
    #expect(await app.model.setCopiesBackupsToICloud(true) == "Problem: \(reason)")
    #expect(app.model.catalogBackupNotice == reason, "said once")
}

#if DEBUG
/// The menu needs this before the window has read the state of the backups.
@MainActor
@Test func theMenuKnowsRightAfterLaunchThatTheFolderIsOff() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    app.settings.saveHistory(CatalogBackupHistory(timeLeftWhileOff: 0))
    await app.model.start()
    #expect(app.model.catalogBackupStatus == nil)
    #expect(try !isBackUpNowInMenuEnabled(app.model))
}

extension WindowTests {
    @Test(.timeLimit(.minutes(5))) func theSwitchAsksForAFolderIfThereIsNone() async throws {
        let app = try BackupApp(hasFolder: false)
        defer { app.remove() }
        let model = app.model
        await model.start()
        await model.catalogCheck?.value
        await model.refreshCatalogBackupStatus()
        let window = OffscreenWindow(BackupForm(model: model))
        defer { window.close() }
        func states() -> [Bool] { window.switches().map { $0.state == .on } }
        func clickFolder() throws { try #require(window.switches().first).performClick(nil) }
        try #require(states() == [false, false])

        // I cancel.
        try clickFolder()
        await waitUntil { app.picker.backupCallCount == 1 }
        await waitUntil { states() == [false, false] }
        #expect(states() == [false, false], "it shows what is so")
        #expect(app.backupCount() == 0)

        app.picker.backupFolder = URL(fileURLWithPath: "/nas/backups", isDirectory: true)
        try clickFolder()
        await waitUntil { model.catalogBackupStatus?.lastBackup != nil }
        await waitUntil { states() == [true, false] }
        #expect(states() == [true, false])
        #expect(app.backupCount() == 1)

        try clickFolder()
        await waitUntil { model.catalogBackupStatus?.isFolderOn == false }
        await waitUntil { states() == [false, false] }
        #expect(states() == [false, false])
        #expect(app.backupCount() == 1)
    }
}
#endif

/// What chidori 0.1.27 wrote, by its own names.
private func settingsOf0_1_27() throws -> MemoryDefaults {
    let defaults = try #require(MemoryDefaults(suiteName: nil))
    defaults.set(["volume": "server/share", "path": "some/Folder"], forKey: "catalogBackupFolder")
    defaults.set(Date(timeIntervalSince1970: 1_800_000_000), forKey: "catalogBackupLastTime")
    defaults.set(Date(timeIntervalSince1970: 1_700_000_000), forKey: "catalogBackupFolderChosen")
    defaults.set(Date(timeIntervalSince1970: 1_700_000_100), forKey: "catalogBackupICloudTurnedOn")
    defaults.set(Date(timeIntervalSince1970: 1_800_000_010), forKey: "catalogBackupICloudLastTime")
    defaults.set(Date(timeIntervalSince1970: 1_790_000_000), forKey: "catalogBackupICloudLastUploaded")
    defaults.set(Date(timeIntervalSince1970: 1_800_000_010), forKey: "catalogBackupICloudWaitingSince")
    defaults.set(true, forKey: "catalogHadLibrary")
    return defaults
}

@Test func theSettingsOfTheVersionBeforeTheSwitchesAreTakenOver() throws {
    let store = UserDefaultsCatalogBackupSettingsStore(defaults: try settingsOf0_1_27())
    #expect(try store.loadFolder() == backupFolder())
    #expect(!store.loadHistory().isOff)
    // Nobody knows how long those took.
    #expect(store.loadHistory() == CatalogBackupHistory(
        lastBackup: Date(timeIntervalSince1970: 1_800_000_000), folderChosen: Date(timeIntervalSince1970: 1_700_000_000)))
    #expect(store.loadICloudCopies() == ICloudCopyHistory(
        turnedOn: Date(timeIntervalSince1970: 1_700_000_100), lastCopy: Date(timeIntervalSince1970: 1_800_000_010),
        lastUploaded: Date(timeIntervalSince1970: 1_790_000_000), waitingSince: Date(timeIntervalSince1970: 1_800_000_010)))
    #expect(store.loadHadLibrary() && store.rememberCatalog)
}

/// It reads the names above and knows no others.
@Test func anEarlierVersionStillFindsAFolderThatIsOff() throws {
    let defaults = try settingsOf0_1_27()
    let store = UserDefaultsCatalogBackupSettingsStore(defaults: defaults)
    var history = store.loadHistory()
    history.switchOff(at: Date(timeIntervalSince1970: 1_800_250_000))
    history.add(
        backupFrom: Date(timeIntervalSince1970: 1_800_100_000), took: 252, stepTimes: [.sending: 147, .readingBack: 100.5])
    store.saveHistory(history)
    var copies = store.loadICloudCopies()
    copies.add(copyFrom: Date(timeIntervalSince1970: 1_800_100_000), took: 2)
    copies.turnOff(at: Date(timeIntervalSince1970: 1_800_100_000))
    store.saveICloudCopies(copies)

    #expect(defaults.object(forKey: "catalogBackupFolder") as? [String: String]
        == ["volume": "server/share", "path": "some/Folder"])
    #expect(defaults.object(forKey: "catalogBackupLastTime") as? Date == Date(timeIntervalSince1970: 1_800_100_000))
    #expect(defaults.object(forKey: "catalogBackupICloudTurnedOn") == nil)

    let reopened = UserDefaultsCatalogBackupSettingsStore(defaults: defaults)
    #expect(reopened.loadHistory().isOff)
    #expect(reopened.loadHistory() == history)
    #expect(reopened.loadICloudCopies() == copies)
    #expect(reopened.rememberCatalog)

    // The earlier version made backups, and doesn't know how long they took.
    defaults.set(Date(timeIntervalSince1970: 1_800_200_000), forKey: "catalogBackupLastTime")
    defaults.set(Date(timeIntervalSince1970: 1_800_200_000), forKey: "catalogBackupICloudLastTime")
    #expect(reopened.loadHistory().duration == nil)
    #expect(reopened.loadHistory().stepTimes.isEmpty)
    #expect(reopened.loadICloudCopies().copyDuration == nil)
    history.switchOn(at: Date(timeIntervalSince1970: 1_800_300_000))
    store.saveHistory(history)
    #expect(!reopened.loadHistory().isOff)
}
