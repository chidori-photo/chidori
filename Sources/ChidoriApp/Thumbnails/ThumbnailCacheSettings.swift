import Foundation
import os
import ChidoriDomain
import ChidoriServices

/// Never log paths here.
private let logger = Logger(subsystem: "photo.chidori", category: "thumbnails")

/// Typed failures of what the settings do with the thumbnail cache.
enum ThumbnailCacheSettingsError: Error, Equatable, Sendable {
    case invalidCap(Int64)
    case updateFailed
    case emptyingFailed

    var userMessage: String {
        switch self {
        case .invalidCap:
            return "Choose a cache limit between 256 MB and 64 GB."
        case .updateFailed:
            return "Couldn't update the thumbnail cache limit. Check the local cache folder, then try again."
        case .emptyingFailed:
            return "Couldn't remove all thumbnails. Check the permissions of ~/Library/Caches, then try again."
        }
    }
}

/// Validated thumbnail cache cap and derived high/low water marks.
struct ThumbnailCacheSettings: Equatable, Sendable {
    static let megabyte: Int64 = 1_048_576
    static let gigabyte: Int64 = 1_073_741_824
    static let defaultCapBytes: Int64 = 2 * gigabyte
    static let minimumCapBytes: Int64 = 256 * megabyte
    static let maximumCapBytes: Int64 = 64 * gigabyte
    static let presets: [Int64] = [1, 2, 4, 16, 64].map { $0 * gigabyte }
    static let `default` = ThumbnailCacheSettings(validatedCapBytes: defaultCapBytes)

    let capBytes: Int64

    init(capBytes: Int64) throws {
        guard capBytes >= Self.minimumCapBytes, capBytes <= Self.maximumCapBytes else {
            throw ThumbnailCacheSettingsError.invalidCap(capBytes)
        }
        self.capBytes = capBytes
    }

    private init(validatedCapBytes: Int64) {
        self.capBytes = validatedCapBytes
    }

    var highWaterBytes: Int64 { capBytes }
    var lowWaterBytes: Int64 { capBytes - capBytes / 4 }

    static func clamped(_ bytes: Int64) -> ThumbnailCacheSettings {
        ThumbnailCacheSettings(validatedCapBytes: min(max(bytes, minimumCapBytes), maximumCapBytes))
    }

    /// The limits to choose from. There used to be more, so the current one may be another.
    static func choices(with current: Int64) -> [Int64] {
        presets.contains(current) ? presets : (presets + [current]).sorted()
    }

    func makeBudget() throws -> ThumbnailCacheBudget {
        try ThumbnailCacheBudget(
            highWaterBytes: highWaterBytes,
            lowWaterBytes: lowWaterBytes
        )
    }
}

/// Persists the thumbnail cache cap in the app's user defaults or, for
/// previews and tests, an in-memory slot.
/// `UserDefaults` is thread-safe; the unchecked conformance lets AppModel hold it.
struct ThumbnailCacheSettingsStore: @unchecked Sendable {
    static let defaultsKey = "thumbnailCacheCapBytes"
    private let loadValue: @Sendable () -> ThumbnailCacheSettings
    private let saveValue: @Sendable (ThumbnailCacheSettings) -> Void

    init(defaults: UserDefaults = .standard) {
        // UserDefaults is thread-safe; a tiny unchecked box lets the
        // @Sendable closures capture it under Swift 6 strict concurrency.
        final class DefaultsBox: @unchecked Sendable {
            let defaults: UserDefaults

            init(_ defaults: UserDefaults) {
                self.defaults = defaults
            }
        }
        let box = DefaultsBox(defaults)
        loadValue = {
            if let stored = box.defaults.object(forKey: Self.defaultsKey) as? NSNumber,
               let settings = try? ThumbnailCacheSettings(capBytes: stored.int64Value) {
                return settings
            }
            return .default
        }
        saveValue = { settings in
            box.defaults.set(settings.capBytes, forKey: Self.defaultsKey)
        }
    }

    private init(
        load: @escaping @Sendable () -> ThumbnailCacheSettings,
        save: @escaping @Sendable (ThumbnailCacheSettings) -> Void
    ) {
        loadValue = load
        saveValue = save
    }

