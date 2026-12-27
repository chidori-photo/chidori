import ChidoriDomain

/// What the user chose last for each option that strategies have: what is balanced, the
/// strength, and the limit in a row.
///
/// The settings in use have only the options of their strategy, so after Uniform nobody
/// would know what was balanced before. This is the one place that says which options a
/// strategy starts with, for the menus and for the shuffle settings.
struct ShuffleOptions: Hashable, Sendable {
    /// Not the capture year at first, because most photos of the library have no capture date.
    var grouping = ShuffleGrouping.folder
    // `!` crashes on nil. Here it can't be nil, because both numbers are in range.
    private var strength = ShuffleStrength(0.5)!
    var limitsRuns = false
    /// Also there while `limitsRuns` is off, for the next time.
    private var limit = ShuffleRunLimit(2)!

    /// The strength from 0 to 100, in whole percent. Ignores any other number.
    var strengthPercent: Double {
        get { (strength.value * 100).rounded() }
        set {
            // Dividing a whole number gives exactly the value that "0.3" has.
            // Another way to 0.3 might miss it by a tiny bit and change the order.
            guard let new = ShuffleStrength(newValue.rounded() / 100) else { return }
            strength = new
        }
    }

    /// The most photos in a row from one group. Ignores numbers below 1.
    var runLimit: Int {
        get { limit.value }
        set { limit = ShuffleRunLimit(newValue) ?? limit }
    }

    /// The settings for a strategy, with exactly the options that it has.
    func settings(for strategy: ShuffleStrategy) -> ShuffleSettings {
        let limit = limitsRuns ? limit : nil
        let configuration: ShuffleConfiguration = switch strategy {
        case .uniform: .uniform
        case .stratified: .stratified(by: grouping, runLimit: limit)
        case .weighted: .weighted(by: grouping, strength: strength, runLimit: limit)
        case .distributed: .distributed(by: grouping, runLimit: limit)
        case .hierarchical: .hierarchical(runLimit: limit)
        }
        return ShuffleSettings(configuration: configuration)
    }

    /// Takes over the options that these settings have. The others stay as they are, also the
    /// grouping if the settings are hierarchical: nobody chose the folder tree for that.
    mutating func remember(_ settings: ShuffleSettings) {
        switch settings.configuration {
        case .uniform:
            break
        case let .stratified(grouping, limit), let .distributed(grouping, limit):
            self.grouping = grouping
            remember(limit)
        case let .weighted(grouping, strength, limit):
            self.grouping = grouping
            self.strength = strength
            remember(limit)
        case let .hierarchical(limit):
            remember(limit)
        }
    }

    private mutating func remember(_ limit: ShuffleRunLimit?) {
        limitsRuns = limit != nil
        self.limit = limit ?? self.limit
    }
}

/// Saved with a version, as one flat JSON object. What a newer version saved is refused as a
/// whole, because it may mean something else by the same words.
extension ShuffleOptions: Codable {
    private static let version = 1

    /// The saved form. Swift writes `Codable` for it by itself, but knows nothing of the limits.
    private struct Saved: Codable {
        let version: Int
        let grouping: ShuffleGrouping
        let strength: Double
        let limitsRuns: Bool
        let runLimit: Int
    }

    init(from decoder: any Decoder) throws {
        let saved = try Saved(from: decoder)
        guard saved.version == Self.version, let strength = ShuffleStrength(saved.strength),
              let limit = ShuffleRunLimit(saved.runLimit) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "newer version or invalid value"))
        }
        grouping = saved.grouping
        self.strength = strength
        limitsRuns = saved.limitsRuns
        self.limit = limit
    }

    func encode(to encoder: any Encoder) throws {
        try Saved(
            version: Self.version, grouping: grouping, strength: strength.value, limitsRuns: limitsRuns,
            runLimit: limit.value
        ).encode(to: encoder)
    }
}
