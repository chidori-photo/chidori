import Darwin
import Foundation
import Testing
import ChidoriDomain
import ChidoriFileSystem
import TestSupport
@testable import ChidoriPersistence
@testable import ChidoriServices

/// One use of the files of a backup.
enum BackupCall: Hashable, Sendable {
    case makeTemporaryFolder, removeTemporaryFolder, readTemporaryFile, temporaryFileSize
    case listFiles, write, read, rename, remove
}

/// The real files, with a chance to interfere before each call.
final class InterceptedBackupFiles: BackupFileStore, @unchecked Sendable {
    /// Gets the call and how many of that kind there have been, from 1. Throwing
    /// makes the call fail without doing anything.
    typealias Interception = @Sendable (BackupCall, Int) throws -> Void

    private let files: SystemBackupFileStore
    private let lock = NSLock()
    private var counts: [BackupCall: Int] = [:]
    private var interception: Interception?
    private var isGone = false
    private var ends: [BackupCall: Int64] = [:]

    init(files: SystemBackupFileStore) {
        self.files = files
    }

    func intercept(_ interception: Interception?) {
        lock.withLock {
            counts = [:]
            self.interception = interception
        }
    }

    /// From now on the volume's folder still exists, but isn't the NAS.
    func disconnect(_ isGone: Bool = true) {
        lock.withLock { self.isGone = isGone }
    }

    /// From now on these reads find the end of their file there, although it goes on. Nil for none.
    func endFiles(at end: Int64?, for calls: Set<BackupCall> = [.readTemporaryFile, .read]) {
        lock.withLock {
            for call in calls { ends[call] = end }
        }
    }

    private func untilEnd(_ data: Data, of call: BackupCall, from offset: Int64) -> Data {
        guard let end = lock.withLock({ ends[call] }) else { return data }
        return data.prefix(Int(max(0, end - offset)))
    }

    func count(of call: BackupCall) -> Int {
        lock.withLock { counts[call, default: 0] }
    }

    private func start(_ call: BackupCall) throws {
        let (interception, count) = lock.withLock {
            counts[call, default: 0] += 1
            return (self.interception, counts[call, default: 0])
        }
        try interception?(call, count)
    }

    private func current(_ folder: MountedBackupFolder) -> MountedBackupFolder {
        guard lock.withLock({ isGone }) else { return folder }
        let mount = VolumeMount(path: folder.mount.path, sessionID: folder.mount.sessionID &+ 1)
        return MountedBackupFolder(mount: mount, path: folder.path)
    }

    func makeTemporaryFolder() throws -> String {
        try start(.makeTemporaryFolder)
        return try files.makeTemporaryFolder()
    }

    func removeTemporaryFolder(atPath path: String) throws {
        try start(.removeTemporaryFolder)
        try files.removeTemporaryFolder(atPath: path)
    }

    func readTemporaryFile(atPath path: String, from offset: Int64, count: Int) throws -> Data {
        try start(.readTemporaryFile)
        let data = try files.readTemporaryFile(atPath: path, from: offset, count: count)
        return untilEnd(data, of: .readTemporaryFile, from: offset)
    }

    func temporaryFileSize(atPath path: String) throws -> Int64 {
        try start(.temporaryFileSize)
        return try files.temporaryFileSize(atPath: path)
    }

    func fileNames(in folder: MountedBackupFolder) throws -> [String] {
        try start(.listFiles)
        return try files.fileNames(in: current(folder))
    }

    func write(_ data: Data, to name: String, at offset: Int64, in folder: MountedBackupFolder) throws {
        try start(.write)
        try files.write(data, to: name, at: offset, in: current(folder))
    }

    func read(_ name: String, from offset: Int64, count: Int, in folder: MountedBackupFolder) throws -> Data {
        try start(.read)
        let data = try files.read(name, from: offset, count: count, in: current(folder))
        return untilEnd(data, of: .read, from: offset)
    }

    func rename(_ name: String, to newName: String, in folder: MountedBackupFolder) throws {
        try start(.rename)
        try files.rename(name, to: newName, in: current(folder))
    }

    func remove(_ name: String, in folder: MountedBackupFolder) throws {
        try start(.remove)
        try files.remove(name, in: current(folder))
    }
}

/// The real copy of the catalog, unless a test wants another outcome.
final class InterceptedCopier: CatalogCopier, @unchecked Sendable {
    private let catalog: CatalogDatabase
    private let lock = NSLock()
    private var interception: (@Sendable () throws -> Void)?
    private var checkInterception: (@Sendable () throws -> Void)?
    private var fileID: UInt64?

    init(catalog: CatalogDatabase) {
        self.catalog = catalog
        fileID = catalog.catalogFileID
    }

    var catalogFileID: UInt64? { lock.withLock { fileID } }