    /// A volatile in-memory store that never reads or writes `UserDefaults`.
    static func ephemeral(initial: ThumbnailCacheSettings = .default) -> Self {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var value: ThumbnailCacheSettings

            init(_ value: ThumbnailCacheSettings) {
                self.value = value
            }

            func get() -> ThumbnailCacheSettings {
                lock.lock()
                defer { lock.unlock() }
                return value
            }

            func set(_ newValue: ThumbnailCacheSettings) {
                lock.lock()
                value = newValue
                lock.unlock()
            }
        }
        let box = Box(initial)
        return ThumbnailCacheSettingsStore(
            load: { box.get() },
            save: { box.set($0) }
        )
    }

    func load() -> ThumbnailCacheSettings {
        loadValue()
    }

    func save(_ settings: ThumbnailCacheSettings) {
        saveValue(settings)
    }
}

/// Updates the live thumbnail cache limit and persists the choice.
extension AppModel {
    func updateThumbnailCacheCap(_ capBytes: Int64) async {
        pendingThumbnailCacheCapBytes = ThumbnailCacheSettings.clamped(capBytes).capBytes
        // Whoever is applying a limit already takes this one next.
        guard !isDrainingThumbnailCacheCapUpdates else {
            return
        }
        await applyPendingThumbnailCacheCaps()
        // Not above, where it would keep a higher limit from stopping the removal.
        await refreshThumbnailSpace()
    }

    private func applyPendingThumbnailCacheCaps() async {
        isDrainingThumbnailCacheCapUpdates = true
        defer { isDrainingThumbnailCacheCapUpdates = false }
        while let desiredBytes = pendingThumbnailCacheCapBytes {
            pendingThumbnailCacheCapBytes = nil
            let desired = ThumbnailCacheSettings.clamped(desiredBytes)
            guard desired != thumbnailCacheSettings else {
                continue
            }
            guard let environment else {
                thumbnailCacheSettings = desired
                thumbnailCacheSettingsStore.save(desired)
                thumbnailCacheSettingsError = nil
                continue
            }
            do {
                try await environment.thumbnailService.updateBudget(try desired.makeBudget())
                thumbnailCacheSettings = desired
                thumbnailCacheSettingsStore.save(desired)
                thumbnailCacheSettingsError = nil
            } catch {
                thumbnailCacheSettingsError = .updateFailed
            }
        }
    }
}

/// How much space the thumbnails use, as far as the settings know.
enum ThumbnailSpace: Equatable, Sendable {
    case notRead
    case used(Int64)
    /// Thumbnails are being removed, so any number would be out of date at once.
    case removing
    /// The index of the cache is damaged, so the cache doesn't work.
    case unreadable
}

/// The space that thumbnails use, and emptying their cache.
extension AppModel {
    /// Reads the space used. If thumbnails are being removed, waits for the end of that.
    func refreshThumbnailSpace() async {
        guard let environment, environment.keepsThumbnails else {
            return
        }
        let service = environment.thumbnailService
        if await service.isRemovingThumbnails {
            thumbnailSpace = .removing
            await service.waitUntilThumbnailsAreRemoved()
        }
        do {
            lastReadThumbnailSpace = .used(try await service.usedBytes())
        } catch ThumbnailCacheError.damaged {
            lastReadThumbnailSpace = .unreadable
        } catch {
            // Another copy of chidori may be using the index. That passes, so the last number
            // stays until the next reading.
            logger.error("Failed reading the space of thumbnails: \(error)")
        }
        thumbnailSpace = lastReadThumbnailSpace
    }

    /// Removes all cached thumbnails in the background, even if the settings are closed
    /// meanwhile. Those that the window shows are in memory, so they stay.
    @discardableResult
    func emptyThumbnailCache() -> Task<Void, Never>? {
        guard let service = environment?.thumbnailService, !isEmptyingThumbnailCache else {
            return nil
        }
        isEmptyingThumbnailCache = true
        thumbnailSpace = .removing
        thumbnailCacheSettingsError = nil
        // Low, so that the photos the user looks at meanwhile come first.
        return Task(priority: .utility) {
            do {
                try await service.emptyCache()
                Announcement.post("Removed all thumbnails")
            } catch {
                thumbnailCacheSettingsError = .emptyingFailed
            }
            isEmptyingThumbnailCache = false
            await refreshThumbnailSpace()
        }
    }
}
