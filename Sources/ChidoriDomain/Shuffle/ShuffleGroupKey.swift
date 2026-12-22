/// Which group an item belongs to: a number that is the same for all items of
/// the group, and only compared with keys of the same `ShuffleGrouping`.
///
/// A plain number takes 8 bytes per item and sorts quickly. Its order only makes
/// a shuffle repeatable; no strategy favors a group because of its key.
public struct ShuffleGroupKey: Hashable, Comparable, Sendable {
    public let rawValue: Int64

    private init(_ rawValue: Int64) {
        self.rawValue = rawValue
    }

    /// The group of all items without a date or label. No other key has this
    /// number: catalog IDs are positive, and dates stay far away from it.
    public static let withoutValue = ShuffleGroupKey(.min)

    public static func < (lhs: ShuffleGroupKey, rhs: ShuffleGroupKey) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// The group of a folder's items. For `ShuffleGrouping.topLevelFolder`,
    /// `ShuffleFolderTree.topLevelFolder(of:)` says which folder that is.
    public static func folder(_ id: Int64) -> ShuffleGroupKey {
        ShuffleGroupKey(id)
    }

    /// The year of a capture date, such as 2026.
    public static func captureYear(_ milliseconds: Int64?) -> ShuffleGroupKey {
        captureDate(milliseconds) { $0.year }
    }

    /// The month of a capture date, such as 202612.
    public static func captureMonth(_ milliseconds: Int64?) -> ShuffleGroupKey {
        captureDate(milliseconds) { $0.year * 100 + $0.month }
    }

    /// The day of a capture date, such as 20261222.
    public static func captureDay(_ milliseconds: Int64?) -> ShuffleGroupKey {
        captureDate(milliseconds) { ($0.year * 100 + $0.month) * 100 + $0.day }
    }

    /// The numbers are fixed here instead of taken from the order of the cases,
    /// which could change and would then change every order.
    public static func colorLabel(_ label: Label?) -> ShuffleGroupKey {
        switch label {
        case .red: ShuffleGroupKey(1)
        case .yellow: ShuffleGroupKey(2)
        case .green: ShuffleGroupKey(3)
        case .blue: ShuffleGroupKey(4)
        case .purple: ShuffleGroupKey(5)
        case nil: .withoutValue
        }
    }

    public static func kind(_ kind: MediaKind) -> ShuffleGroupKey {
        switch kind {
        case .photo: ShuffleGroupKey(1)
        case .video: ShuffleGroupKey(2)
        case .unsupported: ShuffleGroupKey(3)
        }
    }

    private static func captureDate(
        _ milliseconds: Int64?,
        number: (CivilDate) -> Int64
    ) -> ShuffleGroupKey {
        guard let milliseconds else {
            return .withoutValue
        }
        return ShuffleGroupKey(number(CivilDate(localMilliseconds: milliseconds)))
    }
}

/// Year, month and day of a capture date.
///
/// Capture dates are local clock times stored as if the clock showed UTC, so no
/// time zone is involved. `Calendar` could do this too, but is far slower for a
/// million photos.
private struct CivilDate {
    let year: Int64
    let month: Int64
    let day: Int64

    /// Howard Hinnant's `civil_from_days`. It starts each year on March 1, so
    /// that a leap day comes last and all months follow one formula, and counts
    /// in eras of 400 years, after which the calendar repeats.
    init(localMilliseconds: Int64) {
        // Days from 0000-03-01 instead of 1970-01-01.
        let days = Self.floorDivide(localMilliseconds, by: 86_400_000) + 719_468
        let era = Self.floorDivide(days, by: 146_097)
        let dayOfEra = days - era * 146_097
        let yearOfEra =
            (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthFromMarch = (5 * dayOfYear + 2) / 153

        day = dayOfYear - (153 * monthFromMarch + 2) / 5 + 1
        month = monthFromMarch < 10 ? monthFromMarch + 3 : monthFromMarch - 9
        year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
    }

    /// Division that rounds down. Swift's `/` rounds toward zero, which would
    /// put the last day of 1969 and the first of 1970 together.
    private static func floorDivide(_ number: Int64, by divisor: Int64) -> Int64 {
        let quotient = number / divisor
        return number % divisor < 0 ? quotient - 1 : quotient
    }
}
