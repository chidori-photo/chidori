import Foundation
import ChidoriDomain

/// The name of a saved preset: never empty, and without spaces around it.
///
/// `RawRepresentable` with a `String` gives it `Codable` for free. Reading fails
/// if the initializer returns nil.
struct ShufflePresetName: RawRepresentable, Hashable, Codable, Sendable {
    let rawValue: String

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        self.rawValue = trimmed
    }
}

/// Shuffle settings that the user saved under a name.
struct NamedShufflePreset: Hashable, Identifiable, Codable, Sendable {
    /// Stays the same when the preset is renamed.
    let id: UUID
    fileprivate(set) var name: ShufflePresetName
    let settings: ShuffleSettings
}

/// The presets that come with chidori. They can't be changed.
enum BuiltInShufflePreset: CaseIterable, Hashable, Sendable {
    case uniform, balancedFolders, balancedCaptureYears, hierarchicalFolders

    /// All presets that balance include subfolders: a single folder has no other
    /// folders to balance, and rarely photos of many years.
    var settings: ShuffleSettings {
        switch self {
        case .uniform:
            .uniform
        case .balancedFolders:
            ShuffleSettings(configuration: .stratified(by: .folder), includesSubfolders: true)
        case .balancedCaptureYears:
            ShuffleSettings(configuration: .stratified(by: .captureYear), includesSubfolders: true)
        case .hierarchicalFolders:
            ShuffleSettings(configuration: .hierarchical(), includesSubfolders: true)
        }
    }
}

/// Any preset, for lists that show both kinds.
enum ShufflePreset: Hashable, Identifiable, Sendable {
    case builtIn(BuiltInShufflePreset)
    case named(NamedShufflePreset)

    enum ID: Hashable, Sendable {
        case builtIn(BuiltInShufflePreset)
        case named(UUID)
    }

    var id: ID {
        switch self {
        case let .builtIn(preset): .builtIn(preset)
        case let .named(preset): .named(preset.id)
        }
    }

    var name: String {
        switch self {
        case let .builtIn(preset): ShuffleText.name(preset)
        case let .named(preset): preset.name.rawValue
        }
    }

    var settings: ShuffleSettings {
        switch self {
        case let .builtIn(preset): preset.settings
        case let .named(preset): preset.settings
        }
    }
}

/// Why a preset can't have a name.
enum ShufflePresetNameProblem: Error, Hashable {
    case empty
    /// Has the existing name as it is spelled in the list.
    case taken(by: String)
}

/// All presets, in the order in which lists show them.
///
/// It is a value: a change makes a new one, which counts once it is saved with
/// `ShuffleSettingsStore`. Only presets the user named have a `UUID`, so the
/// built-in ones can't be passed to `rename` or `delete`.
struct ShufflePresets: Equatable, Sendable {
    private(set) var named: [NamedShufflePreset]
    /// Saved presets that this version of chidori can't read, as they were found,
    /// so that saving the others doesn't lose them.
    let unreadable: [Data]

    init(named: [NamedShufflePreset] = [], unreadable: [Data] = []) {
        self.named = named
        self.unreadable = unreadable
    }

    var all: [ShufflePreset] {
        BuiltInShufflePreset.allCases.map(ShufflePreset.builtIn) + named.map(ShufflePreset.named)
    }

    /// The first preset with exactly these settings. Several may have the same.
    func preset(matching settings: ShuffleSettings) -> ShufflePreset? {
        all.first { $0.settings == settings }
    }

    /// Why a preset can't be saved with this name, or nil if it can.
    ///
    /// - Parameter id: The preset to be renamed, whose own name isn't taken.
    func nameProblem(_ text: String, renaming id: UUID? = nil) -> ShufflePresetNameProblem? {
        // `throws(...)` names the only type of error, so `catch` knows it.
        do throws(ShufflePresetNameProblem) {
            _ = try checkedName(text, renaming: id)
            return nil
        } catch {
            return error
        }
    }

    /// Adds a preset at the end. `@discardableResult` allows to ignore what it returns.
    @discardableResult
    mutating func save(
        _ settings: ShuffleSettings, as text: String, id: UUID = UUID()
    ) throws(ShufflePresetNameProblem) -> NamedShufflePreset {
        let preset = NamedShufflePreset(id: id, name: try checkedName(text), settings: settings)
        named.append(preset)
        return preset
    }

    /// Renames a preset. Does nothing if it doesn't exist anymore.
    mutating func rename(_ id: UUID, to text: String) throws(ShufflePresetNameProblem) {
        let name = try checkedName(text, renaming: id)
        guard let index = named.firstIndex(where: { $0.id == id }) else { return }
        named[index].name = name
    }

    mutating func delete(_ id: UUID) {
        named.removeAll { $0.id == id }
    }

    private func checkedName(
        _ text: String, renaming id: UUID? = nil
    ) throws(ShufflePresetNameProblem) -> ShufflePresetName {
        guard let name = ShufflePresetName(rawValue: text) else { throw .empty }
        let others = all.filter { id == nil || $0.id != id.map(ShufflePreset.ID.named) }
        // This also treats "é" as one character or as "e" with an accent alike.
        if let other = others.first(where: {
            $0.name.compare(name.rawValue, options: .caseInsensitive) == .orderedSame
        }) {
            throw .taken(by: other.name)
        }
        return name
    }
}
