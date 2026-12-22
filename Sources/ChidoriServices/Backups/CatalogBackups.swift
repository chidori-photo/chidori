import CryptoKit
import Foundation
import ChidoriDomain

/// What the window shows about catalog backups.
public struct CatalogBackupStatus: Equatable, Sendable {
    public var lastBackup: Date?
    /// Whether there has been no backup for several days.
    public var isOverdue: Bool
    /// Why the newest attempt failed, or nil if it worked or there was none.
    public var failure: CatalogBackupError?

    public init(lastBackup: Date? = nil, isOverdue: Bool = false, failure: CatalogBackupError? = nil) {
        self.lastBackup = lastBackup
        self.isOverdue = isOverdue
        self.failure = failure
    }
}

/// Backs up the catalog to the NAS (decisions 0005 and 0014).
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
    /// How long the daily backup waits after a failure, because each attempt
    /// copies the whole catalog. Without the NAS there is no such wait: nothing
    /// is copied before the backup folder could be opened.
    static let retryDelay: TimeInterval = 60 * 60

    private let store: any CatalogStore
    private let copier: any CatalogCopier
    private let files: any BackupFileStore
    private let connection: any VolumeConnection
    private let history: any CatalogBackupHistoryStore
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

    /// - Parameter reader: One of its own, so that a blocked backup can't take the
    ///   turns of indexing. Its low priority lets browsing and indexing go first.
    public init(
        store: any CatalogStore,
        copier: any CatalogCopier,
        files: any BackupFileStore,
        connection: any VolumeConnection,
        history: any CatalogBackupHistoryStore,
        clock: any CatalogClock,
        reader: NASReader = NASReader(maxReads: 1, maxThreads: 4, qualityOfService: .utility),
        partSize: Int = 8 * 1_048_576
    ) {
        self.store = store
        self.copier = copier
        self.files = files
        self.connection = connection
        self.history = history
        self.clock = clock
        self.reader = reader
        self.partSize = partSize
    }

    private var now: Date {
        Date(timeIntervalSince1970: Double(clock.nowMilliseconds()) / 1_000)
    }

    public func status() -> CatalogBackupStatus {
        let known = history.load()
        return CatalogBackupStatus(
            lastBackup: known.lastBackup,
            isOverdue: known.isOverdue(at: now),
            failure: failure?.error
        )
    }

    /// Whether it is time for the daily backup. Ask every few minutes: that way a
    /// missed one is made soon after the NAS is back.
    public func isBackupDue() -> Bool {
        let now = self.now
        guard !isWaitingToRetry(at: now), libraryVolume() != nil else {
            return false
        }
        var known = history.load()
        if known.firstUse == nil {
            known.firstUse = now
            history.save(known)
        }
        return known.isDue(at: now)
    }

    /// Makes a backup, unless one is already being made or there is no library
    /// yet. `status()` tells how it went.
    public func backUp() async {
        // Set before the first `await`. An actor runs other calls while one of
        // them is suspended, so a second backup could start there.
        guard !isRunning, let volume = libraryVolume() else {
            return
        }
        isRunning = true
        defer { isRunning = false }
        do {
            let time = try await makeBackup(of: volume)
            var known = history.load()
            known.lastBackup = time
            history.save(known)
            failure = nil
        } catch {
            failure = (error as? CatalogBackupError ?? .nasFailed, now)
        }
    }

    private func isWaitingToRetry(at now: Date) -> Bool {
        guard let failure, failure.error != .notConnected else {
            return false
        }
        // A clock that was set back must not make this wait longer.
        return (0..<Self.retryDelay).contains(now.timeIntervalSince(failure.at))
    }

    /// The volume that holds the library, or nil if there is nothing to back up
    /// yet. Also nil if the catalog can't be read, which counts as a failure.
    private func libraryVolume() -> Volume? {
        do {
            return try store.rootFolder().flatMap { try store.volume(id: $0.volumeID) }
        } catch {
            failure = (.catalogNotCopied, now)
            return nil
        }
    }

    /// Returns when the backup was made.
    private func makeBackup(of volume: Volume) async throws -> Date {
        let connection = self.connection
        // Without an answer to this, the volume can't be reached either.
        guard let mount = try? await reader.read({ connection.currentMount(of: volume) }),
              VolumeMountPath.isUsable(mount.path) else {
            throw CatalogBackupError.notConnected
        }
        do {
            let existing = try await nas { try $0.openBackupFolder(on: mount) }
            for name in existing where CatalogBackupName.isUnfinished(fileName: name) {
                // One that can't be removed only takes up space.
                try? await nas { try $0.remove(name, on: mount) }
            }
            let backups = existing.compactMap(CatalogBackupName.init(fileName:))

            let folder = try await onMac { try $0.makeTemporaryFolder() }
            // `Result` has no initializer for async work, so this keeps the
            // outcome until the temporary folder is gone.
            let outcome: Result<Date, any Error>
            do {
                outcome = .success(try await send(from: folder, to: mount, besides: backups))
            } catch {
                outcome = .failure(error)
            }
            try? await onMac { try $0.removeTemporaryFolder(atPath: folder) }
            return try outcome.get()
        } catch {
            throw await reason(for: error, volume: volume, mount: mount)
        }
    }

    private func send(
        from folder: String,
        to mount: VolumeMount,
        besides backups: [CatalogBackupName]
    ) async throws -> Date {
        let copy = folder + "/catalog.sqlite"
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
                    try await self.nas { try $0.write(part, to: unfinished, at: offset, on: mount) }
                }
                return part
            }
            let arrived = try await checksum { offset, count in
                try await self.nas { try $0.read(unfinished, from: offset, count: count, on: mount) }
            }
            guard arrived == sent else {
                throw CatalogBackupError.copyDamaged
            }
            try await nas { try $0.rename(unfinished, to: name.fileName, on: mount) }
        } catch let error as CatalogBackupError where error != .notConnected {
            // Otherwise the next backup removes it. A NAS that doesn't answer
            // would only make this one wait longer.
            try? await nas { try $0.remove(unfinished, on: mount) }
            throw error
        }
        for old in CatalogBackupName.outdated(among: backups, after: name) {
            // The new backup is complete either way, and the next one tries again.
            try? await nas { try $0.remove(old.fileName, on: mount) }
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
        for error: any Error, volume: Volume, mount: VolumeMount
    ) async -> CatalogBackupError {
        let known = error is NASReadError ? .tookTooLong : error as? CatalogBackupError ?? .nasFailed
        switch known {
        case .tookTooLong, .noPermission, .nasFailed, .copyDamaged:
            return await isConnected(volume, mount: mount) ? known : .notConnected
        case .notConnected, .nasFull, .macFull, .catalogNotCopied, .catalogDamaged:
            return known
        }
    }

    /// The connection check of decision 0016: the volume still has the same mount,
    /// and a photo or video can be read. If none is indexed yet, the mount has to
    /// do. A file may be gone, so it tries up to three.
    private func isConnected(_ volume: Volume, mount: VolumeMount) async -> Bool {
        let connection = self.connection
        guard let current = try? await reader.read({ connection.currentMount(of: volume) }),
              current == mount else {
            return false
        }
        var generator = SplitMix64(seed: UInt64.random(in: .min ... .max))
        for _ in 0..<3 {
            guard let file = try? store.presentItemPath(
                near: generator.nextRandomKey(), outside: [], notDirectlyIn: nil
            ) else {
                return true
            }
            let path = VolumeMountPath.absolutePath(mountPath: mount.path, relative: file)
            switch try? await reader.read({ connection.readFirstBytes(atPath: path) }) {
            case .succeeded: return true
            case .gone: continue
            case .failed, nil: return false
            }
        }
        return false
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