    /// A restored backup has the same path as the catalog before it.
    func restoreBackup() { lock.withLock { fileID = fileID.map { $0 + 1 } } }

    func interceptCheck(_ interception: (@Sendable () throws -> Void)?) {
        lock.withLock { checkInterception = interception }
    }

    func checkCatalog(thoroughly: Bool) throws {
        try lock.withLock { checkInterception }?()
        try catalog.checkCatalog(thoroughly: thoroughly)
    }

    func intercept(_ interception: (@Sendable () throws -> Void)?) {
        lock.withLock { self.interception = interception }
    }

    func copyCatalog(toFileAtPath path: String) throws -> CopiedCatalog {
        try lock.withLock { interception }?()
        return try catalog.copyCatalog(toFileAtPath: path)
    }
}

/// Volumes whose mounts a test can take away.
final class SwitchableConnection: VolumeConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var mounts: [VolumeIdentity: VolumeMount] = [:]
    private var result = UncachedReadResult.succeeded
    private var results: [String: UncachedReadResult] = [:]
    private var paths: [String] = []
    private var beforeMountLookup: (@Sendable () -> Void)?

    /// Runs whenever chidori looks for a mount, which the connection check does too.
    func setBeforeMountLookup(_ work: (@Sendable () -> Void)?) { lock.withLock { beforeMountLookup = work } }

    func setMount(_ mount: VolumeMount?, of identity: VolumeIdentity) {
        lock.withLock { mounts[identity] = mount }
    }

    /// How reading a file ends. In an outage the mount can stay for a while.
    func setReadResult(_ result: UncachedReadResult) {
        lock.withLock { self.result = result }
    }

    /// How reading one file ends, whatever happens to the others.
    func setReadResult(_ result: UncachedReadResult, atPath path: String) {
        lock.withLock { results[path] = result }
    }

    /// The files read so far.
    var readPaths: [String] { lock.withLock { paths } }

    func currentMount(of volume: Volume) -> VolumeMount? {
        lock.withLock { beforeMountLookup }?()
        return lock.withLock { mounts[volume.identity] }
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult {
        lock.withLock {
            paths.append(path)
            return results[path] ?? result
        }
    }
}

final class MemoryBackupSettings: CatalogBackupSettingsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var folder: FolderLocation?
    private var history = CatalogBackupHistory()
    private var iCloudCopies = ICloudCopyHistory()
    private var damagedCatalog: UInt64?
    private var hadLibrary = false
    private var work = CatalogWork()

    func loadFolder() -> FolderLocation? { lock.withLock { folder } }
    func saveFolder(_ folder: FolderLocation) { lock.withLock { self.folder = folder } }
    func loadHistory() -> CatalogBackupHistory { lock.withLock { history } }
    func saveHistory(_ history: CatalogBackupHistory) { lock.withLock { self.history = history } }
    func loadICloudCopies() -> ICloudCopyHistory { lock.withLock { iCloudCopies } }
    func saveICloudCopies(_ history: ICloudCopyHistory) { lock.withLock { iCloudCopies = history } }
    func loadDamagedCatalog() -> UInt64? { lock.withLock { damagedCatalog } }
    func saveDamagedCatalog(_ fileID: UInt64?) { lock.withLock { damagedCatalog = fileID } }
    func loadHadLibrary() -> Bool { lock.withLock { hadLibrary } }
    func saveHadLibrary() { lock.withLock { hadLibrary = true } }
    func loadWork() -> CatalogWork { lock.withLock { work } }
    func saveWork(_ work: CatalogWork) { lock.withLock { self.work = work } }
}

/// The real folder in a temporary iCloud Drive, whose uploads a test decides.
final class FakeICloud: ICloudCopyStore, @unchecked Sendable {
    private let store: SystemICloudCopyStore
    private let lock = NSLock()
    private var upload = ICloudUpload.done
    private var uploaded: Set<String> = []
    private var failure: ICloudCopyError?
    private var beforeAdding: (@Sendable () throws -> Void)?
    private var beforeListing: (@Sendable () throws -> Void)?

    init(drive: URL) {
        store = SystemICloudCopyStore(drive: drive, isSignedIn: { true })
    }

    /// How uploads end from now on. What is uploaded stays uploaded.
    func setUpload(_ upload: ICloudUpload) { lock.withLock { self.upload = upload } }
    func setFailure(_ failure: ICloudCopyError?) { lock.withLock { self.failure = failure } }
    func setBeforeAdding(_ work: (@Sendable () throws -> Void)?) { lock.withLock { beforeAdding = work } }

    func setBeforeListing(_ work: (@Sendable () throws -> Void)?) { lock.withLock { beforeListing = work } }

