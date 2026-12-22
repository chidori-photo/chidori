import ChidoriDomain

/// The strategies as a list to choose from. In `ShuffleConfiguration` each one
/// comes with its options, so it can't be listed there.
enum ShuffleStrategy: CaseIterable, Hashable, Sendable {
    case uniform, stratified, weighted, distributed, hierarchical

    init(_ configuration: ShuffleConfiguration) {
        self = switch configuration {
        case .uniform: .uniform
        case .stratified: .stratified
        case .weighted: .weighted
        case .distributed: .distributed
        case .hierarchical: .hierarchical
        }
    }

    /// Whether the user chooses what is balanced. A hierarchical shuffle always
    /// balances the folder tree.
    var hasGrouping: Bool {
        switch self {
        case .stratified, .weighted, .distributed: true
        case .uniform, .hierarchical: false
        }
    }

    var hasStrength: Bool {
        self == .weighted
    }

    var hasRunLimit: Bool {
        self != .uniform
    }
}
