import Foundation
import ChidoriDomain

/// Typed failures for the user-set thumbnail cache limit.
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
            return ""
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
    static let presets: [Int64] = [
        256 * megabyte,
        512 * megabyte,
        1 * gigabyte,
        2 * gigabyte,
        4 * gigabyte,
        8 * gigabyte,
        16 * gigabyte,
        32 * gigabyte,
        64 * gigabyte,
    ]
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
        let bounded = min(max(bytes, minimumCapBytes), maximumCapBytes)
        let nearest = presets.min { lhs, rhs in
            let left = abs(lhs - bounded)
            let right = abs(rhs - bounded)
            if left != right {
                return left < right
            }
            return lhs < rhs
        } ?? defaultCapBytes
        return ThumbnailCacheSettings(validatedCapBytes: nearest)
    }

    static func choices(with current: Int64) -> [Int64] { [] }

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
                return ThumbnailCacheSettings.clamped(settings.capBytes)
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
        let requested = ThumbnailCacheSettings.clamped(capBytes)
        pendingThumbnailCacheCapBytes = requested.capBytes
        guard !isDrainingThumbnailCacheCapUpdates else {
            return
        }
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
    case removing
    case unreadable
}

extension AppModel {
    func refreshThumbnailSpace() async { thumbnailSpace = .unreadable }

    @discardableResult
    func emptyThumbnailCache() -> Task<Void, Never>? { nil }
}
