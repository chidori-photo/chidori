import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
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
    #expect(ThumbnailCacheSettings.presets.first == ThumbnailCacheSettings.minimumCapBytes)
    #expect(ThumbnailCacheSettings.presets.last == ThumbnailCacheSettings.maximumCapBytes)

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
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite")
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