    func files() throws -> [ICloudFile] {
        try lock.withLock { beforeListing }?()
        return try lock.withLock {
            if let failure { throw failure }
            return try store.files().map { file in
                if upload == .done { uploaded.insert(file.name) }
                return ICloudFile(name: file.name, upload: uploaded.contains(file.name) ? .done : upload)
            }
        }
    }

    func add(fileAtPath path: String, as name: String) throws {
        try lock.withLock { beforeAdding }?()
        try store.add(fileAtPath: path, as: name)
    }

    func path(of name: String) -> String { store.path(of: name) }
    func remove(_ name: String) throws { try store.remove(name) }
}

/// What a backup must bring back.
struct UserWork: Equatable {
    var folderLabels: [String: ChidoriDomain.Label] = [:]
    var itemLabels: [String: ChidoriDomain.Label] = [:]
    var missing: Set<String> = []
    var itemCount = 0
    var job: IndexJobStatus?

    init(in catalog: CatalogDatabase) throws {
        for folder in try catalog.folders() {
            folderLabels[folder.path.displayPath] = folder.colorLabel
            for item in try catalog.mediaItems(inFolder: folder.id) {
                itemCount += 1
                itemLabels[item.path.displayPath] = item.colorLabel
                if item.isMissing {
                    missing.insert(item.path.displayPath)
                }
            }
        }
        job = try catalog.activeIndexJob()?.status
    }
}

