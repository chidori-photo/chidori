// Covers features/thumbnails/thumbnail-cache-settings.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private func makeSettingsDefaults() throws -> (UserDefaults, String) {
    let suite = "chidori.cache-settings.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return (defaults, suite)
}

@Test func cacheSettingsDefaultBoundsAndPresets() throws {
    let settings = ThumbnailCacheSettings.default
    #expect(settings.capBytes == 2 * 1_073_741_824)
    #expect(settings.highWaterBytes == 2 * 1_073_741_824)
    #expect(settings.lowWaterBytes == 1_610_612_736)
    let budget = try settings.makeBudget()
    #expect(budget.highWaterBytes == settings.capBytes)
    #expect(budget.lowWaterBytes == settings.lowWaterBytes)
    #expect(ThumbnailCacheSettings.presets.contains(ThumbnailCacheSettings.defaultCapBytes))
    #expect(ThumbnailCacheSettings.presets == [1, 2, 4, 16, 64].map { $0 * 1_073_741_824 })

    #expect(throws: ThumbnailCacheSettingsError.invalidCap(1024)) {
        _ = try ThumbnailCacheSettings(capBytes: 1024)
    }
    #expect(throws: ThumbnailCacheSettingsError.invalidCap(ThumbnailCacheSettings.maximumCapBytes + 1)) {
        _ = try ThumbnailCacheSettings(capBytes: ThumbnailCacheSettings.maximumCapBytes + 1)
    }
    #expect(ThumbnailCacheSettings.clamped(1).capBytes == ThumbnailCacheSettings.minimumCapBytes)
    #expect(ThumbnailCacheSettings.clamped(ThumbnailCacheSettings.maximumCapBytes + 1).capBytes
        == ThumbnailCacheSettings.maximumCapBytes)
    #expect(ThumbnailCacheSettings.clamped(512 * 1_048_576).capBytes == 512 * 1_048_576)
}

@Test func ephemeralCacheSettingsStoreNeverTouchesUserDefaults() throws {
    let custom = try ThumbnailCacheSettings(capBytes: 512 * 1_048_576)
    let store = ThumbnailCacheSettingsStore.ephemeral()
    #expect(store.load() == .default)
    store.save(custom)
    #expect(store.load() == custom)

    let independent = ThumbnailCacheSettingsStore.ephemeral(initial: custom)
    #expect(independent.load() == custom)
    independent.save(.default)
    #expect(independent.load() == .default)
    #expect(store.load() == custom)
}

@Test func cacheSettingsStoreRoundTripsAndFallsBackForInvalidStoredValues() throws {
    let (defaults, suite) = try makeSettingsDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ThumbnailCacheSettingsStore(defaults: defaults)
    #expect(store.load() == .default)

    let custom = try ThumbnailCacheSettings(capBytes: 4 * 1_073_741_824)
    store.save(custom)
    #expect(store.load() == custom)

    defaults.set(1_024, forKey: ThumbnailCacheSettingsStore.defaultsKey)
    #expect(store.load() == .default)

    defaults.set("not-a-number", forKey: ThumbnailCacheSettingsStore.defaultsKey)
    #expect(store.load() == .default)
}

