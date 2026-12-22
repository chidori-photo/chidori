import ChidoriDomain

/// How photos are shuffled, as the user chose it: one choice for the whole app
/// (decision 0019).
struct ShuffleSettings: Hashable, Sendable {
    var configuration: ShuffleConfiguration
    /// Whether the photos of all folders below the open one are shuffled in.
    var includesSubfolders: Bool

    /// The settings of an app that was never told anything else.
    static let uniform = ShuffleSettings(configuration: .uniform, includesSubfolders: false)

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

/// Saved as JSON with a version, such as
/// `{"version":1,"configuration":{...},"includesSubfolders":true}`.
extension ShuffleSettings: Codable {
    /// Goes up when an older chidori would misunderstand the saved form. The
    /// configuration has a version of its own for the shuffle itself.
    private static let version = 1

    private enum CodingKeys: String, CodingKey {
        case version, configuration, includesSubfolders
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .version) == Self.version else {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: values, debugDescription: "unknown version")
        }
        configuration = try values.decode(ShuffleConfiguration.self, forKey: .configuration)
        includesSubfolders = try values.decode(Bool.self, forKey: .includesSubfolders)
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.version, forKey: .version)
        try values.encode(configuration, forKey: .configuration)
        try values.encode(includesSubfolders, forKey: .includesSubfolders)
    }
}
