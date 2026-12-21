import Foundation
import ChidoriDomain

enum ThumbnailCacheSettingsError: Error, Equatable, Sendable {
    case invalidCap(Int64)
    case updateFailed

    var userMessage: String {
        ""
    }
}

struct ThumbnailCacheSettings: Equatable, Sendable {
    static let defaultCapBytes: Int64 = 0
    static let minimumCapBytes: Int64 = 0
    static let maximumCapBytes: Int64 = 0
    static let presets: [Int64] = []
    static let `default` = ThumbnailCacheSettings(validatedCapBytes: 0)

    let capBytes: Int64

    init(capBytes: Int64) throws {
        self.capBytes = capBytes
    }

    private init(validatedCapBytes: Int64) {
        self.capBytes = validatedCapBytes
    }

    var highWaterBytes: Int64 { capBytes }
    var lowWaterBytes: Int64 { 0 }

    static func clamped(_ bytes: Int64) -> ThumbnailCacheSettings {
        ThumbnailCacheSettings(validatedCapBytes: bytes)
    }

    func makeBudget() throws -> ThumbnailCacheBudget {
        try ThumbnailCacheBudget(highWaterBytes: 1, lowWaterBytes: 0)
    }
}

struct ThumbnailCacheSettingsStore: Sendable {
    static let defaultsKey = "thumbnailCacheCapBytes"

    init(defaults: UserDefaults = .standard) {
    }

    func load() -> ThumbnailCacheSettings {
        .default
    }

    func save(_ settings: ThumbnailCacheSettings) {
    }
}

extension AppModel {
    /// Stub: updates and persists the thumbnail cache cap.
    func updateThumbnailCacheCap(_ capBytes: Int64) async {
    }
}
