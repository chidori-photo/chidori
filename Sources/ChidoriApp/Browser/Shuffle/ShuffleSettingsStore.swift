import Foundation
import ChidoriDomain

/// Keeps the shuffle settings and presets in the app's settings as JSON, or in
/// memory for previews and tests.
///
/// The two have a key each, so changing one never writes the other. Every preset
/// is a JSON text of its own in a list, so one that can't be read leaves the
/// others alone. Reading never writes, so what can't be read stays until the user
/// changes something.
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

    /// A stub: every launch has another seed.
    func seed(orSaving makeSeed: () -> ShuffleSeed) -> ShuffleSeed {
        makeSeed()
    }

    func save(_ seed: ShuffleSeed) {}

    /// Never nil for settings and presets, because JSON can hold all their values.
    private static func json(_ value: some Encodable) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(value)
    }
}
