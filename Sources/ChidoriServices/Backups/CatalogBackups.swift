import Foundation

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

/// Backs up the catalog to the NAS (decisions 0005 and 0014). Not implemented yet.
public actor CatalogBackups {
    public init(
        store: any CatalogStore,
        copier: any CatalogCopier,
        files: any BackupFileStore,
        connection: any VolumeConnection,
        history: any CatalogBackupHistoryStore,
        clock: any CatalogClock,
        reader: NASReader = NASReader(maxReads: 1, maxThreads: 4),
        partSize: Int = 8 * 1_048_576
    ) {}

    public func status() -> CatalogBackupStatus { CatalogBackupStatus() }
    public func isBackupDue() -> Bool { false }
    public func backUp() async {}
}
