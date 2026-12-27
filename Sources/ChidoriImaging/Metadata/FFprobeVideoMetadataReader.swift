import CoreFoundation
import Foundation
import ChidoriDomain
import ChidoriServices

/// Reads whitelisted technical metadata from video containers with ffprobe.
///
/// The probe runs as an external process. It is ended when the read is canceled,
/// or after the timeout, which is as long as any other NAS read may take
/// (decision 0016). Only width, height, turn, codec name, duration and the two date
/// tags are requested; container tags for user metadata are never copied
/// (system invariant S2).
struct FFprobeVideoMetadataReader: Sendable {
    /// Apple's tag for the local time at capture, with its offset from UTC.
    private static let localCreationTag = "com.apple.quicktime.creationdate"

    let executablePath: String
    let timeoutSeconds: Double
    /// Converts a capture time recorded only in UTC to local clock time.
    let timeZone: TimeZone

    init(
        executablePath: String = "/opt/homebrew/bin/ffprobe",
        timeoutSeconds: Double = 60,
        timeZone: TimeZone
    ) {
        self.executablePath = executablePath
        self.timeoutSeconds = timeoutSeconds
        self.timeZone = timeZone
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        let arguments = [
            "-v", "error",
            "-select_streams", "v:0",
            "-show_entries",
            "stream=width,height,codec_name,duration:stream_tags=creation_time"
                + ":stream_side_data=rotation:format=duration"
                + ":format_tags=creation_time,\(Self.localCreationTag)",
            "-of", "json",
            path,
        ]
        let processCancellation = ProcessCancellation()
        cancellation.onCancel { processCancellation.cancel() }
        let output: ProcessOutput
        do {
            output = try ProcessRunner.runBlocking(
                executablePath: executablePath,
                arguments: arguments,
                timeoutSeconds: timeoutSeconds,
                cancellation: processCancellation
            )
        } catch let error as ProcessRunnerError {
            switch error {
            case .launchFailed:
                throw ImageDecodingError.toolUnavailable
            case .timedOut:
                throw ImageDecodingError.timedOut
            case .cancelled:
                throw CancellationError()
            case .outputTooLarge:
                throw ImageDecodingError.invalidMetadata
            }
        }
        guard output.exitCode == 0 else {
            throw ImageDecodingError.unreadable
        }
        return try Self.parseVideoMetadata(from: output.stdout, timeZone: timeZone)
    }

    /// Parses the whitelisted ffprobe JSON fields into validated metadata.
    ///
    /// Wrong JSON types, booleans, overflowing dimensions, negative durations
    /// and malformed creation times are rejected with typed errors. A creation
    /// time isn't checked when Apple's tag already gave the capture date.
    ///
    /// The capture date is the local clock time at capture, stored as if that
    /// clock showed UTC, so that videos sort with photos (decision 0002).
    /// `timeZone` is used only for a video that recorded nothing but UTC.
    ///
    /// Width and height are those of the upright picture, as in the still picture
    /// that ffmpeg makes.
    static func parseVideoMetadata(from data: Data, timeZone: TimeZone) throws -> VideoMetadata {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ImageDecodingError.unreadable
        }
        guard let root = object as? [String: Any] else {
            throw ImageDecodingError.unreadable
        }

        let format: [String: Any]
        if let rawFormat = root["format"] {
            guard let dictionary = rawFormat as? [String: Any] else {
                throw ImageDecodingError.invalidMetadata
            }
            format = dictionary
        } else {
            format = [:]
        }

        let streams: [[String: Any]]
        if let rawStreams = root["streams"] {
            guard let list = rawStreams as? [[String: Any]] else {
                throw ImageDecodingError.invalidMetadata
            }
            streams = list
        } else {
            streams = []
        }
        let stream = streams.first ?? [:]

        var width = try parseDimension(stream["width"])
        var height = try parseDimension(stream["height"])
        if isOnItsSide(stream) {
            swap(&width, &height)
        }
        let codec: String?
        if let rawCodec = stream["codec_name"] {
            guard let value = rawCodec as? String else {
                throw ImageDecodingError.invalidMetadata
            }
            codec = value
        } else {
            codec = nil
        }

        let durationSeconds = try parseDuration(format["duration"])
            ?? parseDuration(stream["duration"])
        let durationMilliseconds: Int64?
        if let durationSeconds {
            guard let value = Int64(exactly: (durationSeconds * 1000).rounded()) else {
                throw ImageDecodingError.invalidMetadata
            }
            durationMilliseconds = value
        } else {
            durationMilliseconds = nil
        }

        let captureDate: Int64?
        if let localTime = parseLocalCreationTag(format["tags"]) {
            // The creation time isn't needed, so a malformed one does no harm.
            captureDate = localTime.clockMilliseconds
        } else {
            let formatCreation = try parseTagString(format["tags"], key: "creation_time")
            let streamCreation = try parseTagString(stream["tags"], key: "creation_time")
            if let creationString = formatCreation ?? streamCreation {
                guard let creationTime = parseISO8601(creationString) else {
                    throw ImageDecodingError.invalidMetadata
                }
                captureDate = creationTime.localMilliseconds(in: timeZone)
            } else {
                captureDate = nil
            }
        }

