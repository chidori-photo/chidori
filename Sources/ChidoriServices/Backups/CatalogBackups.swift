import CryptoKit
import Foundation
import ChidoriDomain

/// What the window shows about catalog backups.
public struct CatalogBackupStatus: Equatable, Sendable {
    /// Where backups go. Without a folder, none are made.
    public var folder: FolderLocation?
    public var lastBackup: Date?
    /// Whether there has been no backup for several days.
    public var isOverdue: Bool
    /// Why the newest attempt failed, or nil if it worked or there was none.
    public var failure: CatalogBackupError?

    public init(
        folder: FolderLocation?,
        lastBackup: Date? = nil,
        isOverdue: Bool = false,
        failure: CatalogBackupError? = nil
    ) {
        self.folder = folder
        self.lastBackup = lastBackup
        self.isOverdue = isOverdue
        self.failure = failure
    }
}

/// Why a folder can't be the backup folder.
public enum BackupFolderError: Error, Equatable, Sendable {
    /// It is on a disk of this Mac, which a backup must survive.
    case onThisMac
    /// Backups in there would be indexed.
    case insideLibrary
}

/// Backs up the catalog to a folder on the NAS that the user chose (decisions 0005
/// and 0014).
///
/// A backup takes these steps, so that a file with the name of a backup is always
/// a complete one, whatever goes wrong or whenever chidori quits:
///
/// 1. Copy the catalog to a temporary file on the Mac and check the copy.
/// 2. Send it to the backup folder under a name that says it is unfinished.
/// 3. Read it back from the NAS and compare checksums.
/// 4. Rename it.
/// 5. Remove backups that are no longer among the newest five.
///
/// Nothing here runs on the main actor, and nothing waits for a blocked NAS call
/// longer than `NASReader` allows. The file is sent in parts, so that this time
/// limit applies to each part and not to the whole catalog.
public actor CatalogBackups {
    /// How long the daily backup waits after most failures, because each attempt
    /// copies the whole catalog.
    static let retryDelay: TimeInterval = 60 * 60

    private let store: any CatalogStore
    private let copier: any CatalogCopier
    private let files: any BackupFileStore
    private let connection: any VolumeConnection
    private let settings: any CatalogBackupSettingsStore
    private let clock: any CatalogClock
    private let reader: NASReader
    private let partSize: Int
    /// Gives slow work on the Mac a thread of its own. It has no time limit,
    /// because the Mac's own disk doesn't stall.
    private let mac = NASReader(
        maxReads: 1, maxThreads: 1, qualityOfService: .utility, afterTimeLimit: { _ in }
    )

    private var isRunning = false
    private var failure: (error: CatalogBackupError, at: Date)?
    /// The newest backup seen in the folder since launch, for the connection check.
    private var knownBackup: CatalogBackupName?

    /// - Parameter reader: One of its own, so that a blocked backup can't take the
    ///   turns of indexing. Its low priority lets browsing and indexing go first.
    public init(
        store: any CatalogStore,
        copier: any CatalogCopier,
        files: any BackupFileStore,
        connection: any VolumeConnection,
        settings: any CatalogBackupSettingsStore,
        clock: any CatalogClock,
        reader: NASReader = NASReader(maxReads: 1, maxThreads: 4, qualityOfService: .utility),
        partSize: Int = 8 * 1_048_576
    ) {
        self.store = store
        self.copier = copier
        self.files = files
        self.connection = connection
        self.settings = settings
        self.clock = clock
        self.reader = reader
        self.partSize = partSize
    }

    private var now: Date {
        Date(timeIntervalSince1970: Double(clock.nowMilliseconds()) / 1_000)
    }

    public func status() -> CatalogBackupStatus {
        let known = settings.loadHistory()
        return CatalogBackupStatus(
            folder: settings.loadFolder(),
            lastBackup: known.lastBackup,
            isOverdue: known.isOverdue(at: now),
            failure: failure?.error
        )
    }

    /// Uses another backup folder from now on. A new backup is then due at once,
    /// and the files in the earlier folder stay.
    /// - Throws: `BackupFolderError`, or what the catalog throws.
    public func setFolder(_ folder: FolderLocation) throws {
        guard folder.volumeIdentity.kind == .network else {
            throw BackupFolderError.onThisMac
        }
        if let library = try library(), library.contains(folder) {
            throw BackupFolderError.insideLibrary
        }
        failure = nil
        guard folder != settings.loadFolder() else {
            return
        }
        knownBackup = nil
        settings.saveFolder(folder)
        settings.saveHistory(CatalogBackupHistory(folderChosen: now))
    }

    /// Whether it is time for the daily backup. Ask every few minutes: that way a
    /// missed one is made soon after the NAS is back.
    public func isBackupDue() -> Bool {
        settings.loadFolder() != nil
            && !isWaitingToRetry(at: now)
            && readLibrary() != nil
            && settings.loadHistory().isDue(at: now)
    }

    /// Makes a backup, unless one is already being made, or there is no library or
    /// backup folder yet. `status()` tells what went wrong.
    /// - Returns: Whether the folder that is chosen now has a new backup.
    @discardableResult
    public func backUp() async -> Bool {
        // Set before the first `await`. An actor runs other calls while one of
        // them is suspended, so a second backup could start there.
        guard !isRunning, let folder = settings.loadFolder(), let library = readLibrary() else {
            return false
        }
        isRunning = true
        defer { isRunning = false }
        let result: Result<Date, CatalogBackupError>
        do {
            result = .success(try await makeBackup(of: library, in: folder))
        } catch {
            result = .failure(error as? CatalogBackupError ?? .nasFailed)
        }
        // The user may have chosen another folder meanwhile. This says nothing
        // about that one.
        guard settings.loadFolder() == folder else {
            return false
        }
        switch result {
        case .success(let time):
            var history = settings.loadHistory()
            history.lastBackup = time
            settings.saveHistory(history)
            failure = nil
            return true
        case .failure(let error):
            failure = (error, now)
            return false
        }
    }

    private func isWaitingToRetry(at now: Date) -> Bool {
        // Trying again after these costs little: while they last, a backup ends
        // before anything is copied.
        let isCheap: Set<CatalogBackupError> = [.notConnected, .folderMissing, .folderInsideLibrary]
        guard let failure, !isCheap.contains(failure.error) else {
            return false
        }
        // A clock that was set back must not make this wait longer.
        return (0..<Self.retryDelay).contains(now.timeIntervalSince(failure.at))
    }

    /// Where the library is on the NAS.
    private struct Library {
        let volume: Volume
        let root: RelativePath

        func contains(_ folder: FolderLocation) -> Bool {
            folder.volumeIdentity == volume.identity
                && (folder.relativePath.canonicalKey == root.canonicalKey
                    || folder.relativePath.isInside(root))
        }
    }

    /// Returns nil if there is no library yet, and so nothing to back up.
    private func library() throws -> Library? {
        guard let root = try store.rootFolder(), let volume = try store.volume(id: root.volumeID) else {
            return nil
        }
        return Library(volume: volume, root: root.path)
    }

    /// Also returns nil if the catalog can't be read, which counts as a failure.
    private func readLibrary() -> Library? {
        do {
            return try library()
        } catch {
            failure = (.catalogNotCopied, now)
            return nil
        }
    }

    /// Returns when the backup was made.
    private func makeBackup(of library: Library, in location: FolderLocation) async throws -> Date {
        // The library can have been added after the folder was chosen.
        guard !library.contains(location) else {
            throw CatalogBackupError.folderInsideLibrary
        }
        // The backup folder can be on another volume than the library. The
        // catalog doesn't know that volume, so it has no ID there. Finding its
        // mount only takes the identity.
        let volume = Volume(id: 0, identity: location.volumeIdentity)
        let connection = self.connection
        // Without an answer to this, the volume can't be reached either.
        guard let mount = try? await reader.read({ connection.currentMount(of: volume) }),
              VolumeMountPath.isUsable(mount.path) else {
            throw CatalogBackupError.notConnected
        }
        let target = MountedBackupFolder(mount: mount, path: location.relativePath)
        do {
            let existing = try await nas { try $0.fileNames(in: target) }
            for name in existing where CatalogBackupName.isUnfinished(fileName: name) {
                // One that can't be removed only takes up space.
                try? await nas { try $0.remove(name, in: target) }
            }
            let backups = existing.compactMap(CatalogBackupName.init(fileName:))
            knownBackup = backups.max { $0.time < $1.time }

            let folder = try await onMac { try $0.makeTemporaryFolder() }
            // `Result` has no initializer for async work, so this keeps the
            // outcome until the temporary folder is gone.
            let outcome: Result<Date, any Error>
            do {
                outcome = .success(try await send(from: folder, to: target, besides: backups))
            } catch {
                outcome = .failure(error)
            }
            try? await onMac { try $0.removeTemporaryFolder(atPath: folder) }
            return try outcome.get()
        } catch {
            throw await reason(for: error, volume: volume, folder: target, library: library)
        }
    }

    private func send(
        from temporaryFolder: String,
        to folder: MountedBackupFolder,
        besides backups: [CatalogBackupName]
    ) async throws -> Date {
        let copy = temporaryFolder + "/catalog.sqlite"
        let copier = self.copier
        let time = now
        let number = try await mac.read { try copier.copyCatalog(toFileAtPath: copy) }
        let name = CatalogBackupName(time: time, catalogNumber: number, notUsedIn: backups)
        let unfinished = name.unfinishedFileName(id: UUID())
        do {
            let sent = try await checksum { offset, count in
                let part = try await self.onMac {
                    try $0.readTemporaryFile(atPath: copy, from: offset, count: count)
                }
                if !part.isEmpty {
                    try await self.nas { try $0.write(part, to: unfinished, at: offset, in: folder) }
                }
                return part
            }
            let arrived = try await checksum { offset, count in
                try await self.nas { try $0.read(unfinished, from: offset, count: count, in: folder) }
            }
            guard arrived == sent else {
                throw CatalogBackupError.copyDamaged
            }
            try await nas { try $0.rename(unfinished, to: name.fileName, in: folder) }
        } catch let error as CatalogBackupError where error != .notConnected {
            // Otherwise the next backup removes it. A NAS that doesn't answer
            // would only make this one wait longer.
            try? await nas { try $0.remove(unfinished, in: folder) }
            throw error
        }
        for old in CatalogBackupName.outdated(among: backups, after: name) {
            // The new backup is complete either way, and the next one tries again.
            try? await nas { try $0.remove(old.fileName, in: folder) }
        }
        return time
    }

    /// The SHA-256 checksum of a file that is read part by part until its end.
    private func checksum(
        ofParts nextPart: (_ offset: Int64, _ count: Int) async throws -> Data
    ) async throws -> SHA256.Digest {
        var hash = SHA256()
        var offset: Int64 = 0
        while true {
            let part = try await nextPart(offset, partSize)
            guard !part.isEmpty else {
                return hash.finalize()
            }
            hash.update(data: part)
            offset += Int64(part.count)
        }
    }

    /// Tells a disconnected NAS from other errors, because an outage can look
    /// like almost anything (decision 0016).
    private func reason(
        for error: any Error, volume: Volume, folder: MountedBackupFolder, library: Library
    ) async -> CatalogBackupError {
        let known = error is NASReadError ? .tookTooLong : error as? CatalogBackupError ?? .nasFailed
        switch known {
        case .tookTooLong, .noPermission, .folderMissing, .nasFailed, .copyDamaged:
            return await isConnected(volume, folder: folder, library: library) ? known : .notConnected
        case .notConnected, .folderInsideLibrary, .nasFull, .macFull, .catalogNotCopied, .catalogDamaged:
            return known
        }
    }

    /// The connection check of decision 0016: the volume still has the same mount,
    /// and a file known to be on it can be read.
    ///
    /// On the library's volume that is a photo or video. A volume without the
    /// library has none, so there it is the newest backup. Any other file would do
    /// as well, but this is the only one chidori knows. Without either, the mount
    /// has to do, as for a new library. Then the worst that can happen is a wrong
    /// reason until the next attempt.
    private func isConnected(
        _ volume: Volume, folder: MountedBackupFolder, library: Library
    ) async -> Bool {
        let connection = self.connection
        guard let current = try? await reader.read({ connection.currentMount(of: volume) }),
              current == folder.mount else {
            return false
        }
        guard volume.identity == library.volume.identity else {
            guard let knownBackup,
                  let file = try? RelativePath(folder.path.displayPath + "/" + knownBackup.fileName) else {
                return true
            }
            // Gone together with a folder that was renamed, it proves nothing.
            return await read(file, on: folder.mount) != .failed
        }
        var generator = SplitMix64(seed: UInt64.random(in: .min ... .max))
        // A file may be gone, so try up to three.
        for _ in 0..<3 {
            guard let file = try? store.presentItemPath(
                near: generator.nextRandomKey(), outside: [], notDirectlyIn: nil
            ) else {
                return true
            }
            switch await read(file, on: folder.mount) {
            case .succeeded: return true
            case .gone: continue
            case .failed: return false
            }
        }
        return false
    }

    private func read(_ file: RelativePath, on mount: VolumeMount) async -> UncachedReadResult {
        let connection = self.connection
        let path = VolumeMountPath.absolutePath(mountPath: mount.path, relative: file)
        return (try? await reader.read { connection.readFirstBytes(atPath: path) }) ?? .failed
    }

    private func nas<Value: Sendable>(
        _ work: @escaping @Sendable (any BackupFileStore) throws -> Value
    ) async throws -> Value {
        let files = self.files
        return try await reader.read { try work(files) }
    }

    private func onMac<Value: Sendable>(
        _ work: @escaping @Sendable (any BackupFileStore) throws -> Value
    ) async throws -> Value {
        let files = self.files
        return try await mac.read { try work(files) }
    }
}
