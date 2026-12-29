// Covers features/app/development-builds.feature and features/app/releases.feature.
import Foundation
import SQLite3
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Points Application Support and Caches at a temporary folder, so these tests
/// go through the app's real path rules without touching the user's folders.
private final class TemporaryLibraryFileManager: FileManager, @unchecked Sendable {
    let library: URL

    init(library: URL) {
        self.library = library
        super.init()
    }

    override func urls(
        for directory: FileManager.SearchPathDirectory,
        in domainMask: FileManager.SearchPathDomainMask
    ) -> [URL] {
        switch directory {
        case .applicationSupportDirectory:
            [library.appendingPathComponent("Application Support", isDirectory: true)]
        case .cachesDirectory:
            [library.appendingPathComponent("Caches", isDirectory: true)]
        default:
            []
        }
    }
}

/// Every file below `directory` with its contents, keyed by relative path.
private func files(below directory: URL) throws -> [String: Data] {
    var contents: [String: Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: directory.path) {
        let url = directory.appendingPathComponent(path)
        if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            contents[path] = try Data(contentsOf: url)
        }
    }
    return contents
}

/// Leaves out the two files SQLite keeps beside a catalog for its write-ahead
/// log. Whether they remain after closing it is up to SQLite.
private func withoutLogFiles(_ paths: some Sequence<String>) -> Set<String> {
    Set(paths.filter { !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm") })
}

/// Records a migration that no version of chidori has, as a newer one would.
/// The app tests don't link GRDB, so this uses the SQLite C library directly.
private func addUnknownMigration(toCatalogAt url: URL) {
    execute("INSERT INTO grdb_migrations (identifier) VALUES ('v999_from_a_newer_version')", inCatalogAt: url)
}

private func execute(_ sql: String, inCatalogAt url: URL) {
    var connection: OpaquePointer?
    #expect(sqlite3_open(url.path, &connection) == SQLITE_OK)
    #expect(sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK)
    #expect(sqlite3_close(connection) == SQLITE_OK)
}

private let installedApp = URL(fileURLWithPath: "/Applications/Chidori.app", isDirectory: true)

@Test func onlyTheReleaseIdentifierMakesAReleaseBuild() {
    #expect(AppBuild(bundleIdentifier: "io.github.chidori-photo.chidori", location: installedApp) == .release)
    let others: [String?] = [
        nil,
        "",
        "Chidori",
        "com.apple.dt.xctest.tool",
        "io.github.chidori-photo",
        "io.github.chidori-photo.chidori.dev",
        "IO.GitHub.chidori-photo.chidori",
    ]
    for identifier in others {
        let build = AppBuild(bundleIdentifier: identifier, location: installedApp)
        #expect(build == .development, "\(identifier ?? "nil")")
    }
}

@Test func aReleaseOutsideApplicationsIsADevelopmentBuild() {
    let others = [
        "/tmp/check/Chidori.app",
        "/Users/example/Applications/Chidori.app",
        "/Users/example/Library/Application Support/Chidori Releases/0.0.1/Chidori.app",
        "/Applications/Chidori copy.app",
        "/Applications/Utilities/Chidori.app",
        "/Applications",
    ]
    for path in others {
        let location = URL(fileURLWithPath: path, isDirectory: true)
        let build = AppBuild(bundleIdentifier: AppBuild.releaseBundleIdentifier, location: location)
        #expect(build == .development, "\(path)")
    }
}

@Test func thisTestProcessIsADevelopmentBuild() {
    #expect(AppBuild.current == .development)
}

@Test func eachBuildHasItsOwnCatalogAndCacheFolders() {
    let support = URL(fileURLWithPath: "/Users/example/Library/Application Support", isDirectory: true)
    let caches = URL(fileURLWithPath: "/Users/example/Library/Caches", isDirectory: true)

    #expect(AppCatalogLocation.databaseURL(in: support, build: .release).path
        == "/Users/example/Library/Application Support/Chidori/catalog.sqlite")
    #expect(AppCacheLocation.cacheDirectoryURL(in: caches, build: .release).path
        == "/Users/example/Library/Caches/Chidori")
    #expect(AppCatalogLocation.databaseURL(in: support, build: .development).path
        == "/Users/example/Library/Application Support/Chidori Dev/catalog.sqlite")
    #expect(AppCacheLocation.cacheDirectoryURL(in: caches, build: .development).path
        == "/Users/example/Library/Caches/Chidori Dev")
}