        do {
            return try VideoMetadata(
                captureDate: captureDate,
                width: width,
                height: height,
                durationMilliseconds: durationMilliseconds,
                codec: codec
            )
        } catch {
            throw ImageDecodingError.invalidMetadata
        }
    }

    /// Whether the picture is stored lying on its side, as phones store upright videos.
    ///
    /// ffprobe gives the turn in degrees, in either direction, and beside it an empty entry for
    /// each other kind of side data. A turn that can't be read counts as none, so that the video
    /// keeps its other details.
    private static func isOnItsSide(_ stream: [String: Any]) -> Bool {
        let sideData = stream["side_data_list"] as? [[String: Any]] ?? []
        let turn = sideData.lazy.compactMap { $0["rotation"] as? Double }.first ?? 0
        // ffprobe cuts 89.6 degrees down to 89, while ffmpeg turns the still picture upright.
        return abs(abs(turn.truncatingRemainder(dividingBy: 180)) - 90) <= 1
    }

    private static func parseDimension(_ value: Any?) throws -> Int? {
        guard let value else {
            return nil
        }
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
                throw ImageDecodingError.invalidMetadata
            }
            let double = number.doubleValue
            guard double.isFinite,
                  double >= 0,
                  double.rounded() == double,
                  let intValue = Int(exactly: double) else {
                throw ImageDecodingError.invalidMetadata
            }
            return intValue
        }
        if let string = value as? String {
            guard let intValue = Int(string), intValue >= 0 else {
                throw ImageDecodingError.invalidMetadata
            }
            return intValue
        }
        throw ImageDecodingError.invalidMetadata
    }

    private static func parseDuration(_ value: Any?) throws -> Double? {
        guard let value else {
            return nil
        }
        let seconds: Double?
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
                throw ImageDecodingError.invalidMetadata
            }
            seconds = number.doubleValue
        } else if let string = value as? String {
            guard string == string.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw ImageDecodingError.invalidMetadata
            }
            seconds = Double(string)
        } else {
            throw ImageDecodingError.invalidMetadata
        }
        guard let seconds, seconds.isFinite, seconds >= 0 else {
            throw ImageDecodingError.invalidMetadata
        }
        return seconds
    }

    private static func parseTagString(_ rawTags: Any?, key: String) throws -> String? {
        guard let rawTags else {
            return nil
        }
        guard let tags = rawTags as? [String: Any] else {
            throw ImageDecodingError.invalidMetadata
        }
        guard let value = tags[key] else {
            return nil
        }
        guard let string = value as? String else {
            throw ImageDecodingError.invalidMetadata
        }
        return string
    }

    /// Reads Apple's tag, or returns nil if it is missing or malformed. It is
    /// only the better of two sources, so a bad one must not cost the video its
    /// creation time.
    private static func parseLocalCreationTag(_ rawTags: Any?) -> RecordedTime? {
        guard let tags = rawTags as? [String: Any],
              // Matroska stores tag names in capitals.
              let value = (tags[localCreationTag] ?? tags[localCreationTag.uppercased()]) as? String else {
            return nil
        }
        return parseISO8601(value)
    }

    /// A date and time as written in a tag, with its offset from UTC.
    private struct RecordedTime {
        /// What the clock showed, in milliseconds as if it showed UTC.
        let clockMilliseconds: Int64
        let offsetSeconds: Int

        /// The local clock time at capture. An offset other than zero means the
        /// clock time is already local. Otherwise it is UTC and `timeZone`
        /// converts it, with the daylight saving rule of that date.
        func localMilliseconds(in timeZone: TimeZone) -> Int64 {
            guard offsetSeconds == 0 else {
                return clockMilliseconds
            }
            let date = Date(timeIntervalSince1970: Double(clockMilliseconds) / 1000)
            return clockMilliseconds + Int64(timeZone.secondsFromGMT(for: date)) * 1000
        }
    }

    /// Strict ISO-8601 parser for `YYYY-MM-DDTHH:MM:SS[.fraction](Z|±HH:MM|±HHMM)`.
    /// Rejects whitespace, missing timezone and impossible calendar dates.
    private static func parseISO8601(_ value: String) -> RecordedTime? {
        let scalars = Array(value.unicodeScalars)
        guard let clockTime = ClockTime(scalars, dateSeparator: "-", timeSeparator: "T") else {
            return nil
        }

        var index = ClockTime.length
        var fractionMilliseconds = 0
        if index < scalars.count, scalars[index].value == 46 {
            index += 1
            var digits: [Int] = []
            while index < scalars.count, let digit = ClockTime.number(in: scalars, start: index, length: 1) {
                digits.append(digit)
                index += 1
            }
            guard !digits.isEmpty else {
                return nil
            }
            let first = digits.count > 0 ? digits[0] : 0
            let second = digits.count > 1 ? digits[1] : 0
            let third = digits.count > 2 ? digits[2] : 0
            fractionMilliseconds = first * 100 + second * 10 + third
        }

        var offsetSeconds = 0
        if index < scalars.count, scalars[index].value == 90 {
            index += 1
        } else if index < scalars.count,
                  scalars[index].value == 43 || scalars[index].value == 45 {
            let sign = scalars[index].value == 43 ? 1 : -1
            // Apple writes `+0200`, other tools `+02:00`.
            let hasColon = scalars.count == index + 6 && scalars[index + 3].value == 58
            let minuteIndex = index + (hasColon ? 4 : 3)
            guard scalars.count == minuteIndex + 2,
                  let offsetHour = ClockTime.number(in: scalars, start: index + 1, length: 2),
                  let offsetMinute = ClockTime.number(in: scalars, start: minuteIndex, length: 2),
                  offsetMinute <= 59 else {
                return nil
            }
            offsetSeconds = sign * (offsetHour * 3600 + offsetMinute * 60)
            index = scalars.count
        } else {
            return nil
        }
        // No place is more than 14 hours from UTC, so more than 18 is nonsense.
        guard index == scalars.count, abs(offsetSeconds) <= 18 * 3600 else {
            return nil
        }

        return RecordedTime(
            clockMilliseconds: clockTime.milliseconds + Int64(fractionMilliseconds),
            offsetSeconds: offsetSeconds
        )
    }
}
