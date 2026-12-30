import Foundation

/// How long a video is, in whole seconds.
struct VideoLength: Hashable {
    let seconds: Int64

    /// - Parameter milliseconds: As in the catalog.
    /// - Returns: Nil if nobody knows it. Some files say 0 then.
    init?(milliseconds: Int64?) {
        guard let milliseconds, milliseconds > 0 else {
            return nil
        }
        // To the nearest second, but a video never seems to have no length at all.
        seconds = max(1, milliseconds / 1000 + (milliseconds % 1000 >= 500 ? 1 : 0))
    }

    /// As on a player, such as "0:42", "12:05" or "1:02:33".
    var text: String {
        func twoDigits(_ value: Int64) -> String { value < 10 ? "0\(value)" : "\(value)" }
        let (hours, minutes) = (seconds / 3600, seconds / 60 % 60)
        let end = ":" + twoDigits(seconds % 60)
        return hours == 0 ? "\(minutes)\(end)" : "\(hours):\(twoDigits(minutes))\(end)"
    }

    /// Such as "1 hour, 2 minutes, 33 seconds".
    var words: String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}
