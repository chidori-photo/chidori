import Foundation
import ChidoriDomain

/// Why a catalog backup failed. Older backups are never affected.
public enum CatalogBackupError: Error, Equatable, Sendable {
    /// The volume with the backup folder isn't mounted, or was disconnected during
    /// the backup.
    case notConnected
    /// The volume is connected, but the backup folder isn't where it was.
    case folderMissing
    /// The library now includes the backup folder, so backups would be indexed.
    case folderInsideLibrary
    /// The NAS is connected but didn't answer in time.
    case tookTooLong
    /// chidori may not write to the backup folder.
    case noPermission
    case nasFull
    /// Any other problem with the backup folder.
    case nasFailed
    /// What arrived on the NAS isn't what was sent.
    case copyDamaged
    case macFull
    /// The catalog couldn't be copied on the Mac.
    case catalogNotCopied
    /// The catalog itself didn't pass the check.
    case catalogDamaged

    /// Whether this is about the catalog on the Mac, and so about no place for backups.
    public var isAboutCatalog: Bool { self == .catalogNotCopied || self == .catalogDamaged }
}

/// What is in a copy of the catalog.
public struct CopiedCatalog: Equatable, Sendable {
    public let catalogNumber: Int
    /// How much the user has added to it, as one number: labels of photos and folders, ratings,
    /// keywords, keywords of photos, smart collections, folders for them, and names of labels.
    /// Whatever else he can add must count here too, or the last backup that has it can go after
    /// it was lost (decision 0014).
    public let annotationCount: Int

    public init(catalogNumber: Int, annotationCount: Int) {
        self.catalogNumber = catalogNumber
        self.annotationCount = annotationCount
    }
}

/// Port that copies the open catalog.
public protocol CatalogCopier: Sendable {
    /// Copies the catalog as it is now to a new file, while others go on reading
    /// and writing it, and checks the copy. The copy needs no other file next to
    /// it.
    ///
    /// Blocks until the copy is done, which takes seconds for a large catalog.
    /// - Throws: `CatalogBackupError`.
    func copyCatalog(toFileAtPath path: String) throws -> CopiedCatalog
    /// Checks the open catalog itself, without a copy. Also blocks for seconds, while others go on
    /// reading and writing.
    /// - Parameter thoroughly: Makes the same check as for a copy. The other one is faster, but
    ///   misses damage to an index, and rows that name others that aren't there.
    /// - Throws: `CatalogBackupError.catalogDamaged`, or another one if it couldn't be checked.
    func checkCatalog(thoroughly: Bool) throws
    /// Tells the catalog's file from every other one, such as a restored backup in the same
    /// place. Nil for a catalog in memory.
    var catalogFileID: UInt64? { get }
}

/// The backup folder and the mount through which it is reached now.
public struct MountedBackupFolder: Equatable, Sendable {
    public let mount: VolumeMount
    /// Relative to the top of the volume.
    public let path: RelativePath

    public init(mount: VolumeMount, path: RelativePath) {
        self.mount = mount
        self.path = path
    }
}

/// Port for the files of a backup: a temporary copy on the Mac and the backup
/// folder on the NAS, which the user chose.
///
/// Every call can block, so call those with a `folder` through `NASReader`. Each
/// makes sure that it reaches exactly that mount: a folder under `/Volumes` can
/// exist without the NAS behind it (decision 0016), and a backup in there would
/// be on the Mac. None ever creates the backup folder: if it is missing, it was
/// renamed or moved, and a new one would hide that. All throw
/// `CatalogBackupError`.
public protocol BackupFileStore: Sendable {
    /// Makes a new folder on the Mac and returns its path. Removes those that
    /// chidori left behind when it quit during a backup.
    func makeTemporaryFolder() throws -> String
    func removeTemporaryFolder(atPath path: String) throws
    /// Reads up to `count` bytes; fewer only at the end of the file.
    func readTemporaryFile(atPath path: String, from offset: Int64, count: Int) throws -> Data
    /// How many bytes that file has.
    func temporaryFileSize(atPath path: String) throws -> Int64

    /// Returns the names of the files in the backup folder.
    func fileNames(in folder: MountedBackupFolder) throws -> [String]
    /// Writes one part of a file and waits until the NAS has stored it. The part
    /// at the start creates the file, which must not exist yet.
    func write(_ data: Data, to name: String, at offset: Int64, in folder: MountedBackupFolder) throws
    /// Reads up to `count` bytes back from the NAS, never from the Mac's memory;
    /// fewer only at the end of the file.
    func read(_ name: String, from offset: Int64, count: Int, in folder: MountedBackupFolder) throws -> Data
    /// Renames a file. Fails if there already is something with the new name.
    func rename(_ name: String, to newName: String, in folder: MountedBackupFolder) throws
    /// Removes a file. A folder with that name stays.
    func remove(_ name: String, in folder: MountedBackupFolder) throws
}

/// Port for what chidori remembers about backups on the Mac: the folder the user
/// chose, whether it is switched off, when the last backup was made, and how much was
/// changed since. That must be known while the NAS is away too.
public protocol CatalogBackupSettingsStore: Sendable {
    /// Nil until the user has chosen a folder.
    func loadFolder() -> FolderLocation?
    func saveFolder(_ folder: FolderLocation)
    /// Whether the backups to that folder are off, and when the last one was made. They are on
    /// without having been asked, so whoever has a folder from before there was a switch keeps
    /// them.
    func loadHistory() -> CatalogBackupHistory
    func saveHistory(_ history: CatalogBackupHistory)
    /// Whether copies go to iCloud Drive as well, and when that last happened.
    func loadICloudCopies() -> ICloudCopyHistory
    func saveICloudCopies(_ history: ICloudCopyHistory)
    /// The file (`CatalogCopier.catalogFileID`) that didn't pass its last check, or nil if it did.
    func loadDamagedCatalog() -> UInt64?
    func saveDamagedCatalog(_ fileID: UInt64?)
    /// Whether there was ever a catalog with a library.
    func loadHadLibrary() -> Bool
    func saveHadLibrary()
    /// How much the user has changed so far. The catalog doesn't know that, and neither do the
    /// names of the backups: they say how much there is, which is the same after 500 photos got
    /// another label.
    func loadWork() -> CatalogWork
    func saveWork(_ work: CatalogWork)
}

extension CatalogBackupSettingsStore {
    /// Whether there was a catalog, as far as the Mac remembers. This looks at no backup, so
    /// it is known at once and also while the NAS is away.
    ///
    /// A place for backups can only be chosen with a library, whether it is still on or not.
    /// Those who chose one before chidori remembered the library itself have only that.
    public var rememberCatalog: Bool {
        loadHadLibrary() || loadFolder() != nil || loadHistory().lastBackup != nil
            || loadICloudCopies().isOn || loadICloudCopies().lastCopy != nil
    }

    /// Adds a change by the user that is saved in the catalog. It is remembered at once, because
    /// chidori can quit at any moment. The catalog calls this for one change after the other
    /// (`CatalogDatabase.noteWork`), so none is lost between loading and saving.
    public func noteWork(onPhotos count: Int, at now: Date) {
        var work = loadWork()
        work.add(photos: count, at: now)
        saveWork(work)
    }

    /// Notes which catalog was opened (`CatalogWork.open`). Call this before anything in it can be changed.
    func noteOpenCatalog(_ fileID: UInt64, at now: Date) {
        var work = loadWork()
        work.open(catalog: fileID, at: now)
        saveWork(work)
    }
}