@MainActor
@Test func appModelPersistsAndAppliesThumbnailCacheCap() async throws {
    let (defaults, suite) = try makeSettingsDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ThumbnailCacheSettingsStore(defaults: defaults)
    let model = AppModel(
        openEnvironment: { throw AppStartupError.unexpected },
        thumbnailCacheSettingsStore: store
    )
    #expect(model.thumbnailCacheSettings == .default)

    await model.updateThumbnailCacheCap(4 * 1_073_741_824)
    #expect(model.thumbnailCacheSettings.capBytes == 4 * 1_073_741_824)
    #expect(store.load().capBytes == 4 * 1_073_741_824)

    await model.updateThumbnailCacheCap(1)
    #expect(model.thumbnailCacheSettings.capBytes == ThumbnailCacheSettings.minimumCapBytes)
    #expect(store.load().capBytes == ThumbnailCacheSettings.minimumCapBytes)

    let reloaded = AppModel(
        openEnvironment: { throw AppStartupError.unexpected },
        thumbnailCacheSettingsStore: store
    )
    #expect(reloaded.thumbnailCacheSettings.capBytes == ThumbnailCacheSettings.minimumCapBytes)
    let saved = try ThumbnailCacheSettings(capBytes: 512 * 1_048_576)
    store.save(saved)

    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        thumbnailCacheSettingsStore: store
    )
    let started = AppModel(
        openEnvironment: { environment },
        thumbnailCacheSettingsStore: store
    )
    await started.start()
    #expect(started.thumbnailCacheSettings == saved)
    #expect(started.thumbnailCacheSettingsError == nil)
    #expect(await environment.thumbnailService.currentBudget == (try saved.makeBudget()))

    await started.updateThumbnailCacheCap(1_073_741_824)
    #expect(started.thumbnailCacheSettings.capBytes == 1_073_741_824)
    #expect(store.load().capBytes == 1_073_741_824)
    #expect(started.thumbnailCacheSettingsError == nil)
    #expect(await environment.thumbnailService.currentBudget.highWaterBytes == 1_073_741_824)
}

@Test func savedCacheLimitIsInEffectBeforeTheFirstThumbnail() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let saved = try ThumbnailCacheSettings(capBytes: 4 * ThumbnailCacheSettings.gigabyte)

    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        thumbnailCacheSettingsStore: .ephemeral(initial: saved)
    )

    #expect(await environment.thumbnailService.currentBudget == (try saved.makeBudget()))
}

@MainActor
@Test func limitChangedWhileTheAppOpensIsApplied() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ThumbnailCacheSettingsStore.ephemeral()
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        thumbnailCacheSettingsStore: store
    )
    let opened = AppTestGate()
    let model = AppModel(
        openEnvironment: {
            opened.blockUntilOpen()
            return environment
        },
        thumbnailCacheSettingsStore: store
    )
    let start = Task { await model.start() }
    await waitUntil { model.hasStarted }
    await model.updateThumbnailCacheCap(ThumbnailCacheSettings.minimumCapBytes)
    opened.open()
    await start.value

    #expect(await environment.thumbnailService.currentBudget.highWaterBytes
        == ThumbnailCacheSettings.minimumCapBytes)
}

@MainActor
@Test func limitChangedBackWhileTheAppOpensIsApplied() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ThumbnailCacheSettingsStore.ephemeral()
    let databaseURL = directory.appendingPathComponent("Chidori/catalog.sqlite")
    let mayReadLimit = AppTestGate()
    defer { mayReadLimit.open() }
    let mayFinish = AppTestGate()
    defer { mayFinish.open() }
    let (limitWasRead, limitRead) = AsyncStream<Void>.makeStream()
    let model = AppModel(
        openEnvironment: {
            defer { limitRead.finish() }
            mayReadLimit.blockUntilOpen()
            let environment = try makeTestEnvironment(
                databaseURL: databaseURL,
                thumbnailCacheSettingsStore: store
            )
            limitRead.finish()
            mayFinish.blockUntilOpen()
            return environment
        },
        thumbnailCacheSettingsStore: store
    )
    let start = Task { await model.start() }
    await waitUntil { model.hasStarted }
    await model.updateThumbnailCacheCap(ThumbnailCacheSettings.minimumCapBytes)
    mayReadLimit.open()
    for await _ in limitWasRead {}
    await model.updateThumbnailCacheCap(ThumbnailCacheSettings.defaultCapBytes)
    mayFinish.open()
    await start.value

    let environment = try #require(model.environment)
    #expect(await environment.thumbnailService.currentBudget
        == (try ThumbnailCacheSettings.default.makeBudget()))
}

