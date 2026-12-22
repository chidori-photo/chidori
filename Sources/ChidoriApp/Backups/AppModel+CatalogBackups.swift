import ChidoriServices

/// Daily and manual catalog backups. Not implemented yet.
extension AppModel {
    var backsUpCatalog: Bool { true }
    var catalogBackupNotice: String? { nil }

    func runScheduledCatalogBackups() async {}
    func backUpCatalog() async {}
    func refreshCatalogBackupStatus() async {}
}
