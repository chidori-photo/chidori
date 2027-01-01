import Foundation

/// The modification time of a file as the catalog has it, in milliseconds since the Unix epoch.
///
/// Whoever asks a file for its time converts it here. Rounded in another way, it could be in another second,
/// and the file would count as another one (`KnownFile.isSameTime`).
public enum FileTime {
    /// Nil for a date that isn't finite or doesn't fit, which would end the app otherwise.
    public static func milliseconds(_ date: Date) -> Int64? {
        let milliseconds = date.timeIntervalSince1970 * 1000
        guard milliseconds.isFinite else {
            return nil
        }
        return Int64(exactly: milliseconds.rounded())
    }

    /// A time from `stat`, exactly as listings give it.
    ///
    /// Listings get their times from Foundation. The same steps give the same time here: a `Date` counts
    /// seconds since 2001 as a `Double`.
    public static func milliseconds(_ time: timespec) -> Int64? {
        milliseconds(Date(
            timeIntervalSinceReferenceDate: Double(time.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate
                + 1.0e-9 * Double(time.tv_nsec)
        ))
    }
}
