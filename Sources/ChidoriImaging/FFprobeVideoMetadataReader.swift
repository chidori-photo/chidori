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

    init(executablePath: String = "/opt/homebrew/bin/ffprobe", timeoutSeconds: Double = 10) {
        self.executablePath = executablePath
        self.timeoutSeconds = timeoutSeconds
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
            }
        }
        guard output.exitCode == 0 else {
            throw ImageDecodingError.unreadable
        }
        return try Self.parseVideoMetadata(from: output.stdout)
    }

    /// Parses the whitelisted ffprobe JSON fields into validated metadata.
    static func parseVideoMetadata(from data: Data) throws -> VideoMetadata {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ImageDecodingError.unreadable
        }
        guard let root = object as? [String: Any] else {
            throw ImageDecodingError.unreadable
        }
        let format = root["format"] as? [String: Any] ?? [:]
        let streams = root["streams"] as? [[String: Any]] ?? []
        let stream = streams.first ?? [:]

        let width = try parseDimension(stream["width"])
        let height = try parseDimension(stream["height"])
        let codec = stream["codec_name"] as? String
        let durationSeconds = try parseDuration(format["duration"])
            ?? parseDuration(stream["duration"])
        let durationMilliseconds: Int64?
        if let durationSeconds {
            guard durationSeconds.isFinite, durationSeconds >= 0 else {
                throw ImageDecodingError.invalidMetadata
            }
            guard let value = Int64(exactly: (durationSeconds * 1000).rounded()) else {
                throw ImageDecodingError.invalidMetadata
            }
            durationMilliseconds = value
        } else {
            durationMilliseconds = nil
        }

        let creationString = (format["tags"] as? [String: Any])?["creation_time"] as? String
            ?? (stream["tags"] as? [String: Any])?["creation_time"] as? String
        let captureDate = creationString.flatMap(Self.parseISO8601Milliseconds)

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
            let double = number.doubleValue
            guard double.isFinite, double >= 0, double <= Double(Int.max), double.rounded() == double else {
                throw ImageDecodingError.invalidMetadata
            }
            return Int(double)
        }
        if let string = value as? String, let intValue = Int(string) {
            return intValue
        }
        throw ImageDecodingError.invalidMetadata
    }

    private static func parseDuration(_ value: Any?) throws -> Double? {
        guard let value else {
            return nil
        }
        let seconds: Double?
        if let string = value as? String {
            seconds = Double(string)
        } else if let number = value as? NSNumber {
            seconds = number.doubleValue
        } else {
            throw ImageDecodingError.invalidMetadata
        }
        guard let seconds else {
            throw ImageDecodingError.invalidMetadata
        }
        guard seconds.isFinite, seconds >= 0 else {
            throw ImageDecodingError.invalidMetadata
        }
        return seconds
    }

    private static func parseISO8601Milliseconds(_ value: String) -> Int64? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let withoutFraction = ISO8601DateFormatter()
        withoutFraction.formatOptions = [.withInternetDateTime]
        guard let date = withFraction.date(from: value) ?? withoutFraction.date(from: value) else {
            return nil
        }
        let milliseconds = date.timeIntervalSince1970 * 1000
        guard milliseconds.isFinite else {
            return nil
        }
        return Int64(exactly: milliseconds.rounded())
    }
}