@Test func aDevelopmentBuildLeavesTheReleaseCatalogAndCacheAlone() async throws {
    let library = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: library) }
    let fileManager = TemporaryLibraryFileManager(library: library)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))

    do {
        let release = try AppEnvironment.openDefault(build: .release, thumbnailCacheSettingsStore: .ephemeral(), fileManager: fileManager)
        _ = try release.addRootFolder.execute(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
        // It notes in the index that it is done.
        await release.thumbnailCleanup?.waitUntilDone()
    }
    let before = try files(below: library)
    #expect(withoutLogFiles(before.keys) == [
        "Application Support/Chidori/catalog.sqlite",
        "Caches/Chidori/thumbnail-cache.sqlite",
    ])

    let development = try AppEnvironment.openDefault(build: .development, thumbnailCacheSettingsStore: .ephemeral(), fileManager: fileManager)
    #expect(try development.catalogStore.rootFolder() == nil)
    _ = try development.addRootFolder.execute(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Samples"))
    )

    await development.thumbnailCleanup?.waitUntilDone()
    let after = try files(below: library)
    #expect(after.filter { before.keys.contains($0.key) } == before)
    #expect(withoutLogFiles(after.keys).subtracting(before.keys) == [
        "Application Support/Chidori Dev/catalog.sqlite",
        "Caches/Chidori Dev/thumbnail-cache.sqlite",
    ])
}

/// `just run` starts the app without naming a build, as this test does.
@Test func theAppOpensTheDevelopmentFoldersUnlessItIsTheRelease() async throws {
    // Never open anything without a build outside the temporary folder.
    try #require(AppBuild.current == .development)
    let library = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: library) }

    let environment = try AppEnvironment.openDefault(
        thumbnailCacheSettingsStore: .ephemeral(),
        fileManager: TemporaryLibraryFileManager(library: library)
    )

    await environment.thumbnailCleanup?.waitUntilDone()
    #expect(withoutLogFiles(try files(below: library).keys) == [
        "Application Support/Chidori Dev/catalog.sqlite",
        "Caches/Chidori Dev/thumbnail-cache.sqlite",
    ])
}

/// Covers "Each build has a log of its own" in features/app/event-log.feature, and that the app connects
/// the log with the changes to photos.
@MainActor
@Test func theEventLogIsBesideTheCatalogAndHearsOfMyChanges() async throws {
    // As above.
    try #require(AppBuild.current == .development)
    let library = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: library) }
    let log = AppEventLog(directory: {
        try AppCatalogLocation.defaultEventLogDirectoryURL(
            build: .current, fileManager: TemporaryLibraryFileManager(library: library))
    })
    #expect(try files(below: library).isEmpty, "nothing is opened before the first event")
    let model = AppModel(eventLog: log, makeFileManager: { TemporaryLibraryFileManager(library: library) })
    await model.start()
    let environment = try #require(model.environment)
    let root = try environment.addRootFolder.execute(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Harbor")))
    let catalog = try #require(environment.catalogStore as? any CatalogStore & CatalogWriter)
    try catalog.upsertMediaItems([MediaItemDraft(
        volumeID: root.volumeID, folderID: root.id, kind: .photo, path: RelativePath("Harbor/a.jpg"),
        metadata: .photo(PhotoMetadata(width: 10, height: 20)), fileSize: 100, modifiedAt: 1_000, dateAdded: 1)])
    let photo = try catalog.mediaItems(inFolder: root.id)
    _ = try await model.changePhotos(using: environment) { try $0.setColorLabels(photo, label: .red) }

    await log.log.waitUntilSaved()
    #expect(try await log.log.entries(limit: 10).map(\.event) == [.labels(ChangedPhotos(
        action: LoggedAction(.setLabel(.red)), photoCount: 1, folder: LoggedFolder(path: "Harbor", id: root.id),
        firstChange: 1, lastChange: 1))])
    #expect(try files(below: library).keys.contains("Application Support/Chidori Dev/event-log.sqlite"))
}

