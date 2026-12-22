/// The number a shuffle starts from. The same photos, configuration and seed
/// always give the same order; another seed gives another one.
///
/// `RawRepresentable` with `Codable` saves it as the plain number.
public struct ShuffleSeed: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    /// The seed of a folder that was never reshuffled. It only depends on the
    /// folder's ID, so nothing has to be stored for most folders, and neighboring
    /// IDs still give unrelated seeds.
    public init(derivedFromFolder folderID: Int64) {
        // `bitPattern` keeps the 64 bits as they are, so no ID can overflow.
        rawValue = SplitMix64(seed: UInt64(bitPattern: folderID)).firstNumber
    }

    /// What random numbers are used for besides the order itself. Each purpose
    /// has numbers of its own, so one can't echo in another.
    enum Purpose: UInt64 {
        /// Shuffling photos that arrived while a view is open.
        case arrivals = 1
        /// Choosing one of several groups for an item.
        case groupChoice = 2
        /// Shuffling the missing items at the end of an order.
        case missingItems = 3
    }

    /// The random numbers for the order itself.
    var generator: SplitMix64 {
        SplitMix64(seed: rawValue)
    }

    /// Random numbers for another purpose.
    ///
    /// - Parameter itemIDs: Tells apart the times that a purpose needs numbers of
    ///   its own. Their order matters. A purpose that comes up only once uses 0,
    ///   which is no item's ID.
    func generator(for purpose: Purpose, itemIDs: [Int64] = [0]) -> SplitMix64 {
        // Each step scrambles the seed together with one more value.
        var scrambled = SplitMix64(seed: rawValue).firstNumber
        scrambled = SplitMix64(seed: scrambled ^ purpose.rawValue).firstNumber
        for itemID in itemIDs {
            // `bitPattern` keeps the 64 bits as they are, so no ID can overflow.
            scrambled = SplitMix64(seed: scrambled ^ UInt64(bitPattern: itemID)).firstNumber
        }
        return SplitMix64(seed: scrambled)
    }
}

private extension SplitMix64 {
    var firstNumber: UInt64 {
        var copy = self
        return copy.next()
    }
}
