import ChidoriDomain

/// The strategies as a list to choose from.
enum ShuffleStrategy: CaseIterable, Hashable, Sendable {
    case uniform, stratified, weighted, distributed, hierarchical

    init(_ configuration: ShuffleConfiguration) { self = .uniform }

    var hasGrouping: Bool { false }
    var hasStrength: Bool { false }
    var hasRunLimit: Bool { false }
}
