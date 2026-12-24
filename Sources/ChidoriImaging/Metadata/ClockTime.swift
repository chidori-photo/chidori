import Foundation

/// A date and time as a clock showed it when a photo or video was taken.
///
/// The files don't agree on how they write it, but the rules for what counts as
/// a date are the same, so that photos and videos sort together.
struct ClockTime {
    /// How many characters a date and time have in both formats.
    static let length = 19

    /// In milliseconds, as if the clock showed UTC.
    let milliseconds: Int64

    /// Reads a date such as `2024-05-06T07:08:09` with the given separators from
    /// the first 19 characters. Returns nil for one that doesn't exist, such as
    /// February 30. What comes after it is up to the caller.
    init?(_ scalars: [Unicode.Scalar], dateSeparator: Unicode.Scalar, timeSeparator: Unicode.Scalar) {
        guard scalars.count >= Self.length,
              scalars[4] == dateSeparator, scalars[7] == dateSeparator, scalars[10] == timeSeparator,
              scalars[13] == ":", scalars[16] == ":",
              let year = Self.number(in: scalars, start: 0, length: 4),
              let month = Self.number(in: scalars, start: 5, length: 2),
              let day = Self.number(in: scalars, start: 8, length: 2),
              let hour = Self.number(in: scalars, start: 11, length: 2),
              let minute = Self.number(in: scalars, start: 14, length: 2),
              let second = Self.number(in: scalars, start: 17, length: 2),
              (1...12).contains(month),
              (1...31).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        // UTC has no daylight saving time, so no hour is skipped or repeated here.
        calendar.timeZone = .gmt
        let components = DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        )
        guard let date = calendar.date(from: components) else {
            return nil
        }
        // `Calendar` turns February 30 into March 1, so the date is compared
        // with what was read.
        let roundTrip = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard roundTrip.year == year,
              roundTrip.month == month,
              roundTrip.day == day,
              roundTrip.hour == hour,
              roundTrip.minute == minute,
              roundTrip.second == second else {
            return nil
        }
        milliseconds = Int64(date.timeIntervalSince1970) * 1000
    }

    /// Reads a number that has only the digits 0 to 9. `Int` would also accept a sign.
    static func number(in scalars: [Unicode.Scalar], start: Int, length: Int) -> Int? {
        var result = 0
        for scalar in scalars[start..<(start + length)] {
            guard ("0"..."9").contains(scalar) else {
                return nil
            }
            result = result * 10 + Int(scalar.value - 48)
        }
        return result
    }
}
