import CryptoKit
import Foundation
import ChidoriDomain

/// What the window shows about catalog backups.
public struct CatalogBackupStatus: Equatable, Sendable {
    /// The folder that was chosen for backups, also if it is switched off.
    public var folder: FolderLocation?
    /// Whether the user switched the backups to that folder off.
    public var isFolderOff: Bool
    public var lastBackup: Date?
    /// How many seconds making it took, or nil if that isn't known.
    public var lastBackupDuration: TimeInterval?
    /// Whether there has been no backup for several days. Never while the folder is off.
    public var isOverdue: Bool
    /// Why the newest attempt failed, or nil if it worked or there was none. One that was canceled
    /// on its way to the NAS doesn't count. A catalog that can't be read or copied is said by only
    /// one place that is on, here or in `iCloud`.
    public var failure: CatalogBackupError?
    /// Whether the user asked for that attempt. An automatic one that leaves the folder out
    /// changes neither.
    public var wasFailureAskedFor: Bool
    public var iCloud: ICloudCopyStatus
    /// Whether the catalog itself didn't pass its last check. Then no place gets a backup.
    public var isCatalogDamaged: Bool

    public init(
        folder: FolderLocation?,
        isFolderOff: Bool = false,
        lastBackup: Date? = nil,
        lastBackupDuration: TimeInterval? = nil,
        isOverdue: Bool = false,
        failure: CatalogBackupError? = nil,
        wasFailureAskedFor: Bool = false,
        iCloud: ICloudCopyStatus = ICloudCopyStatus(),
        isCatalogDamaged: Bool = false
    ) {
        self.folder = folder
        self.isFolderOff = isFolderOff
        self.lastBackup = lastBackup
        self.lastBackupDuration = lastBackupDuration
        self.isOverdue = isOverdue
        self.failure = failure
        self.wasFailureAskedFor = wasFailureAskedFor
        self.iCloud = iCloud
        self.isCatalogDamaged = isCatalogDamaged
    }

    /// Whether backups go to a folder. Without one, there is nothing to switch on.
    public var isFolderOn: Bool { folder != nil && !isFolderOff }
}

/// What the window shows about the copies in iCloud Drive.
public struct ICloudCopyStatus: Equatable, Sendable {
    public var isOn: Bool
    /// Also if this is off, because the copies stay.
    public var lastCopy: Date?
    /// How many seconds making it took, without its upload, or nil if that isn't known.
    public var lastCopyDuration: TimeInterval?
    /// How far the newest copy is, or nil if that isn't known.
    public var upload: ICloudUpload?
    /// When the newest copy was made that is uploaded.
    public var lastUploaded: Date?
    /// Whether copies or their uploads have been missing for several days.
    public var isOverdue: Bool
    /// Why the newest attempt failed, or nil if it worked or there was none.
    public var failure: ICloudCopyError?

    public init(
        isOn: Bool = false,
        lastCopy: Date? = nil,
        lastCopyDuration: TimeInterval? = nil,
        upload: ICloudUpload? = nil,
        lastUploaded: Date? = nil,
        isOverdue: Bool = false,
        failure: ICloudCopyError? = nil
    ) {
        self.isOn = isOn
        self.lastCopy = lastCopy
        self.lastCopyDuration = lastCopyDuration
        self.upload = upload
        self.lastUploaded = lastUploaded
        self.isOverdue = isOverdue
        self.failure = failure
    }

    /// Whether macOS may be done with uploading the newest copy at any moment. After an error, or
    /// while iCloud is full, it also tries again by itself, but that can take days.
    public var isWaitingForUpload: Bool { upload == .waiting }
}

/// The newest backup that can be reached now.
public struct NewestBackup: Equatable, Sendable {
    /// Where it is, in the backup folder or in iCloud Drive. Nil if there is none.
    public let path: String?
    /// Why the backup folder couldn't be looked at, or nil if it could or none is chosen.
    /// A newer backup can be in there then.
    public let folderProblem: CatalogBackupError?
    /// Whether iCloud Drive couldn't be looked at although a newer copy can be in there.
    public let mayMissICloudCopy: Bool

    public init(path: String?, folderProblem: CatalogBackupError? = nil, mayMissICloudCopy: Bool = false) {
        self.path = path
        self.folderProblem = folderProblem
        self.mayMissICloudCopy = mayMissICloudCopy
    }
}

/// Why a folder can't be the backup folder.
public enum BackupFolderError: Error, Equatable, Sendable {
    /// It is on a disk of this Mac, which a backup must survive.
    case onThisMac
    /// Backups in there would be indexed.
    case insideLibrary
}

