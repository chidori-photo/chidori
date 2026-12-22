import ChidoriDomain

/// How photos are shuffled, as the user chose it.
struct ShuffleSettings: Hashable, Sendable {
    var configuration: ShuffleConfiguration
    var includesSubfolders: Bool

    static let uniform = ShuffleSettings(configuration: .uniform, includesSubfolders: false)

    var hasOnlyOneFolderToBalance: Bool { false }
}
