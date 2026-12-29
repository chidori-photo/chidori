// Covers features/browsing/shuffle.feature: the strategies that balance by capture date, in a
// library where most photos have none and are one large group, "No date" (#1101).
import Testing
import LibraryShape
@testable import ChidoriDomain

private let groupings: [ShuffleGrouping] = [.captureYear, .captureMonth, .captureDay]

/// Photos of five years, as in a real library.
private struct UndatedLibrary {
    private var groups: [Int64: ShuffleGroupKey] = [:]
    private let input: ShuffleInput
    let sizes: [ShuffleGroupKey: Int]

    init(_ count: Int, groupedBy grouping: ShuffleGrouping) throws {
        var photos = LibraryPhotos(LibraryShape(), seed: 5)
        for id in 1...count {
            let taken = 1_500_000_000_000 + Int64(id) * (157_000_000_000 / Int64(count))
            let date = photos.next(number: id, takenAt: taken).captureDate
            groups[Int64(id)] = switch grouping {
            case .captureYear: .captureYear(date)
            case .captureMonth: .captureMonth(date)
            default: .captureDay(date)
            }
        }
        input = try ShuffleInput(groups.map { ShuffleItem(id: $0, group: $1) }, groupedBy: grouping)
        sizes = groups.values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        try #require(noDateShare > 0.7 && sizes.count > 5)
    }

    var noDateShare: Double { Double(sizes[.withoutValue] ?? 0) / Double(groups.count) }

    /// The group of each photo in the order.
    func order(_ configuration: ShuffleConfiguration, seed: UInt64) throws -> [ShuffleGroupKey] {
        try Shuffle.order(of: input, by: configuration, seed: ShuffleSeed(rawValue: seed)).compactMap { groups[$0] }
    }
}

@Test(arguments: groupings)
func stratifiedTakesOnePhotoWithoutADatePerRound(grouping: ShuffleGrouping) throws {
    let library = try UndatedLibrary(2_000, groupedBy: grouping)
    for seed in UInt64(0)..<5 {
        let order = try library.order(.stratified(by: grouping), seed: seed)
        // Each round has one of every date and one without. Once the dates are used up, only
        // photos without one follow.
        #expect(isInRounds(order.map { Int($0.rawValue) }))
    }
}

@Test(arguments: groupings)
func weightedLowersTheShareOfPhotosWithoutADate(grouping: ShuffleGrouping) throws {
    let library = try UndatedLibrary(300, groupedBy: grouping)
    let seeds = 1_000
    // Treats all photos alike, something between, and all groups alike.
    for value in [0, 0.5, 1] {
        let strength = try #require(ShuffleStrength(value))
        let first = try (0..<seeds).count { seed in
            try library.order(.weighted(by: grouping, strength: strength), seed: UInt64(seed)).first == .withoutValue
        }
        func weight(_ size: Int) -> Double { value == 0 ? Double(size) : value == 1 ? 1 : Double(size).squareRoot() }
        let expected = weight(library.sizes[.withoutValue] ?? 0) / library.sizes.values.map(weight).reduce(0, +)
        // The standard deviation is at most 0.016.
        #expect(abs(Double(first) / Double(seeds) - expected) < 0.08, "\(value): \(first), \(expected)")
    }
}

@Test(arguments: groupings)
func distributedSpreadsPhotosWithoutADateEvenly(grouping: ShuffleGrouping) throws {
    let library = try UndatedLibrary(2_000, groupedBy: grouping)
    for seed in UInt64(0)..<5 {
        let order = try library.order(.distributed(by: grouping), seed: seed)
        for start in stride(from: 0, to: order.count, by: 200) {
            let share = Double(order[start..<start + 200].count { $0 == .withoutValue }) / 200
            // Days with one photo are anywhere, with a standard deviation of 0.03.
            #expect(abs(share - library.noDateShare) < 0.15, "\(start): \(share)")
        }
    }
}