/// Backs up the catalog to a folder on the NAS that the user chose and to iCloud Drive,
/// each if it is on (decisions 0005 and 0014).
///
/// Both places get the same copy if both are due, but neither waits for the other
/// or fails because of it.
///
/// A backup on the NAS takes these steps, so that a file with the name of a backup is always
/// a complete one, whatever goes wrong or whenever chidori quits:
///
/// 1. Copy the catalog to a temporary file on the Mac and check the copy.
/// 2. Send it to the backup folder under a name that says it is unfinished.
/// 3. Read it back from the NAS and compare lengths and checksums.
/// 4. Rename it.
/// 5. Remove the backups that are no longer needed (`CatalogBackupName.outdated`).
///
/// The copy in iCloud Drive needs no steps 2 to 4, because it appears in one step.
///
/// Nothing here runs on the main actor, and nothing waits for a blocked NAS call
/// longer than `NASReader` allows. The file is sent in parts, so that this time
/// limit applies to each part and not to the whole catalog.
public actor CatalogBackups {
    /// How long an automatic backup waits after most failures, because each attempt
    /// copies the whole catalog.
    static let retryDelay: TimeInterval = 60 * 60

    /// Of so many calls to the NAS in a row, only one makes way. A backup of 170 parts that are sent
    /// and read back then takes at most a minute and a half longer. If each made way, that would
    /// be more than 11 minutes (decision 0016).
    static let readsPerTurn = 8

    /// Nil without an open catalog, like `copier`. It only looks up the root
    /// folder and its volume; choosing a file for the connection check uses
    /// `ConnectionCheckCatalog` as well.
    private let store: (any CatalogLookup)?
    private let copier: (any CatalogCopier)?
    private let files: any BackupFileStore
    private let iCloudStore: any ICloudCopyStore
    private let connection: any VolumeConnection
    private let connectionChecker: ConnectionChecker
    private let settings: any CatalogBackupSettingsStore
    private let eventLog: EventLog?
    private let clock: any CatalogClock
    private let calendar: Calendar
    private let reader: NASReader
    /// For Show Backups in Finder. The user waits for that, so it makes way for nothing.
    private let readerForUser = NASReader(maxReads: 1, maxThreads: 4)
    private let partSize: Int
    /// Gives slow work on the Mac a thread of its own. It has no time limit,
    /// because the Mac's own disk doesn't stall.
    private let mac = NASReader(
        maxReads: 1, maxThreads: 1, qualityOfService: .utility, afterTimeLimit: { _ in }
    )

    /// iCloud Drive is on the Mac, but macOS can hold up calls there while it talks
    /// to iCloud. So these have a time limit too.
    private let iCloudReader = NASReader(maxReads: 1, maxThreads: 4, qualityOfService: .utility)

    private var isRunning = false
    /// How far the running backup is.
    private var meter = CatalogBackupMeter()
    /// The folder that is getting a backup now. Nil while none does.
    private var folderInWork: FolderLocation?
    /// What the event log tells of the backup to the place whose turn it is. It only takes notes
    /// (S10).
    private var entry: BackupEntry?
    /// Whether the catalog didn't pass its last check, maybe before chidori was opened again.
    /// Apart from `failure`, which the next attempt replaces, for example because the
    /// volume isn't mounted. That doesn't repair the catalog.
    private var isCatalogDamaged: Bool
    /// How often damage was found since launch.
    private var damageCount = 0
    /// Read once, because the file can be replaced only while chidori isn't open.
    private let catalogFileID: UInt64?
    /// Why the catalog itself couldn't be read or copied the last time, and when copying it
    /// failed. Apart from the failures of the places, because it is about none of them:
    /// `status()` says it once, for one that is on, whatever is switched meanwhile.
    private var catalogFailure: (error: CatalogBackupError, copyingFailedAt: Date?)?
    /// Why the newest attempt in the folder failed, if that was about the folder.
    private var failure: (error: CatalogBackupError, at: Date, wasAskedFor: Bool)?
    /// The same for iCloud Drive.
    private var iCloudFailure: (error: ICloudCopyError, at: Date)?
    /// Why the folder in iCloud Drive couldn't be looked at last time.
    private var iCloudAccessError: ICloudCopyError?
    private var newestICloudCopy: (time: Date, upload: ICloudUpload)?
    /// The copy on the Mac that the running backup uses for both places, or why
    /// there is none. Nil until the first of them needs it.
    private var prepared: Result<PreparedCopy, CatalogBackupError>?
    /// Where that copy is.
    private var temporaryFolder: String?
    /// The newest backup seen in the folder since launch, for the connection check.
    private var knownBackup: CatalogBackupName?

    /// - Parameters:
    ///   - store: Nil if the catalog couldn't be opened. Then no backup is made, but
    ///     `newestBackup()` finds the one to restore. It provides the small
    ///     `CatalogLookup` and `ConnectionCheckCatalog` ports.
    ///   - copier: Nil if `store` is.
    ///   - isCatalogDamaged: Whether that is why it couldn't be opened.
    ///   - reader: One of its own, so that a blocked backup can't take the
    ///     turns of indexing. See `makeReader`.
    ///   - calendar: Tells when a day begins for the user. If he travels, the default goes along.
    ///   - randomSeed: Chooses the files that the connection check reads.
    public init(
        store: (any CatalogLookup & ConnectionCheckCatalog)?,
        copier: (any CatalogCopier)?,
        files: any BackupFileStore,
        iCloud: any ICloudCopyStore,
        connection: any VolumeConnection,
        settings: any CatalogBackupSettingsStore,
        clock: any CatalogClock,
        calendar: Calendar = .autoupdatingCurrent,
        isCatalogDamaged: Bool = false,
        reader: NASReader = CatalogBackups.makeReader(),
        partSize: Int = 8 * 1_048_576,
        eventLog: EventLog? = nil,
        randomSeed: UInt64
    ) {
        self.store = store
        self.copier = copier
        self.files = files
        iCloudStore = iCloud
        self.connection = connection
        connectionChecker = ConnectionChecker(store: store, connection: connection, randomSeed: randomSeed)
        self.settings = settings
        self.clock = clock
        self.calendar = calendar
        self.reader = reader
        self.partSize = partSize
        self.eventLog = eventLog
        let fileID = copier?.catalogFileID
        catalogFileID = fileID
        // A restored backup is another file, so what was found before isn't about that one.
        self.isCatalogDamaged = isCatalogDamaged
            || fileID != nil && settings.loadDamagedCatalog() == fileID
        if let fileID {
            settings.noteOpenCatalog(fileID, at: clock.now)
        }
    }

    /// The reader for the backup folder. It makes way for what the user waits for by `userWaits`,
    /// and not by a low priority: macOS slows down reads with that while others use the same
    /// volume (docs/benchmarks/fingerprint-reads.md).
    /// - Parameter userWaits: Nil if the user can't wait for photos, because no catalog is open.
    public static func makeReader(makingWayFor userWaits: UserWaits? = nil) -> NASReader {
        NASReader(maxReads: 1, maxThreads: 4, makesWayFor: userWaits, readsPerTurn: readsPerTurn)
    }

    private var now: Date { clock.now }

    /// What is known now. It never waits for the NAS or iCloud; ask
    /// `refreshICloudUploads()` first for the newest state there.
    public func status() -> CatalogBackupStatus {
        let known = settings.loadHistory()
        let isFolderOn = folderInUse != nil
        let ownFailure = failure?.error
        return CatalogBackupStatus(
            folder: settings.loadFolder(),
            isFolderOff: known.isOff,
            lastBackup: known.lastBackup,
            lastBackupDuration: known.duration,
            isOverdue: isFolderOn && known.isOverdue(at: now),
            failure: ownFailure ?? (isFolderOn ? catalogFailure?.error : nil),
            wasFailureAskedFor: failure?.wasAskedFor ?? false,
            iCloud: iCloudStatus(saysCatalogFailure: !isFolderOn || ownFailure != nil),
            isCatalogDamaged: isCatalogDamaged
        )
    }

    /// How far the running backup is now, or nil if nobody can say: none is running, chidori still
    /// waits for the NAS, the place whose turn it is didn't work out, or the user has switched it
    /// off meanwhile. This never waits, and the backup doesn't notice it. Ask as often as somebody
    /// looks.
    public func progress() -> CatalogBackupProgress? {
        let isWanted = folderInWork.map { $0 == folderInUse } ?? settings.loadICloudCopies().isOn
        guard isRunning, isWanted else {
            return nil
        }
        return meter.progress(at: clock.awakeTime())
    }

    private func note(_ step: CatalogBackupStep) {
        meter.begin(step, at: clock.awakeTime())
        entry?.begin(step, at: clock.awakeTime())
    }

    private func endEntry(_ state: EventState, took: TimeInterval? = nil, cause: LoggedBackupCause? = nil) {
        entry?.end(
            state, at: clock.awakeTime(), byteCount: (try? prepared?.get())?.byteCount, seconds: took, cause: cause)
        entry = nil
    }

    /// Remembers that there is a library, so that chidori never takes a catalog that is gone
    /// for a new installation. Call this as soon as there is one.
    public func rememberLibrary() {
        if !settings.loadHadLibrary(), readLibrary() != nil {
            settings.saveHadLibrary()
        }
    }

    /// The backup folder, unless it is switched off.
    private var folderInUse: FolderLocation? {
        settings.loadHistory().isOff ? nil : settings.loadFolder()
    }

    /// Uses another backup folder from now on. A new backup is then due at once,
    /// and the files in the earlier folder stay. Also switches the folder on.
    /// - Throws: `BackupFolderError`, or what the catalog throws.
    public func setFolder(_ folder: FolderLocation) throws {
        guard folder.volumeIdentity.kind == .network else {
            throw BackupFolderError.onThisMac
        }
        if let library = try library(), library.contains(folder) {
            throw BackupFolderError.insideLibrary
        }
        failure = nil
        mayCopyCatalogAgain()
        guard folder != settings.loadFolder() else {
            setBacksUpToFolder(true)
            return
        }
        knownBackup = nil
        settings.saveFolder(folder)
        settings.saveHistory(CatalogBackupHistory(folderChosen: now))
    }

    /// Switches the backups to the chosen folder on or off. chidori goes on remembering the
    /// folder and its last backup, so after switching it on again the next one is due once
    /// that is a day old, or after a lot of work. A backup that is being made still ends.
    public func setBacksUpToFolder(_ isOn: Bool) {
        var history = settings.loadHistory()
        guard settings.loadFolder() != nil, isOn == history.isOff else {
            return
        }
        failure = nil
        if isOn {
            mayCopyCatalogAgain()
            history.switchOn(at: now)
        } else {
            history.switchOff(at: now)
        }
        settings.saveHistory(history)
    }

    /// Turns the copies in iCloud Drive on or off. The next one is due once the last is a day
    /// old, so the first one at once, or after a lot of work. Copies that are already there stay
    /// when this is turned off.
    public func setCopiesToICloud(_ isOn: Bool) {
        var history = settings.loadICloudCopies()
        guard isOn != history.isOn else {
            return
        }
        iCloudFailure = nil
        iCloudAccessError = nil
        newestICloudCopy = nil
        if isOn {
            mayCopyCatalogAgain()
            history.turnOn(at: now)
        } else {
            history.turnOff(at: now)
        }
        settings.saveICloudCopies(history)
    }

    /// Whoever has just chosen a place wants a backup there now.
    private func mayCopyCatalogAgain() {
        if catalogFailure?.copyingFailedAt != nil {
            catalogFailure?.copyingFailedAt = .distantPast
        }
    }

    /// Whether it is time for the daily backup in one of the places, or for another one after a
    /// lot of work. Ask every few minutes: that way a missed one is made soon after the NAS is back.
    public func isBackupDue() -> Bool {
        let mayUseFolder = folderInUse != nil && !isWaitingToRetry(at: now)
        let mayUseICloud = settings.loadICloudCopies().isOn && !isWaitingToRetryICloud(at: now)
        guard mayUseFolder || mayUseICloud, readLibrary() != nil else {
            return false
        }
        let work = settings.loadWork()
        return mayUseFolder && settings.loadHistory().isDue(at: now, after: work)
            || mayUseICloud && settings.loadICloudCopies().isDue(at: now, after: work)
    }

    /// Makes a backup in the backup folder and in iCloud Drive, as far as they are
    /// switched on, unless one is already being made or there is no library yet.
    /// `status()` tells what went wrong.
    /// - Parameter onlyWhereDue: Leaves out a place where none is due (`isBackupDue`).
    /// - Parameter whenNew: Called when `status()` has something new and the backup isn't over,
    ///   which is whenever a place is done. The backup waits for it, so it must be short.
    /// - Returns: Whether every place it was meant for has a new backup and is
    ///   still chosen and switched on.
    @discardableResult
    public func backUp(onlyWhereDue: Bool = false, whenNew: @Sendable () async -> Void = {}) async -> Bool {
        let (iCloud, work) = (settings.loadICloudCopies(), settings.loadWork())
        let folder = folderInUse.flatMap { folder in
            let isDue = settings.loadHistory().isDue(at: now, after: work) && !isWaitingToRetry(at: now)
            return onlyWhereDue && !isDue ? nil : folder
        }
        let toICloud = iCloud.isOn
            && (!onlyWhereDue || iCloud.isDue(at: now, after: work) && !isWaitingToRetryICloud(at: now))
        // Set before the first `await`. An actor runs other calls while one of
        // them is suspended, so a second backup could start there.
        guard !isRunning, folder != nil || toICloud, let library = readLibrary() else {
            return false
        }
        isRunning = true
        defer { isRunning = false }
        var steps: Set<CatalogBackupStep> = [.preparing]
        if folder != nil { steps.formUnion([.sending, .readingBack]) }
        if toICloud { steps.insert(.copyingToICloud) }
        meter = CatalogBackupMeter(steps: steps, lastTimes: settings.loadHistory().stepTimes)
        // The NAS first, so that nothing about iCloud can hold it up.
        var (isInFolder, isInICloud) = (true, true)
        if let folder {
            isInFolder = await backUp(library, to: folder, isAskedFor: !onlyWhereDue)
            await whenNew()
        }
        if toICloud {
            isInICloud = await copyToICloud()
            await whenNew()
        }
        await removePreparedCopy()
        return isInICloud && isInFolder
    }

    private func backUp(_ library: Library, to folder: FolderLocation, isAskedFor: Bool) async -> Bool {
        let start = clock.awakeTime()
        folderInWork = folder
        defer { folderInWork = nil }
        entry = eventLog.map { BackupEntry(in: $0, LoggedEvent.backupToNAS) }
        let result: Result<PreparedCopy, CatalogBackupError>
        do {
            result = .success(try await makeBackup(of: library, in: folder))
        } catch is CancellationError {
            // That says nothing about the NAS, so what is known about the attempt before stays.
            endEntry(.stopped)
            meter.giveUpNAS()
            return false
        } catch {
            meter.giveUpNAS()
            result = .failure(error as? CatalogBackupError ?? .nasFailed)
        }
        // Whichever folder the user has chosen by now, this one was tried.
        switch result {
        case .success: endEntry(.done, took: seconds(since: start))
        case .failure(let error): endEntry(.failed, cause: LoggedBackupCause(error))
        }
        // The user may have chosen another folder meanwhile. This says nothing
        // about that one.
        guard settings.loadFolder() == folder else {
            return false
        }
        // If it was only switched off, the folder has this backup all the same.
        var history = settings.loadHistory()
        switch result {
        case .success(let copy):
            history.add(
                backupFrom: copy.time, took: seconds(since: start),
                stepTimes: meter.timesOnNAS(at: clock.awakeTime()), work: copy.work)
            settings.saveHistory(history)
            failure = nil
            return !history.isOff
        case .failure(let error) where error.isAboutCatalog && isCopyMissing:
            // `catalogFailure` has it.
            failure = nil
            return false
        case .failure(let error):
            if !history.isOff {
                failure = (error, now, isAskedFor)
            }
            return false
        }
    }

    /// How many seconds something took that began then.
    private func seconds(since start: Duration) -> TimeInterval {
        (clock.awakeTime() - start) / .seconds(1)
    }

    /// Finds the newest backup in both places, for restoring it. Looks there even if they are
    /// switched off, because earlier backups stay.
    public func newestBackup() async -> NewestBackup {
        var found: [(name: CatalogBackupName, path: String)] = []
        var folderProblem: CatalogBackupError?
        if let location = settings.loadFolder() {
            do {
                let volume = Volume(id: 0, identity: location.volumeIdentity)
                let folder = try await mountedFolder(at: location, on: volume, using: readerForUser)
                do {
                    let names = try await nas(using: readerForUser) { try $0.fileNames(in: folder) }
                    let path = VolumeMountPath.absolutePath(mountPath: folder.mount.path, relative: folder.path)
                    found = names.compactMap(CatalogBackupName.init(fileName:)).map { ($0, path + "/" + $0.fileName) }
                } catch {
                    // A damaged catalog may not say where the library is.
                    throw try await reason(for: error, volume: volume, folder: folder, library: try? library())
                }
            } catch is CancellationError {
                // Nobody waits for the answer anymore, and the folder may be fine.
                folderProblem = .notConnected
            } catch {
                folderProblem = error as? CatalogBackupError ?? .nasFailed
            }
        }
        var mayMissICloudCopy = false
        do {
            let files = try await iCloud { try $0.files() }
            found += Self.copies(among: files).map { ($0.name, iCloudStore.path(of: $0.name.fileName)) }
        } catch {
            // Who never used iCloud Drive misses nothing there.
            let known = settings.loadICloudCopies()
            mayMissICloudCopy = known.isOn || known.lastCopy != nil || error as? ICloudCopyError != .unavailable
        }
        // One from the future was made while the Mac's clock was wrong, so how old it is
        // can't be known. It is only better than none.
        let past = found.filter { $0.name.time <= now }
        // Both places usually have the same one. `max` returns the first, in the backup
        // folder, and the other may have to be downloaded.
        let newest = (past.isEmpty ? found : past).max { $0.name.time < $1.name.time }
        return NewestBackup(path: newest?.path, folderProblem: folderProblem, mayMissICloudCopy: mayMissICloudCopy)
    }

    private func isWaitingToRetry(at now: Date) -> Bool {
        if isWaiting(since: catalogFailure?.copyingFailedAt, at: now) {
            return true
        }
        // Trying again after these costs little: while they last, a backup ends
        // before anything is copied.
        let isCheap: Set<CatalogBackupError> = [.notConnected, .folderMissing, .folderInsideLibrary]
        guard let failure, !isCheap.contains(failure.error) else {
            return false
        }
        return isWaiting(since: failure.at, at: now)
    }

    private func isWaiting(since failure: Date?, at now: Date) -> Bool {
        // A clock that was set back must not make this wait longer.
        failure.map { (0..<Self.retryDelay).contains(now.timeIntervalSince($0)) } ?? false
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

    /// Returns nil if there is no library yet or no open catalog, and so nothing to back up.
    private func library() throws -> Library? {
        guard let store, let root = try store.rootFolder(), let volume = try store.volume(id: root.volumeID) else {
            return nil
        }
        return Library(volume: volume, root: root.path)
    }

    /// Also returns nil if the catalog can't be read, which counts as a failure. Reading this
    /// little costs nothing, so there is no wait before the next time.
    private func readLibrary() -> Library? {
        do {
            let library = try library()
            // Whether it can be copied as well, only the next copy tells.
            if catalogFailure?.copyingFailedAt == nil {
                catalogFailure = nil
            }
            return library
        } catch {
            let isDamaged = error as? CatalogError == .damaged
            if isDamaged {
                noteCheck(isDamaged: true)
            }
            catalogFailure = (isDamaged ? .catalogDamaged : .catalogNotCopied, nil)
            // This is newer.
            failure = nil
            iCloudFailure = nil
            return nil
        }
    }

    /// Returns what the backup was made of.
    private func makeBackup(of library: Library, in location: FolderLocation) async throws -> PreparedCopy {
        // The library can have been added after the folder was chosen.
        guard !library.contains(location) else {
            throw CatalogBackupError.folderInsideLibrary
        }
        // The backup folder can be on another volume than the library. The
        // catalog doesn't know that volume, so it has no ID there. Finding its
        // mount only takes the identity.
        let volume = Volume(id: 0, identity: location.volumeIdentity)
        let target = try await mountedFolder(at: location, on: volume)
        do {
            let existing = try await nas { try $0.fileNames(in: target) }
            for name in existing where CatalogBackupName.isUnfinished(fileName: name) {
                // One that can't be removed only takes up space.
                try? await nas { try $0.remove(name, in: target) }
            }
            let backups = existing.compactMap(CatalogBackupName.init(fileName:))
            knownBackup = backups.max { $0.time < $1.time }

            let copy = try await preparedCopy()
            try await send(copy, to: target, besides: backups)
            return copy
        } catch {
            // At once, because finding the reason can take a while.
            meter.giveUpNAS()
            throw try await reason(for: error, volume: volume, folder: target, library: library)
        }
    }

    /// - Throws: `CatalogBackupError`, or `CancellationError`.
    private func mountedFolder(
        at location: FolderLocation, on volume: Volume, using reader: NASReader? = nil
    ) async throws -> MountedBackupFolder {
        let reader = reader ?? self.reader
        let connection = self.connection
        let mount: VolumeMount?
        do {
            mount = try await reader.read { connection.currentMount(of: volume) }
        } catch is NASReadError {
            // Without an answer to this, the volume can't be reached either.
            mount = nil
        }
        guard let mount, VolumeMountPath.isUsable(mount.path) else {
            throw CatalogBackupError.notConnected
        }
        return MountedBackupFolder(mount: mount, path: location.relativePath)
    }

    private func send(
        _ copy: PreparedCopy,
        to folder: MountedBackupFolder,
        besides backups: [CatalogBackupName]
    ) async throws {
        let name = copy.name(notUsedIn: backups)
        let unfinished = name.unfinishedFileName(id: UUID())
        do {
            note(.sending)
            let sent = try await checksum(ofByteCount: copy.byteCount, otherwise: .catalogNotCopied) { offset, count in
                let part = try await self.onMac {
                    try $0.readTemporaryFile(atPath: copy.path, from: offset, count: count)
                }
                if !part.isEmpty {
                    try await self.nas { try $0.write(part, to: unfinished, at: offset, in: folder) }
                }
                return part
            }
            note(.readingBack)
            let arrived = try await checksum(ofByteCount: copy.byteCount, otherwise: .copyDamaged) { offset, count in
                try await self.nas { try $0.read(unfinished, from: offset, count: count, in: folder) }
            }
            guard arrived == sent else {
                throw CatalogBackupError.copyDamaged
            }
            try await nas { try $0.rename(unfinished, to: name.fileName, in: folder) }
        } catch let error as CatalogBackupError where error != .notConnected {
            // Cleaning up can take a while too.
            meter.giveUpNAS()
            if error == .catalogNotCopied {
                // The file on this Mac isn't what it was, so iCloud Drive must not get it either.
                prepared = .failure(error)
                catalogFailure = (error, now)
            }
            // Otherwise the next backup removes it. A NAS that doesn't answer
            // would only make this one wait longer.
            try? await nas { try $0.remove(unfinished, in: folder) }
            throw error
        }
        for old in CatalogBackupName.outdated(among: backups, after: name, in: calendar) {
            // The new backup is complete either way, and the next one tries again.
            try? await nas { try $0.remove(old.fileName, in: folder) }
        }
    }

    /// The SHA-256 checksum of a file that is read part by part until its end. Two copies that end
    /// early at the same place have the same checksum, so the length counts too.
    /// - Parameters:
    ///   - byteCount: How large it must be.
    ///   - wrongLength: Thrown if it ends earlier or later.
    private func checksum(
        ofByteCount byteCount: Int64, otherwise wrongLength: CatalogBackupError,
        parts nextPart: (_ offset: Int64, _ count: Int) async throws -> Data
    ) async throws -> SHA256.Digest {
        var hash = SHA256()
        var offset: Int64 = 0
        while true {
            let part = try await nextPart(offset, partSize)
            guard !part.isEmpty else {
                guard offset == byteCount else {
                    throw wrongLength
                }
                return hash.finalize()
            }
            hash.update(data: part)
            offset += Int64(part.count)
            meter.advance(to: Double(offset) / Double(byteCount), at: clock.awakeTime())
        }
    }

    /// Tells a disconnected NAS from other errors, because an outage can look
    /// like almost anything (decision 0016).
    /// - Throws: `CancellationError` if nobody waits for the answer anymore.
    private func reason(
        for error: any Error, volume: Volume, folder: MountedBackupFolder, library: Library?
    ) async throws -> CatalogBackupError {
        let known = error is NASReadError ? .tookTooLong : error as? CatalogBackupError ?? .nasFailed
        switch known {
        case .tookTooLong, .noPermission, .folderMissing, .nasFailed, .copyDamaged:
            return try await isDisconnected(volume, folder: folder, library: library) ? .notConnected : known
        case .notConnected, .folderInsideLibrary, .nasFull, .macFull, .catalogNotCopied, .catalogDamaged:
            return known
        }
    }

    /// Runs the connection check of decision 0016.
    ///
    /// On the library's volume it reads a photo or video. A volume without the library has
    /// none, so there it reads the newest backup. Any other file would do as well, but this
    /// is the only one chidori knows.
    private func isDisconnected(
        _ volume: Volume, folder: MountedBackupFolder, library: Library?
    ) async throws -> Bool {
        let check = if volume.identity == library?.volume.identity {
            ConnectionCheck(mount: folder.mount)
        } else {
            ConnectionCheck(mount: folder.mount, onlyFile: knownBackup.flatMap {
                try? RelativePath(folder.path.displayPath + "/" + $0.fileName)
            })
        }
        do {
            return try await connectionChecker.run(check, on: volume, using: reader) == .disconnected
        } catch let error as CancellationError {
            throw error
        } catch {
            // The catalog couldn't be read, which says nothing about the NAS.
            return false
        }
    }

    // MARK: - The copy on the Mac

    /// Checks the catalog itself. For right after a launch: a backup would find damage only
    /// when one is due, and that takes longer. `status()` tells what it found.
    ///
    /// This is a short check that doesn't find everything. If the catalog is known to be damaged,
    /// only the thorough one can say that it no longer is.
    public func checkCatalog() async {
        guard let copier else {
            return
        }
        do {
            let (isKnownAsDamaged, damages) = (isCatalogDamaged, damageCount)
            try await mac.read { try copier.checkCatalog(thoroughly: isKnownAsDamaged) }
            noteHealth(since: damages)
        } catch CatalogBackupError.catalogDamaged {
            noteCheck(isDamaged: true)
        } catch {
            // It couldn't be checked, which says nothing about it.
        }
    }

    /// Call this when a change or a read finds the catalog damaged, so that `status()` says so at once.
    /// As after a check, only one that would find the damage takes that back.
    public func noteDamage() {
        noteCheck(isDamaged: true)
    }

    /// Says that a check found nothing, unless damage was found while it ran: it may have looked at
    /// the catalog before.
    /// - Parameter count: `damageCount` from when it began.
    private func noteHealth(since count: Int) {
        if damageCount == count {
            noteCheck(isDamaged: false)
        }
    }

    private func noteCheck(isDamaged: Bool) {
        isCatalogDamaged = isDamaged
        damageCount += isDamaged ? 1 : 0
        let damaged = isDamaged ? catalogFileID : nil
        if settings.loadDamagedCatalog() != damaged {
            settings.saveDamagedCatalog(damaged)
        }
    }

    private struct PreparedCopy {
        let path: String
        let time: Date
        /// What `CatalogWork.photoCount` was right before the copy was made. All of that is in it.
        /// What the user changes meanwhile counts for the next one, whether it is in it or not.
        let work: Int
        /// How many seconds it took to make.
        let duration: TimeInterval
        /// How large the file was when it was checked. A place that gets it makes sure that it still is.
        let byteCount: Int64
        let content: CopiedCatalog

        func name(notUsedIn backups: [CatalogBackupName]) -> CatalogBackupName {
            CatalogBackupName(
                time: time, catalogNumber: content.catalogNumber, annotationCount: content.annotationCount,
                notUsedIn: backups)
        }
    }

    /// Copies the catalog to a temporary file and checks it, once per backup.
    private func preparedCopy() async throws -> PreparedCopy {
        if let prepared {
            return try prepared.get()
        }
        do {
            guard let copier else {
                throw CatalogBackupError.catalogNotCopied
            }
            let folder = try await onMac { try $0.makeTemporaryFolder() }
            temporaryFolder = folder
            let path = folder + "/catalog.sqlite"
            let (time, work, start) = (now, settings.loadWork().photoCount, clock.awakeTime())
            // Not earlier, or waiting for the NAS would look like a part of this.
            note(.preparing)
            let damages = damageCount
            let content = try await mac.read { try copier.copyCatalog(toFileAtPath: path) }
            let byteCount = try await onMac { try $0.temporaryFileSize(atPath: path) }
            guard byteCount > 0 else {
                throw CatalogBackupError.catalogNotCopied
            }
            let copy = PreparedCopy(
                path: path, time: time, work: work, duration: seconds(since: start), byteCount: byteCount,
                content: content)
            prepared = .success(copy)
            catalogFailure = nil
            noteHealth(since: damages)
            return copy
        } catch {
            let error = error as? CatalogBackupError ?? .catalogNotCopied
            prepared = .failure(error)
            if error.isAboutCatalog {
                catalogFailure = (error, now)
            }
            if error == .catalogDamaged {
                noteCheck(isDamaged: true)
            }
            throw error
        }
    }

    /// Whether the running backup tried to copy the catalog and couldn't.
    private var isCopyMissing: Bool {
        if case .failure = prepared { true } else { false }
    }

    private func removePreparedCopy() async {
        prepared = nil
        guard let folder = temporaryFolder else {
            return
        }
        temporaryFolder = nil
        try? await onMac { try $0.removeTemporaryFolder(atPath: folder) }
    }

    // MARK: - iCloud Drive

    private func copyToICloud() async -> Bool {
        // The user may have turned this off while the backup on the NAS was made.
        guard settings.loadICloudCopies().isOn else {
            return false
        }
        // The NAS may have needed the copy on the Mac first. That time counts here too, or the
        // two places couldn't be compared.
        let start = clock.awakeTime() - .seconds((try? prepared?.get())?.duration ?? 0)
        entry = eventLog.map { BackupEntry(in: $0, LoggedEvent.backupToICloud) }
        // Part of the time here too, as above.
        if let duration = (try? prepared?.get())?.duration, duration > 0 {
            entry?.had(.copying, seconds: duration)
        }
        if prepared != nil {
            note(.copyingToICloud)
        }
        var isCanceled = false
        let result: Result<PreparedCopy, ICloudCopyError>
        do {
            result = .success(try await makeICloudCopy())
        } catch let error as CatalogBackupError where error.isAboutCatalog {
            // `catalogFailure` has it.
            endEntry(.failed, cause: LoggedBackupCause(error))
            iCloudFailure = nil
            return false
        } catch {
            isCanceled = error is CancellationError
            result = .failure(error as? ICloudCopyError ?? (error as? CatalogBackupError == .macFull ? .macFull : .failed))
        }
        switch result {
        case .success: endEntry(.done, took: seconds(since: start))
        case .failure where isCanceled: endEntry(.stopped)
        case .failure(let error): endEntry(.failed, cause: LoggedBackupCause(error))
        }
        // The user may have turned this off meanwhile. Then the copy is there all the same.
        var history = settings.loadICloudCopies()
        if case .success(let copy) = result {
            history.add(copyFrom: copy.time, took: seconds(since: start), work: copy.work)
            settings.saveICloudCopies(history)
        }
        guard history.isOn else {
            return false
        }
        switch result {
        case .success(let copy):
            iCloudFailure = nil
            iCloudAccessError = nil
            newestICloudCopy = (copy.time, .waiting)
            return true
        case .failure(let error):
            iCloudFailure = (error, now)
            return false
        }
    }

    /// Returns what the copy was made of.
    private func makeICloudCopy() async throws -> PreparedCopy {
        let existing = Self.copies(among: try await iCloud { try $0.files() })
        let backups = existing.map(\.name)
        let copy = try await preparedCopy()
        // Sending it to the NAS may have failed before its end, or nothing was sent there.
        // It counts as a failure of iCloud Drive, because the backup on the NAS may be fine.
        let byteCount = try? await onMac { try $0.temporaryFileSize(atPath: copy.path) }
        guard byteCount == copy.byteCount else {
            throw ICloudCopyError.catalog(.catalogNotCopied)
        }
        note(.copyingToICloud)
        let name = copy.name(notUsedIn: backups)
        try await iCloud { try $0.add(fileAtPath: copy.path, as: name.fileName) }
        // While uploads fail, new copies must not push out the last one that is
        // really in iCloud.
        let uploaded = existing.filter { $0.upload == .done && $0.name.time <= now }.map(\.name).max { $0.time < $1.time }
        for old in CatalogBackupName.outdated(among: backups, after: name, in: calendar) where old != uploaded {
            // The next copy tries again.
            try? await iCloud { try $0.remove(old.fileName) }
        }
        return copy
    }

    private func isWaitingToRetryICloud(at now: Date) -> Bool {
        if isWaiting(since: catalogFailure?.copyingFailedAt, at: now) {
            return true
        }
        // Without iCloud Drive, an attempt ends before anything is copied.
        guard let iCloudFailure, iCloudFailure.error != .unavailable else {
            return false
        }
        return isWaiting(since: iCloudFailure.at, at: now)
    }

    private static func copies(among files: [ICloudFile]) -> [(name: CatalogBackupName, upload: ICloudUpload)] {
        files.compactMap { file in
            CatalogBackupName(fileName: file.name).map { ($0, file.upload) }
        }
    }

    /// Asks macOS what it has uploaded. The answer is remembered for later, when
    /// iCloud Drive may be off.
    ///
    /// If macOS doesn't answer in time, nothing changes. Should that last, the
    /// copies are overdue at some point.
    public func refreshICloudUploads() async {
        guard settings.loadICloudCopies().isOn else {
            return
        }
        let files: [ICloudFile]
        do {
            files = try await iCloud { try $0.files() }
        } catch {
            if let error = error as? ICloudCopyError {
                iCloudAccessError = error
            }
            return
        }
        iCloudAccessError = nil
        // Loaded only now, because the user may have turned this off meanwhile. Then
        // `update` changes nothing.
        var history = settings.loadICloudCopies()
        // Later ones were made before the clock was set back.
        let copies = Self.copies(among: files).filter { $0.name.time <= now }
        newestICloudCopy = copies.max { $0.name.time < $1.name.time }.map { ($0.name.time, $0.upload) }
        history.update(
            uploaded: copies.filter { $0.upload == .done }.map(\.name.time),
            waiting: copies.filter { $0.upload != .done }.map(\.name.time),
            at: now
        )
        settings.saveICloudCopies(history)
    }

    /// - Parameter saysCatalogFailure: Whether the folder doesn't say it.
    private func iCloudStatus(saysCatalogFailure: Bool) -> ICloudCopyStatus {
        let history = settings.loadICloudCopies()
        guard history.isOn else {
            return ICloudCopyStatus(lastCopy: history.lastCopy, lastCopyDuration: history.copyDuration)
        }
        // If the user removed the last copy, the state of an older one would be
        // shown next to its time.
        let upload = newestICloudCopy.flatMap { newest in
            history.lastCopy.flatMap { newest.time >= $0.addingTimeInterval(-1) ? newest.upload : nil }
        }
        let ownFailure = iCloudAccessError ?? iCloudFailure?.error
        // Only a newer attempt here goes before it.
        let catalogFailure = saysCatalogFailure && iCloudFailure == nil
            ? catalogFailure.map { ICloudCopyError.catalog($0.error) } : nil
        return ICloudCopyStatus(
            isOn: true,
            lastCopy: history.lastCopy,
            lastCopyDuration: history.copyDuration,
            upload: upload,
            lastUploaded: history.lastUploaded,
            isOverdue: history.isOverdue(at: now),
            failure: catalogFailure ?? ownFailure
        )
    }

    // MARK: - Threads for blocking calls

    private func iCloud<Value: Sendable>(
        _ work: @escaping @Sendable (any ICloudCopyStore) throws -> Value
    ) async throws -> Value {
        let store = iCloudStore
        return try await iCloudReader.read { try work(store) }
    }

    private func nas<Value: Sendable>(
        using reader: NASReader? = nil,
        _ work: @escaping @Sendable (any BackupFileStore) throws -> Value
    ) async throws -> Value {
        let files = self.files
        return try await (reader ?? self.reader).read { try work(files) }
    }

    private func onMac<Value: Sendable>(
        _ work: @escaping @Sendable (any BackupFileStore) throws -> Value
    ) async throws -> Value {
        let files = self.files
        return try await mac.read { try work(files) }
    }
}
