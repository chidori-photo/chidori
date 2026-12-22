import Foundation
import ChidoriDomain

/// Why a catalog backup failed. Older backups are never affected.
public enum CatalogBackupError: Error, Equatable, Sendable {
    /// The volume isn't mounted, or was disconnected during the backup.
    case notConnected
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
}

/// Port that copies the open catalog.
public protocol CatalogCopier: Sendable {
    /// Copies the catalog as it is now to a new file, while others go on reading
    /// and writing it, and checks the copy. The copy needs no other file next to
    /// it.
    ///
    /// Blocks until the copy is done, which takes seconds for a large catalog.
    /// - Returns: The catalog number of the copy.
    /// - Throws: `CatalogBackupError`.
    func copyCatalog(toFileAtPath path: String) throws -> Int
}

/// The name of the backup folder on the NAS.
public let backupFolderName = "chidori backups"

/// Port for the files of a backup: a temporary copy on the Mac and the backup
/// folder on the NAS.
///
/// The backup folder is called `backupFolderName` and is at the top of the volume
/// with the library. The library is always a folder inside that volume, so
/// backups are never indexed.
///
/// Every call can block, so call those with a `mount` through `NASReader`. Each
/// makes sure that it reaches exactly that mount: a folder under `/Volumes` can
/// exist without the NAS behind it (decision 0016), and a backup in there would
/// be on the Mac. All throw `CatalogBackupError`.
public protocol BackupFileStore: Sendable {
    /// Makes a new folder on the Mac and returns its path. Removes those that
    /// chidori left behind when it quit during a backup.
    func makeTemporaryFolder() throws -> String
    func removeTemporaryFolder(atPath path: String) throws
    /// Reads up to `count` bytes; fewer only at the end of the file.
    func readTemporaryFile(atPath path: String, from offset: Int64, count: Int) throws -> Data

    /// Returns the names of the files in the backup folder, and makes the folder
    /// if it isn't there.
    func openBackupFolder(on mount: VolumeMount) throws -> [String]
    /// Writes one part of a file and waits until the NAS has stored it. The part
    /// at the start creates the file, which must not exist yet.
    func write(_ data: Data, to name: String, at offset: Int64, on mount: VolumeMount) throws
    /// Reads up to `count` bytes back from the NAS, never from the Mac's memory;
    /// fewer only at the end of the file.
    func read(_ name: String, from offset: Int64, count: Int, on mount: VolumeMount) throws -> Data
    /// Renames a file. Fails if there already is something with the new name.
    func rename(_ name: String, to newName: String, on mount: VolumeMount) throws
    /// Removes a file. A folder with that name stays.
    func remove(_ name: String, on mount: VolumeMount) throws
}

/// Port that remembers the backup history on the Mac, so that it is known while
/// the NAS is away.
public protocol CatalogBackupHistoryStore: Sendable {
    func load() -> CatalogBackupHistory
    func save(_ history: CatalogBackupHistory)
}
