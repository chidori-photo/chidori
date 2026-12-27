import Foundation
import ChidoriDomain

/// Keeps the shuffle settings, what was chosen last for each option, and the seed in the
/// app's settings as JSON, or in memory for previews and tests.
///
/// Each has a key of its own, so one that can't be read leaves the others alone. Reading
/// settings and options never writes, so what can't be read stays until the user changes
/// something.
struct ShuffleSettingsStore: Sendable {
    static let settingsKey = "shuffleSettings"
    static let optionsKey = "shuffleOptions"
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
        settings: ShuffleSettings = .uniform, seed: ShuffleSeed? = nil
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

    /// What was chosen last for each option. Settings of versions up to 0.1.21 were saved
    /// without that, and the settings in use always count, so their options replace it.
    func loadOptions() -> ShuffleOptions {
        let saved = (read(Self.optionsKey) as? Data).flatMap {
            try? JSONDecoder().decode(ShuffleOptions.self, from: $0)
        }
        var options = saved ?? ShuffleOptions()
        options.remember(loadSettings())
        return options
    }

    func save(_ options: ShuffleOptions) {
        guard let data = Self.json(options) else { return }
        write(Self.optionsKey, data)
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