@MainActor
@Test func limitChangedWhileTheOpenedAppAppliesAnotherIsApplied() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let index = BlockingThumbnailCacheIndex()
    let service = ThumbnailService(
        generator: NoopThumbnailGenerator(),
        fileStore: NoopThumbnailFileStore(),
        cacheIndex: index,
        clock: FakeClock(1),
        budget: try ThumbnailCacheSettings.default.makeBudget()
    )
    let environment = withThumbnailService(
        try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite")
        ),
        service: service
    )
    let saved = try ThumbnailCacheSettings(capBytes: 4 * ThumbnailCacheSettings.gigabyte)
    let model = AppModel(
        openEnvironment: { environment },
        thumbnailCacheSettingsStore: .ephemeral(initial: saved)
    )
    index.armBlockingEntries()
    let start = Task {
        await model.start()
        // If starting never applied the saved limit, this ends the wait below.
        index.stopWaitingForEntries()
    }
    // This loop has no elements to go through. It ends when the stream does.
    for await _ in index.entriesStartedOrStopped {}
    #expect(index.hasStartedEntries)
    // The service is applying the saved limit. Choose another one meanwhile.
    let change = Task {
        // Both tasks run on the main actor, one at a time. So the inner one
        // starts only when the call below has finished or has to wait, and by
        // then the model knows the new limit.
        Task { index.releaseEntries() }
        await model.updateThumbnailCacheCap(ThumbnailCacheSettings.minimumCapBytes)
    }
    await change.value
    await start.value

    #expect(model.thumbnailCacheSettings.capBytes == ThumbnailCacheSettings.minimumCapBytes)
    #expect(await service.currentBudget.highWaterBytes == ThumbnailCacheSettings.minimumCapBytes)
}

private struct NoopThumbnailGenerator: ThumbnailGenerator {
    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec,
        cancellation: ReadCancellation
    ) throws -> Data {
        Data([0xFF, 0xD8, 0xFF, 0xD9])
    }
}

private struct NoopThumbnailFileStore: ThumbnailFileStore {
    func readThumbnail(for key: ThumbnailKey) throws -> Data? { nil }
    func writeThumbnail(_ data: Data, for key: ThumbnailKey) throws {}
    func removeThumbnail(for key: ThumbnailKey) throws {}
}

private final class BlockingThumbnailCacheIndex: ThumbnailCacheIndex, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = AppTestGate()
    private var blockNextEntries = false
    private var entriesStarted = false
    /// Has no elements; it ends when a blocked read starts or
    /// `stopWaitingForEntries` is called. `for await` over it waits for that
    /// without a time limit.
    let entriesStartedOrStopped: AsyncStream<Void>
    private let entriesContinuation: AsyncStream<Void>.Continuation

    init() {
        (entriesStartedOrStopped, entriesContinuation) = AsyncStream.makeStream()
    }

    func stopWaitingForEntries() {
        entriesContinuation.finish()
    }

    func armBlockingEntries() {
        lock.lock()
        blockNextEntries = true
        entriesStarted = false
        lock.unlock()
    }

    var hasStartedEntries: Bool {
        lock.lock()
        defer { lock.unlock() }
        return entriesStarted
    }

    func releaseEntries() {
        gate.open()
    }

    func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? { nil }
    func upsert(_ entry: ThumbnailCacheEntry) throws {}
    func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {}
    func oldestEntries(limit: Int) throws -> [ThumbnailCacheEntry] {
        let shouldBlock: Bool = {
            lock.lock()
            defer { lock.unlock() }
            if blockNextEntries {
                blockNextEntries = false
                entriesStarted = true
                return true
            }
            return false
        }()
        if shouldBlock {
            entriesContinuation.finish()
            gate.blockUntilOpen()
        }
        return []
    }
    // Always over the limit, so every budget change looks for entries to remove.
    func totalBytes() throws -> Int64 { .max }
    func remove(
        keys: [ThumbnailKey],
        deletingFile deleteFile: (ThumbnailKey) throws -> Void
    ) throws {}
}

