import ChidoriDomain

/// How photos are shuffled, as the user chose it: one choice for the whole app
/// (decision 0019).
///
/// Swift writes `Codable` by itself, because the property has it. The saved
/// configuration includes a version, so the settings need none of their own. Up to
/// version 0.1.3, they also had `includesSubfolders`, which reading ignores.
struct ShuffleSettings: Hashable, Codable, Sendable {
    var configuration: ShuffleConfiguration

    /// The settings of an app that was never told anything else.
    static let uniform = ShuffleSettings(configuration: .uniform)

    /// Whether the settings balance folders, which only makes sense with the photos of
    /// subfolders. In a single folder, all photos are in one group, so the result is like
    /// a uniform shuffle.
    var needsSubfolders: Bool {
        switch configuration.grouping {
        // A hierarchical shuffle has the grouping `folder` too.
        case .folder, .topLevelFolder: true
        case nil, .captureYear, .captureMonth, .captureDay, .colorLabel, .kind: false
        }
    }
}