/// Up to version 0.1.27, chidori kept its seed in the settings.
@MainActor
@Test func eachLaunchHasASeedOfItsOwnAndSavesNone() async throws {
    // As above.
    try #require(AppBuild.current == .development)
    let library = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: library) }
    // A name that is a path keeps the settings in that file.
    let suite = library.appendingPathComponent("settings").path
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = "shuffleSeed"
    defaults.set(Data("42".utf8), forKey: key)
    let store = ShuffleSettingsStore(defaults: defaults)
    func launch() async throws -> OrderingSessions {
        let model = AppModel(
            shuffleSettingsStore: store,
            makeFileManager: { TemporaryLibraryFileManager(library: library) })
        await model.start()
        return try #require(model.environment?.shuffle.sessions)
    }
    let first = try await launch()
    let seed = await first.seed
    #expect(seed != ShuffleSeed(rawValue: 42))
    await first.use(ShuffleSeed(rawValue: 43))
    #expect(defaults.data(forKey: key) == Data("42".utf8))
    let second = try await launch().seed
    #expect(![42, 43, seed.rawValue].contains(second.rawValue))
}

/// As the app itself opens it. `OpeningTextTests` has what the window makes of it.
@MainActor
@Test func theAppIsToldThatItsCatalogIsUpgraded() throws {
    // As above.
    try #require(AppBuild.current == .development)
    let library = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: library) }
    let model = AppModel(makeFileManager: { TemporaryLibraryFileManager(library: library) })
    let upgrades = OpenCounter()
    _ = try model.openEnvironment { upgrades.increment() }
    #expect(upgrades.value == 0, "a new catalog")
    let url = try AppCatalogLocation.defaultDatabaseURL(
        build: .development, fileManager: TemporaryLibraryFileManager(library: library))
    // As before migration 12.
    execute("""
        DROP INDEX idx_media_items_folder_modified_at;
        DELETE FROM grdb_migrations WHERE identifier = 'v12_sort_by_date_modified';
        """, inCatalogAt: url)
    _ = try model.openEnvironment { upgrades.increment() }
    #expect(upgrades.value == 1)
}

@Test func onlyADevelopmentBuildSaysSoInItsWindowTitle() {
    #expect(AppBuild.release.windowTitle == "chidori")
    #expect(AppBuild.development.windowTitle == "chidori – Development build")
}

@Test func theVersionTextNamesTheVersionAndTheCatalog() {
    #expect(AppBuild.release.versionText(version: "0.1.3", catalogNumber: 8) == "0.1.3, catalog v8")
    #expect(AppBuild.development.versionText(version: nil, catalogNumber: 9)
        == "Development build, catalog v9")
    // Only a release has a version, whatever an Info.plist says.
    #expect(AppBuild.development.versionText(version: "0.1.3", catalogNumber: 9)
        == "Development build, catalog v9")
}

@MainActor
@Test func aCatalogWithUnknownChangesIsExplainedAndLeftAlone() async throws {
    let library = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: library) }
    let fileManager = TemporaryLibraryFileManager(library: library)
    let release = try AppEnvironment.openDefault(build: .release, thumbnailCacheSettingsStore: .ephemeral(), fileManager: fileManager)
    await release.thumbnailCleanup?.waitUntilDone()
    addUnknownMigration(
        toCatalogAt: try AppCatalogLocation.defaultDatabaseURL(build: .release, fileManager: fileManager)
    )
    let before = try files(below: library)

    let model = AppModel(
        openEnvironment: { try AppEnvironment.openDefault(build: .release, thumbnailCacheSettingsStore: .ephemeral(), fileManager: fileManager) },
        thumbnailCacheSettingsStore: .ephemeral(),
        sortPreferenceStore: .ephemeral()
    )
    await model.start()

    guard case .failed(let error) = model.phase else {
        Issue.record("expected the catalog to be refused")
        return
    }
    #expect(error == .catalogHasUnknownChanges)
    #expect(error.userMessage == "This catalog has changes that this version of chidori doesn't know. A newer version probably made them. The catalog wasn't changed. Open it with the newer version.")
    #expect(try files(below: library) == before)
}
