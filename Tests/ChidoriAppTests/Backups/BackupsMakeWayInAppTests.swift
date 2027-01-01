// Covers backups that make way for what the user waits for, in
// features/catalog/catalog-backup.feature.
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriApp
@testable import ChidoriServices

/// The share isn't connected, so the backup ends once it has looked for it. That is its first call.
@Test(.timeLimit(.minutes(5)))
func aBackupMakesWayForWhatTheUserWaitsFor() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let share = try #require(VolumeIdentity(networkServer: "server", share: "share"))
    let settings = EphemeralCatalogBackupSettingsStore()
    let held = OpenCounter()
    let userWaits = UserWaits { _ in held.increment() }
    let mountResolver = FakeMountResolver(path: nil)
    let environment = try AppEnvironment.open(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        mountResolver: mountResolver,
        connection: FakeVolumeConnection(mountResolver: mountResolver),
        userWaits: userWaits,
        thumbnailCacheDirectoryURL: directory.appendingPathComponent("Thumbnails"),
        backupStores: .inside(directory),
        catalogBackupSettings: settings
    )
    try addLibraryRoot(to: environment)
    // Not earlier, or the catalog would count as lost.
    settings.saveFolder(FolderLocation(volumeIdentity: share, relativePath: try RelativePath("backups")))
    let backups = try #require(environment.catalogBackups)

    // As a thumbnail in view does, or the photo in Loupe view.
    let wait = userWaits.makeWait()
    wait.set(isWaiting: true)
    let ended = OpenCounter()
    let backup = Task {
        await backups.backUp()
        ended.increment()
    }
    await waitUntil { held.value == 1 || ended.value == 1 }
    #expect(ended.value == 0)
    #expect(mountResolver.lookups.isEmpty)

    wait.set(isWaiting: false)
    await backup.value
    #expect(await backups.status().failure == .notConnected)
}
