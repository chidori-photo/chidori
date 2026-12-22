import CoreFoundation
import Foundation
import ChidoriDomain
import ChidoriServices

/// Reads whitelisted technical metadata from video containers with ffprobe.
///
/// The probe runs as an external process with a timeout and task-cancellation
/// handling. Only width, height, codec name, duration and creation time are
/// requested; container tags for user metadata are never copied.
struct FFprobeVideoMetadataReader: Sendable {
    let executablePath: String
    let timeoutSeconds: Double
    /// Converts a capture time recorded only in UTC to local clock time.
    let timeZone: TimeZone

    init(
        executablePath: String = "/opt/homebrew/bin/ffprobe",
        timeoutSeconds: Double = 10,
        timeZone: TimeZone
    ) {
        self.executablePath = executablePath
        self.timeoutSeconds = timeoutSeconds
        self.timeZone = timeZone
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        let arguments = [
            "-v", "error",
            "-select_streams", "v:0",
            "-show_entries",
            "stream=width,height,codec_name,duration:stream_tags=creation_time:format=duration:format_tags=creation_time",
            "-of", "json",
            path,
        ]
        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(
                executablePath: executablePath,
                arguments: arguments,
                timeoutSeconds: timeoutSeconds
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
    /// and malformed creation times are rejected with typed errors.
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

        let width = try parseDimension(stream["width"])
        let height = try parseDimension(stream["height"])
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

        let formatCreation = try parseTagString(format["tags"], key: "creation_time")
        let streamCreation = try parseTagString(stream["tags"], key: "creation_time")
        let captureDate: Int64?
        if let creationString = formatCreation ?? streamCreation {
            guard let milliseconds = parseISO8601Milliseconds(creationString) else {
                throw ImageDecodingError.invalidMetadata
            }
            captureDate = milliseconds
        } else {
            captureDate = nil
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

    /// Strict ISO-8601 parser for `YYYY-MM-DDTHH:MM:SS[.fraction](Z|±HH:MM)`.
    /// Rejects whitespace, missing timezone and impossible calendar dates.
    private static func parseISO8601Milliseconds(_ value: String) -> Int64? {
        let scalars = Array(value.unicodeScalars)
        guard scalars.count >= 20,
              scalars[4].value == 45,
              scalars[7].value == 45,
              scalars[10].value == 84,
              scalars[13].value == 58,
              scalars[16].value == 58 else {
            return nil
        }
        func digit(at index: Int) -> Int? {
            let value = scalars[index].value
            guard value >= 48, value <= 57 else {
                return nil
            }
            return Int(value - 48)
        }
        func number(start: Int, length: Int) -> Int? {
            var result = 0
            for index in start..<(start + length) {
                guard let digit = digit(at: index) else {
                    return nil
                }
                result = result * 10 + digit
            }
            return result
        }
        guard let year = number(start: 0, length: 4),
              let month = number(start: 5, length: 2),
              let day = number(start: 8, length: 2),
              let hour = number(start: 11, length: 2),
              let minute = number(start: 14, length: 2),
              let second = number(start: 17, length: 2),
              (1...12).contains(month),
              (1...31).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second) else {
            return nil
        }

        var index = 19
        var fractionMilliseconds = 0
        if index < scalars.count, scalars[index].value == 46 {
            index += 1
            var digits: [Int] = []
            while index < scalars.count, let digit = digit(at: index) {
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
            guard scalars.count == index + 6,
                  scalars[index + 3].value == 58,
                  let offsetHour = number(start: index + 1, length: 2),
                  let offsetMinute = number(start: index + 4, length: 2),
                  offsetHour <= 23,
                  offsetMinute <= 59 else {
                return nil
            }
            offsetSeconds = sign * (offsetHour * 3600 + offsetMinute * 60)
            index += 6
        } else {
            return nil
        }
        guard index == scalars.count,
              let timeZone = TimeZone(secondsFromGMT: offsetSeconds) else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        guard let date = calendar.date(from: components) else {
            return nil
        }
        let roundTrip = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        guard roundTrip.year == year,
              roundTrip.month == month,
              roundTrip.day == day,
              roundTrip.hour == hour,
              roundTrip.minute == minute,
              roundTrip.second == second else {
            return nil
        }
        let totalMilliseconds = date.timeIntervalSince1970 * 1000 + Double(fractionMilliseconds)
        guard totalMilliseconds.isFinite else {
            return nil
        }
        return Int64(exactly: totalMilliseconds.rounded())
    }
}
