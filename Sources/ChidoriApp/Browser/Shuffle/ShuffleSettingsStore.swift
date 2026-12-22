import Foundation

/// Keeps the shuffle settings and presets in the app's settings as JSON, or in
/// memory for previews and tests.
///
/// The two have a key each, so changing one never writes the other. Every preset
/// is a JSON text of its own in a list, so one that can't be read leaves the
/// others alone. Reading never writes: whatever an older chidori doesn't
/// understand is still there when a newer one is opened again.
struct ShuffleSettingsStore: Sendable {
    static let settingsKey = "shuffleSettings"
    static let presetsKey = "shufflePresets"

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
        settings: ShuffleSettings = .uniform, presets: ShufflePresets = ShufflePresets()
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

    func loadPresets() -> ShufflePresets {
        let saved = read(Self.presetsKey) as? [Any] ?? []
        var named: [NamedShufflePreset] = []
        var unreadable: [Data] = []
        // `case let ... as Data` skips anything that isn't data. chidori saves nothing else.
        for case let data as Data in saved {
            if let preset = try? JSONDecoder().decode(NamedShufflePreset.self, from: data) {
                named.append(preset)
            } else {
                unreadable.append(data)
            }
        }
        return ShufflePresets(named: named, unreadable: unreadable)
    }

    /// Saves all presets. The ones that couldn't be read follow after the others.
    func save(_ presets: ShufflePresets) {
        write(Self.presetsKey, presets.named.compactMap(Self.json) + presets.unreadable)
    }

    /// Never nil for settings and presets, because JSON can hold all their values.
    private static func json(_ value: some Encodable) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(value)
    }
}
