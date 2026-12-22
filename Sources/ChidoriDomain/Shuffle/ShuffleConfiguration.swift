/// What a shuffle balances: photos with the same value form one group.
///
/// Raw values are saved in the settings, so they never change.
public enum ShuffleGrouping: String, CaseIterable, Hashable, Codable, Sendable {
    /// Each folder on its own.
    case folder
    /// Each folder directly below the open one, with everything inside it.
    case topLevelFolder
    case captureYear
    case captureMonth
    case captureDay
    case colorLabel
    case kind
}

/// How strongly a weighted shuffle balances: 0 treats all items alike, 1 all
/// groups alike.
public struct ShuffleStrength: Hashable, Sendable {
    public let value: Double

    /// Returns nil outside `0...1`. That includes NaN, which is in no range.
    public init?(_ value: Double) {
        guard (0...1).contains(value) else {
            return nil
        }
        self.value = value
    }
}

/// The most items of one group that a shuffle should show in a row.
public struct ShuffleRunLimit: Hashable, Sendable {
    public let value: Int

    /// Returns nil below 1, because no order can avoid runs of one.
    public init?(_ value: Int) {
        guard value >= 1 else {
            return nil
        }
        self.value = value
    }
}

/// How photos are shuffled: the strategy with exactly the options it has.
///
/// The options are associated values of the cases, so a combination without a
/// meaning, such as a strength for a uniform shuffle, can't even be written.
public enum ShuffleConfiguration: Hashable, Sendable {
    /// Fisher–Yates: no item, group or order is favored.
    case uniform
    /// Rounds with one item of every group that has any left.
    case stratified(by: ShuffleGrouping, runLimit: ShuffleRunLimit? = nil)
    /// Large groups come up more often than small ones, depending on `strength`.
    case weighted(
        by: ShuffleGrouping, strength: ShuffleStrength, runLimit: ShuffleRunLimit? = nil)
    /// Each group is spread over the whole order.
    case distributed(by: ShuffleGrouping, runLimit: ShuffleRunLimit? = nil)
    /// Rounds at every level of the folder tree. The limit on runs counts items
    /// of the same folder, without those of its subfolders.
    case hierarchical(runLimit: ShuffleRunLimit? = nil)

    /// The grouping that the input of the shuffle must have; nil for uniform, which
    /// has none. A hierarchical shuffle also needs the folder tree.
    public var grouping: ShuffleGrouping? {
        // One pattern may list several cases if each names the same values.
        switch self {
        case .uniform: nil
        case let .stratified(grouping, _), let .weighted(grouping, _, _),
            let .distributed(grouping, _):
            grouping
        case .hierarchical: .folder
        }
    }

    /// Whether the input of the shuffle needs the folder tree.
    public var needsFolderTree: Bool {
        if case .hierarchical = self { true } else { false }
    }

    /// The version of the rules that turn a seed into an order. It goes up with
    /// every change that alters any order.
    public static let algorithmVersion = 1
}

/// Saved as one flat JSON object with names instead of positions, such as
/// `{"algorithmVersion":1,"strategy":"stratified","grouping":"folder"}`.
///
/// Swift can write `Codable` for enums by itself, but would nest the options in
/// an object named after the case. This form stays readable when strategies,
/// groupings or options are added.
extension ShuffleConfiguration: Codable {
    private enum CodingKeys: String, CodingKey {
        case algorithmVersion, strategy, grouping, strength, runLimit
    }

    private enum Strategy: String, Codable {
        case uniform, stratified, weighted, distributed, hierarchical
    }

    /// Reads a configuration saved by this or an older version, which always
    /// continues with the current algorithm. A newer version may mean something
    /// else by the same words, so it is refused, as is any option that the
    /// strategy doesn't have.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)

        /// The error for a value that is there but makes no sense.
        func invalid(_ key: CodingKeys) -> DecodingError {
            .dataCorruptedError(forKey: key, in: values, debugDescription: "invalid value")
        }

        let version = try values.decode(Int.self, forKey: .algorithmVersion)
        guard (1...Self.algorithmVersion).contains(version) else {
            throw invalid(.algorithmVersion)
        }

        // `map` on an optional runs only if there is a value.
        let runLimit = try values.decodeIfPresent(Int.self, forKey: .runLimit).map { number in
            guard let limit = ShuffleRunLimit(number) else { throw invalid(.runLimit) }
            return limit
        }
        // A function, because only some strategies need a grouping.
        func grouping() throws -> ShuffleGrouping {
            try values.decode(ShuffleGrouping.self, forKey: .grouping)
        }

        let strategy = try values.decode(Strategy.self, forKey: .strategy)
        let foreignOptions: [CodingKeys] =
            switch strategy {
            case .uniform: [.grouping, .strength, .runLimit]
            case .stratified, .distributed: [.strength]
            case .weighted: []
            case .hierarchical: [.grouping, .strength]
            }
        if let option = foreignOptions.first(where: values.contains) {
            throw invalid(option)
        }

        switch strategy {
        case .uniform:
            self = .uniform
        case .stratified:
            self = .stratified(by: try grouping(), runLimit: runLimit)
        case .weighted:
            let number = try values.decode(Double.self, forKey: .strength)
            guard let strength = ShuffleStrength(number) else { throw invalid(.strength) }
            self = .weighted(by: try grouping(), strength: strength, runLimit: runLimit)
        case .distributed:
            self = .distributed(by: try grouping(), runLimit: runLimit)
        case .hierarchical:
            self = .hierarchical(runLimit: runLimit)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.algorithmVersion, forKey: .algorithmVersion)

        /// Writes only what the strategy has; `encodeIfPresent` skips nil.
        func encode(
            _ strategy: Strategy,
            by grouping: ShuffleGrouping? = nil,
            strength: ShuffleStrength? = nil,
            runLimit: ShuffleRunLimit? = nil
        ) throws {
            try values.encode(strategy, forKey: .strategy)
            try values.encodeIfPresent(grouping, forKey: .grouping)
            try values.encodeIfPresent(strength?.value, forKey: .strength)
            try values.encodeIfPresent(runLimit?.value, forKey: .runLimit)
        }

        switch self {
        case .uniform:
            try encode(.uniform)
        case let .stratified(grouping, runLimit):
            try encode(.stratified, by: grouping, runLimit: runLimit)
        case let .weighted(grouping, strength, runLimit):
            try encode(.weighted, by: grouping, strength: strength, runLimit: runLimit)
        case let .distributed(grouping, runLimit):
            try encode(.distributed, by: grouping, runLimit: runLimit)
        case let .hierarchical(runLimit):
            try encode(.hierarchical, runLimit: runLimit)
        }
    }
}
