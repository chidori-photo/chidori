import ChidoriServices

/// A backup of the catalog that is running, or that ran last.
struct CatalogBackupRun {
    /// Ends with the backup, and says whether every place that is on has a new one.
    let task: Task<Bool, Never>
    /// What was shown when it began (`AppModel.spokenBackupStatus`).
    let statusBefore: CatalogBackupStatus?
}

/// How long chidori waits before it does something about backups by itself. Tests wait less.
struct CatalogBackupPauses {
    let afterLaunch: Duration
    /// Between two looks whether a backup is due.
    let betweenChecks: Duration
    /// Waits between two looks at a copy that macOS uploads (`AppModel.followICloudUpload`).
    let betweenUploadChecks: @Sendable () async throws -> Void
    /// Waits between two looks at how far the running backup is (`AppModel.followBackup`).
    let betweenProgressChecks: @Sendable () async throws -> Void
}