/// A real catalog with labels, missing items and a queued job, and a temporary
/// folder that stands for a share on the NAS. The library is on another share.
final class BackupLab: Sendable {
    static let day: TimeInterval = 24 * 60 * 60
    /// The user lives there. When the tests begin it is 3 in the morning, and in the evening it is
    /// tomorrow already in UTC.
    static let calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        return calendar
    }()

    let url: URL
    let catalog: CatalogDatabase
    let share: VolumeIdentity
    let libraryShare: VolumeIdentity
    let mount: VolumeMount
    /// Where backups go, unless a test chooses another folder.
    let location: FolderLocation
    let files: InterceptedBackupFiles
    let copier: InterceptedCopier
    let iCloud: FakeICloud
    let connection = SwitchableConnection()
    let settings = MemoryBackupSettings()
    let clock = FakeClock(1_800_000_000_000)
    var folder: URL { url.appendingPathComponent("nas/some/nested/folder", isDirectory: true) }
    var temporaryDirectory: URL { url.appendingPathComponent("mac", isDirectory: true) }

    init(choosesFolder: Bool = true) throws {
        share = try #require(VolumeIdentity(networkServer: "server", share: "share"))
        libraryShare = try #require(VolumeIdentity(networkServer: "server", share: "photos"))
        location = FolderLocation(
            volumeIdentity: share, relativePath: try RelativePath("some/nested/folder")
        )
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-backup-lab-\(UUID().uuidString)", isDirectory: true)
        let nas = url.appendingPathComponent("nas", isDirectory: true)
        for name in ["nas/some/nested/folder", "mac", "catalog", "icloud"] {
            try FileManager.default.createDirectory(
                at: url.appendingPathComponent(name), withIntermediateDirectories: true
            )
        }
        catalog = try CatalogDatabase(
            path: url.appendingPathComponent("catalog/catalog.sqlite").path,
            noteWork: { [settings, clock] in settings.noteWork(onPhotos: $0, at: clock.now) })
        // The mount table has the real ID only for the top of a volume.
        var info = statfs()
        try #require(statfs(nas.path, &info) == 0)
        let high = UInt32(bitPattern: info.f_fsid.val.0)
        let low = UInt32(bitPattern: info.f_fsid.val.1)
        mount = VolumeMount(path: nas.path, sessionID: UInt64(high) << 32 | UInt64(low))
        files = InterceptedBackupFiles(
            files: SystemBackupFileStore(temporaryDirectory: url.appendingPathComponent("mac"))
        )
        copier = InterceptedCopier(catalog: catalog)
        iCloud = FakeICloud(drive: url.appendingPathComponent("icloud"))
        connection.setMount(mount, of: share)
        try fillCatalog()
        if choosesFolder {
            settings.saveFolder(location)
            settings.saveHistory(CatalogBackupHistory(folderChosen: clock.now))
        }
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    private func fillCatalog() throws {
        let root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: libraryShare, rootPath: try RelativePath("Library"))
        )
        try catalog.upsertMediaItems((1...200).map { number in
            try MediaItemDraft(
                volumeID: root.volumeID, folderID: root.id, kind: .photo,
                path: try RelativePath("Library/\(number).jpg"),
                metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
                fileSize: 10, modifiedAt: 1_000, dateAdded: 2_000
            )
        })
        let ids = try catalog.mediaItems(inFolder: root.id).map(\.id)
        _ = try catalog.setFolderColorLabel(folderID: root.id, label: .purple)
        _ = try catalog.setMediaItemColorLabels(ids: Array(ids[0..<20]), label: .red)
        _ = try catalog.setMediaItemColorLabels(ids: Array(ids[20..<30]), label: .blue)
        try catalog.markMediaItemsMissing(ids: Array(ids[15..<25]))
        _ = try ChooseIndexScope(store: catalog, writer: catalog).execute(.everything)
    }

    func makeFolder(_ path: String) throws -> FolderLocation {
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("nas/\(path)"), withIntermediateDirectories: true
        )
        return FolderLocation(volumeIdentity: share, relativePath: try RelativePath(path))
    }

    /// Makes reading the root folder fail, or work again.
    func breakRootFolder(_ isBroken: Bool = true) throws {
        let path = isBroken ? "../x" : "Library"
        try catalog.write { try $0.execute(sql: "UPDATE folders SET display_path = ? WHERE id = 1", arguments: [path]) }
    }

    /// Makes looking for a photo fail, while everything else in the catalog can be read.
    func breakPhotoNames() throws {
        try catalog.write { try $0.execute(sql: "UPDATE media_items SET display_name = '..'") }
    }

    /// Overwrites where the table with the root folder begins, and opens the catalog again. That
    /// still works.
    func damageRootFolder() throws -> CatalogDatabase {
        let place = try catalog.read { db in
            try UInt64.fetchOne(db, sql: """
                SELECT (rootpage - 1) * page_size FROM sqlite_schema, pragma_page_size WHERE name = 'folders'
                """)
        }
        try catalog.dbQueue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
        let path = url.appendingPathComponent("catalog/catalog.sqlite").path
        let file = try #require(FileHandle(forUpdatingAtPath: path))
        try file.seek(toOffset: #require(place))
        try file.write(contentsOf: Data(repeating: 0xAB, count: 4_096))
        try file.close()
        return try CatalogDatabase(path: path)
    }

    /// Finds the backups of a catalog that couldn't be opened.
    func makeBackupsWithoutCatalog(isDamaged: Bool) -> CatalogBackups {
        CatalogBackups(
            store: nil, copier: nil, files: files, iCloud: iCloud, connection: connection,
            settings: settings, clock: clock, isCatalogDamaged: isDamaged, randomSeed: 1
        )
    }

    /// A new one stands for chidori after it was opened again.
    func makeBackups(
        store: (any CatalogLookup & ConnectionCheckCatalog)? = nil,
        reader: NASReader = NASReader(maxReads: 1, maxThreads: 4), partSize: Int = 16 * 1_024,
        randomSeed: UInt64 = 1, eventLog: EventLog? = nil
    ) -> CatalogBackups {
        CatalogBackups(
            store: store ?? catalog, copier: copier, files: files, iCloud: iCloud, connection: connection,
            settings: settings, clock: clock, calendar: Self.calendar, reader: reader, partSize: partSize,
            eventLog: eventLog, randomSeed: randomSeed
        )
    }

    /// Puts five earlier backups on the NAS. Their contents only show whether
    /// they are still the same.
    func addEarlierBackups() throws -> Set<String> {
        let names = (1...5).map {
            CatalogBackupName(time: clock.now - Double($0) * Self.day, catalogNumber: 1).fileName
        }
        for name in names {
            try Data(name.utf8).write(to: folder.appendingPathComponent(name))
        }
        return Set(names)
    }

    func fileNames() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    /// Everything that looks like a complete backup.
    func backupNames() throws -> Set<String> {
        try fileNames().filter { $0.hasSuffix(".sqlite") }
    }

    func isUnchanged(_ name: String) throws -> Bool {
        try Data(contentsOf: folder.appendingPathComponent(name)) == Data(name.utf8)
    }

    /// Restores a backup as docs/RELEASING.md says and returns what it holds. It is taken from the
    /// folder on the NAS, unless a test names another one.
    func restore(_ name: String, from place: URL? = nil) throws -> UserWork {
        let restored = url.appendingPathComponent("restored-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: restored, withIntermediateDirectories: false)
        let copy = restored.appendingPathComponent("catalog.sqlite")
        try FileManager.default.copyItem(at: (place ?? folder).appendingPathComponent(name), to: copy)
        return try UserWork(in: CatalogDatabase(path: copy.path))
    }

    /// The rule that holds after every failure: earlier backups are unchanged, and
    /// whatever else looks like a backup really is one.
    func requireNoHarm(to earlier: Set<String>, _ comment: Comment) throws {
        let work = try UserWork(in: catalog)
        let names = try backupNames()
        // Only a complete new backup may have replaced the oldest one.
        let new = names.subtracting(earlier)
        #expect(names.count >= 5, comment)
        #expect(earlier.subtracting(names).count <= new.count, comment)
        for name in names.intersection(earlier) {
            #expect(try isUnchanged(name), comment)
        }
        for name in new {
            #expect(try restore(name) == work, comment)
        }
    }
}
