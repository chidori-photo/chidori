// Covers "I change a lot" in features/catalog/catalog-backup.feature.
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// The labels go the way from the window to the catalog, which has to count them.
@MainActor
@Test(.timeLimit(.minutes(5)))
func labelingManyPhotosLeadsToAnotherBackupByItself() async throws {
    let clock = FakeClock(1_800_000_000_000)
    let app = try BackupApp(clock: clock)
    defer { app.remove() }
    let model = app.model
    await model.start()
    let environment = try #require(model.environment)
    let writer = try #require(environment.catalogStore as? any CatalogWriter)
    let root = try #require(try environment.catalogStore.rootFolder())
    try writer.upsertMediaItems((1...250).map { number in
        try MediaItemDraft(
            volumeID: root.volumeID, folderID: root.id, kind: .photo,
            path: RelativePath("Library/\(number).jpg"),
            metadata: .photo(PhotoMetadata(width: 10, height: 20)), fileSize: 10, modifiedAt: 1_000, dateAdded: 1)
    })
    let photos = try environment.catalogStore.mediaItems(inFolder: root.id)
    let schedule = Task { await model.runScheduledCatalogBackups() }
    defer { schedule.cancel() }
    let first = clock.now
    await waitUntil { model.catalogBackupStatus?.lastBackup == first && !model.isBackingUpCatalog }
    clock.advance(bySeconds: 120 * 60)

    for label in [ChidoriDomain.Label.red, .green] {
        _ = try await environment.undoableChanges.make(after: 0) { try $0.setColorLabels(photos, label: label) }
    }
    // Each photo twice. At once, because chidori can quit at any moment.
    try #require(app.settings.loadWork().photoCount == 500)
    let backups = try #require(environment.catalogBackups)
    #expect(await !backups.isBackupDue(), "I may not be done yet")
    clock.advance(bySeconds: 3 * 60)

    let second = clock.now
    await waitUntil { model.catalogBackupStatus?.lastBackup == second && !model.isBackingUpCatalog }
    #expect(app.backupCount() == 2)
    schedule.cancel()
    await schedule.value
}
