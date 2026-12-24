import Foundation
import ChidoriDomain

/// Keeps the shuffle settings, the presets and the seed in the app's settings as JSON,
/// or in memory for previews and tests.
///
/// Each has a key of its own, so changing one never writes the others. Every preset
/// is a JSON text of its own in a list, so one that can't be read leaves the
/// others alone. Reading settings and presets never writes, so what can't be read stays
/// until the user changes something.
struct ShuffleSettingsStore: Sendable {
    static let settingsKey = "shuffleSettings"
    static let presetsKey = "shufflePresets"
    static let seedKey = "shuffleSeed"

    private let read: @Sendable (_ key: String) -> Any?
    private let write: @Sendable (_ key: String, _ value: Any) -> Void

    /// Has no default value, so that no test or preview uses the real settings by
    /// accident.
    init(defaults: UserDefaults) {
        /// `UserDefaults` is safe to use from any thread, but Swift doesn't know
        /// that. `@unchecked` vouches for it.
        struct Box: @unchecked Sendable {
            let defaults: UserDefaults
        }
        let box = Box(defaults: defaults)
        read = { box.defaults.object(forKey: $0) }
        write = { box.defaults.set($1, forKey: $0) }
    }

    /// A store that forgets everything when the app quits.
    static func ephemeral(
        settings: ShuffleSettings = .uniform, presets: ShufflePresets = ShufflePresets(),
        seed: ShuffleSeed? = nil
    ) -> Self {
        /// `@unchecked` because the compiler can't see that the lock protects `values`.
        final class Memory: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [String: Any] = [:]

            func value(_ key: String) -> Any? {
                lock.withLock { values[key] }
            }

            func set(_ value: Any, for key: String) {
                lock.withLock { values[key] = value }
            }
        }
        let memory = Memory()
        let store = ShuffleSettingsStore(
            read: { memory.value($0) }, write: { memory.set($1, for: $0) })
        store.save(settings)
        store.save(presets)
        if let seed { store.save(seed) }
        return store
    }

    private init(
        read: @escaping @Sendable (String) -> Any?,
        write: @escaping @Sendable (String, Any) -> Void
    ) {
        self.read = read
        self.write = write
    }

    /// The saved settings, or uniform if there are none that can be read.
    func loadSettings() -> ShuffleSettings {
        guard let data = read(Self.settingsKey) as? Data,
              let settings = try? JSONDecoder().decode(ShuffleSettings.self, from: data)
        else {
            return .uniform
        }
        return settings
    }

    /// Whether settings saved up to version 0.1.3 included the photos of subfolders. That
    /// is a setting of its own now (`FolderSortPreferenceStore`).
    var savedSettingsIncludeSubfolders: Bool {
        struct OldSettings: Decodable {
            /// Those versions used the settings only if it could read this too.
            let configuration: ShuffleConfiguration
            let includesSubfolders: Bool
        }
        guard let data = read(Self.settingsKey) as? Data else { return false }
        return (try? JSONDecoder().decode(OldSettings.self, from: data))?.includesSubfolders ?? false
    }

    func save(_ settings: ShuffleSettings) {
        guard let data = Self.json(settings) else { return }
        write(Self.settingsKey, data)
    }

    /// The saved presets, without any that can't be read.
    func loadPresets() -> ShufflePresets {
        let saved = read(Self.presetsKey) as? [Data] ?? []
        // `compactMap` leaves out every nil.
        return ShufflePresets(named: saved.compactMap {
            try? JSONDecoder().decode(NamedShufflePreset.self, from: $0)
        })
    }

    func save(_ presets: ShufflePresets) {
        write(Self.presetsKey, presets.named.compactMap(Self.json))
    }

    /// The seed for all folders. If none is saved that can be read, this makes one and
    /// saves it at once. Otherwise each launch would show the photos in another order.
    func seed(orSaving makeSeed: () -> ShuffleSeed) -> ShuffleSeed {
        if let data = read(Self.seedKey) as? Data,
           let seed = try? JSONDecoder().decode(ShuffleSeed.self, from: data) {
            return seed
        }
        let seed = makeSeed()
        save(seed)
        return seed
    }

    func save(_ seed: ShuffleSeed) {
        guard let data = Self.json(seed) else { return }
        write(Self.seedKey, data)
    }

    /// Never nil for what is saved here, because JSON can hold all its values.
    private static func json(_ value: some Encodable) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(value)
    }
}
