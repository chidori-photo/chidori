import Darwin
import Foundation
import Testing
import ChidoriDomain
import ChidoriFileSystem
@testable import ChidoriPersistence
@testable import ChidoriServices

/// One use of the files of a backup.
enum BackupCall: Hashable, Sendable {
    case makeTemporaryFolder, removeTemporaryFolder, readTemporaryFile
    case openBackupFolder, write, read, rename, remove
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

    private func current(_ mount: VolumeMount) -> VolumeMount {
        lock.withLock { isGone }
            ? VolumeMount(path: mount.path, sessionID: mount.sessionID &+ 1)
            : mount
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
        return try files.readTemporaryFile(atPath: path, from: offset, count: count)
    }

    func openBackupFolder(on mount: VolumeMount) throws -> [String] {
        try start(.openBackupFolder)
        return try files.openBackupFolder(on: current(mount))
    }

    func write(_ data: Data, to name: String, at offset: Int64, on mount: VolumeMount) throws {
        try start(.write)
        try files.write(data, to: name, at: offset, on: current(mount))
    }

    func read(_ name: String, from offset: Int64, count: Int, on mount: VolumeMount) throws -> Data {
        try start(.read)
        return try files.read(name, from: offset, count: count, on: current(mount))
    }

    func rename(_ name: String, to newName: String, on mount: VolumeMount) throws {
        try start(.rename)
        try files.rename(name, to: newName, on: current(mount))
    }

    func remove(_ name: String, on mount: VolumeMount) throws {
        try start(.remove)
        try files.remove(name, on: current(mount))
    }
}

/// The real copy of the catalog, unless a test wants another outcome.
final class InterceptedCopier: CatalogCopier, @unchecked Sendable {
    private let catalog: CatalogDatabase
    private let lock = NSLock()
    private var interception: (@Sendable () throws -> Void)?

    init(catalog: CatalogDatabase) {
        self.catalog = catalog
    }

    func intercept(_ interception: (@Sendable () throws -> Void)?) {
        lock.withLock { self.interception = interception }
    }

    func copyCatalog(toFileAtPath path: String) throws -> Int {
        try lock.withLock { interception }?()
        return try catalog.copyCatalog(toFileAtPath: path)
    }
}

/// A volume whose mount a test can take away.
final class SwitchableConnection: VolumeConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var mount: VolumeMount?
    private var answers = true

    init(mount: VolumeMount?) {
        self.mount = mount
    }

    func setMount(_ mount: VolumeMount?) {
        lock.withLock { self.mount = mount }
    }

    /// Whether files can be read. In an outage the mount can stay for a while.
    func setAnswers(_ answers: Bool) {
        lock.withLock { self.answers = answers }
    }

    func currentMount(of volume: Volume) -> VolumeMount? {
        lock.withLock { mount }
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult {
        lock.withLock { answers } ? .succeeded : .failed
    }
}

final class MemoryBackupHistory: CatalogBackupHistoryStore, @unchecked Sendable {
    private let lock = NSLock()
    private var history = CatalogBackupHistory()

    func load() -> CatalogBackupHistory { lock.withLock { history } }
    func save(_ history: CatalogBackupHistory) { lock.withLock { self.history = history } }
}

final class WallClock: CatalogClock, @unchecked Sendable {
    private let lock = NSLock()
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    var date: Date { lock.withLock { now } }
    func advance(by seconds: TimeInterval) { lock.withLock { now += seconds } }
    func nowMilliseconds() -> Int64 { Int64(date.timeIntervalSince1970 * 1_000) }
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
/// folder that stands for the NAS.
final class BackupLab: Sendable {
    static let day: TimeInterval = 24 * 60 * 60

    let url: URL
    let catalog: CatalogDatabase
    let mount: VolumeMount
    let files: InterceptedBackupFiles
    let copier: InterceptedCopier
    let connection: SwitchableConnection
    let history = MemoryBackupHistory()
    let clock = WallClock()
    var folder: URL { url.appendingPathComponent("nas/chidori backups", isDirectory: true) }
    var temporaryDirectory: URL { url.appendingPathComponent("mac", isDirectory: true) }

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-backup-lab-\(UUID().uuidString)", isDirectory: true)
        let nas = url.appendingPathComponent("nas", isDirectory: true)
        for name in ["nas", "mac", "catalog"] {
            try FileManager.default.createDirectory(
                at: url.appendingPathComponent(name), withIntermediateDirectories: true
            )
        }
        catalog = try CatalogDatabase(path: url.appendingPathComponent("catalog/catalog.sqlite").path)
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
        connection = SwitchableConnection(mount: mount)
        try fillCatalog()
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    private func fillCatalog() throws {
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        let root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
        var random = SplitMix64(seed: 1)
        try catalog.upsertMediaItems((1...200).map { number in
            try MediaItemDraft(
                volumeID: root.volumeID, folderID: root.id, kind: .photo,
                path: try RelativePath("Library/\(number).jpg"), randomKey: random.nextRandomKey(),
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

    /// Makes reading the root folder fail.
    func breakRootFolder() throws {
        try catalog.write { try $0.execute(sql: "UPDATE folders SET display_path = '../x' WHERE id = 1") }
    }

    /// A new one stands for chidori after it was opened again.
    func makeBackups(reader: NASReader = NASReader(maxReads: 1, maxThreads: 4)) -> CatalogBackups {
        CatalogBackups(
            store: catalog, copier: copier, files: files, connection: connection,
            history: history, clock: clock, reader: reader, partSize: 16 * 1_024
        )
    }

    /// Puts five earlier backups on the NAS. Their contents only show whether
    /// they are still the same.
    func addEarlierBackups() throws -> Set<String> {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let names = (1...5).map {
            CatalogBackupName(time: clock.date - Double($0) * Self.day, catalogNumber: 1).fileName
        }
        for name in names {
            try Data(name.utf8).write(to: folder.appendingPathComponent(name))
        }
        return Set(names)
    }

    func fileNames() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: folder.path) else {
            return []
        }
        return Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    /// Everything that looks like a complete backup.
    func backupNames() throws -> Set<String> {
        try fileNames().filter { $0.hasSuffix(".sqlite") }
    }

    func isUnchanged(_ name: String) throws -> Bool {
        try Data(contentsOf: folder.appendingPathComponent(name)) == Data(name.utf8)
    }

    /// Restores a backup as docs/RELEASING.md says and returns what it holds.
    func restore(_ name: String) throws -> UserWork {
        let restored = url.appendingPathComponent("restored-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: restored, withIntermediateDirectories: false)
        let copy = restored.appendingPathComponent("catalog.sqlite")
        try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: copy)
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