private func withThumbnailService(
    _ environment: AppEnvironment,
    service: ThumbnailService
) -> AppEnvironment {
    AppEnvironment(
        catalogStore: environment.catalogStore,
        folderLocationResolver: environment.folderLocationResolver,
        addRootFolder: environment.addRootFolder,
        chooseIndexScope: environment.chooseIndexScope,
        chooseIndexSubtrees: environment.chooseIndexSubtrees,
        getIndexCoverage: environment.getIndexCoverage,
        getVolumeStatus: environment.getVolumeStatus,
        getLibrarySnapshot: environment.getLibrarySnapshot,
        getLibraryFolders: environment.getLibraryFolders,
        listSubfolders: environment.listSubfolders,
        getFolderContents: environment.getFolderContents,
        getFolderContentsPage: environment.getFolderContentsPage,
        getMediaItems: environment.getMediaItems,
        setFolderColorLabel: environment.setFolderColorLabel,
        undoableChanges: environment.undoableChanges,
        photoKeywords: environment.photoKeywords,
        filterMediaItems: environment.filterMediaItems,
        shuffle: environment.shuffle,
        resolveMediaItemAction: environment.resolveMediaItemAction,
        mediaItemActionPerformer: environment.mediaItemActionPerformer,
        indexer: environment.indexer,
        thumbnailService: service,
        thumbnailRequestBuilder: environment.thumbnailRequestBuilder,
        thumbnailDecoding: environment.thumbnailDecoding,
        largePhotos: environment.largePhotos
    )
}

@Test func aLimitThatIsNoLongerOfferedStays() throws {
    let (defaults, suite) = try makeSettingsDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ThumbnailCacheSettingsStore(defaults: defaults)
    let gigabyte = ThumbnailCacheSettings.gigabyte

    for before in [256, 512, 8 * 1_024, 32 * 1_024].map({ $0 * ThumbnailCacheSettings.megabyte }) {
        defaults.set(before, forKey: ThumbnailCacheSettingsStore.defaultsKey)
        #expect(store.load().capBytes == before)
        #expect(ThumbnailCacheSettings.choices(with: before)
            == ([1, 2, 4, 16, 64].map { $0 * gigabyte } + [before]).sorted())
    }
    #expect(ThumbnailCacheSettings.choices(with: 2 * gigabyte) == ThumbnailCacheSettings.presets)
}

@MainActor
@Test func overlappingCacheCapChangesKeepTheLatestSelection() async throws {
    let (defaults, suite) = try makeSettingsDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ThumbnailCacheSettingsStore(defaults: defaults)
    let index = BlockingThumbnailCacheIndex()
    let oldBudget = try ThumbnailCacheSettings.default.makeBudget()
    let service = ThumbnailService(
        generator: NoopThumbnailGenerator(),
        fileStore: NoopThumbnailFileStore(),
        cacheIndex: index,
        clock: FakeClock(1),
        budget: oldBudget
    )
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let base = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite")
    )
    let environment = withThumbnailService(base, service: service)
    let model = AppModel(
        openEnvironment: { environment },
        thumbnailCacheSettingsStore: store
    )
    await model.start()
    index.armBlockingEntries()

    let first = Task { await model.updateThumbnailCacheCap(1_073_741_824) }
    await waitUntil { index.hasStartedEntries }
    await model.updateThumbnailCacheCap(2 * 1_073_741_824)
    index.releaseEntries()
    await first.value
    await waitUntil { model.thumbnailCacheSettings.capBytes == 2 * 1_073_741_824 }
    #expect(model.thumbnailCacheSettings.capBytes == 2 * 1_073_741_824)
    #expect(store.load().capBytes == 2 * 1_073_741_824)
    #expect(await service.currentBudget == oldBudget)
}
