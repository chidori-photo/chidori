import Foundation
import ChidoriDomain

struct ShufflePresetName: Hashable, Sendable {
    let rawValue: String
}

struct NamedShufflePreset: Hashable, Identifiable, Sendable {
    let id: UUID
    var name: ShufflePresetName
    let settings: ShuffleSettings
}

enum BuiltInShufflePreset: CaseIterable, Hashable, Sendable {
    case uniform, balancedFolders, balancedCaptureYears, hierarchicalFolders
}

enum ShufflePreset: Hashable, Identifiable, Sendable {
    case builtIn(BuiltInShufflePreset)
    case named(NamedShufflePreset)

    enum ID: Hashable, Sendable {
        case builtIn(BuiltInShufflePreset)
        case named(UUID)
    }

    var id: ID { .builtIn(.uniform) }
    var name: String { "" }
    var settings: ShuffleSettings { .uniform }
}

enum ShufflePresetNameProblem: Error, Hashable {
    case empty
    case taken(by: String)
}

struct ShufflePresets: Equatable, Sendable {
    private(set) var named: [NamedShufflePreset] = []
    var unreadableCount: Int { 0 }
    var all: [ShufflePreset] { [] }

    func nameProblem(
        _ text: String, renaming id: UUID? = nil
    ) -> ShufflePresetNameProblem? { nil }

    @discardableResult
    mutating func save(
        _ settings: ShuffleSettings, as text: String, id: UUID = UUID()
    ) throws(ShufflePresetNameProblem) -> NamedShufflePreset {
        NamedShufflePreset(id: id, name: ShufflePresetName(rawValue: text), settings: .uniform)
    }

    mutating func rename(_ id: UUID, to text: String) throws(ShufflePresetNameProblem) {}
    mutating func delete(_ id: UUID) {}
    func preset(matching settings: ShuffleSettings) -> ShufflePreset? { nil }
}
