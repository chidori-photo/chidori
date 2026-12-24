import ChidoriDomain

/// How photos are shuffled, as the user chose it: one choice for the whole app
/// (decision 0019).
///
/// Swift writes `Codable` by itself, because both properties have it. The saved
/// configuration includes a version, so the settings need none of their own.
struct ShuffleSettings: Hashable, Codable, Sendable {
    var configuration: ShuffleConfiguration
    /// Whether the photos of all folders below the open one are shuffled in.
    var includesSubfolders = false

    /// The settings of an app that was never told anything else.
    static let uniform = ShuffleSettings(configuration: .uniform, includesSubfolders: false)

    /// Whether the settings only make sense with the photos of subfolders.
    var needsSubfolders: Bool { false }

    /// Whether the settings balance folders, but only the open folder is shown.
    ///
    /// All photos then are in one group, so the result is like a uniform shuffle.
    /// That does no harm, so such settings are allowed. The app says so instead of
    /// changing the user's choice.
    var hasOnlyOneFolderToBalance: Bool {
        guard !includesSubfolders else { return false }
        return switch configuration.grouping {
        // A hierarchical shuffle has the grouping `folder` too.
        case .folder, .topLevelFolder: true
        case nil, .captureYear, .captureMonth, .captureDay, .colorLabel, .kind: false
        }
    }
}
