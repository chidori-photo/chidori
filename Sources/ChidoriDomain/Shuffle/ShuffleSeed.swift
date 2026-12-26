/// The number a shuffle starts from. The same photos, configuration and seed
/// always give the same order; another seed gives another one.
///
/// The app has one seed for all folders, which the user sees, enters and keeps. Each folder
/// and each smart collection is shuffled with a seed made from it, `derived(for:)`. With the app's own,
/// folders with equally many photos would all be mixed in the same way.
///
/// `RawRepresentable` with `Codable` saves it as the plain number.
public struct ShuffleSeed: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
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
        /// Making the seed of a folder from the app's.
        case folder = 4
        /// The same for a smart collection.
        case collection = 5
    }

    /// The seed that a folder or a smart collection is shuffled with, if this is the app's.
    /// It only depends on the two, so the folder has the same order after a restart. Even
    /// neighboring IDs, and equal ones of a folder and a collection, give unrelated seeds.
    func derived(for source: PhotoSource) -> ShuffleSeed {
        let generator = switch source {
        case .folder(let id): generator(for: .folder, itemIDs: [id])
        case .collection(let id): generator(for: .collection, itemIDs: [id])
        }
        return ShuffleSeed(rawValue: generator.firstNumber)
    }

    /// The random numbers for the order itself.
    var generator: SplitMix64 {
        SplitMix64(seed: rawValue)
    }

    /// Random numbers for another purpose.
    ///
    /// - Parameter itemIDs: Tells apart the times that a purpose needs numbers of
    ///   its own, by items or by another ID. Their order matters. A purpose that comes up
    ///   only once uses 0, which is no item's ID.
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
