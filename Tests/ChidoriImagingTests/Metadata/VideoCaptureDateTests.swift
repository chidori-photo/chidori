// Covers the capture date scenarios in features/indexing/metadata-readers.feature.
import Foundation
import Testing
import ChidoriServices
@testable import ChidoriImaging

private let appleTag = "com.apple.quicktime.creationdate"

/// The capture date of a video whose container has these tags, on a Mac in `zone`.
private func videoDate(_ tags: [String: Any], macIn zone: String = "America/New_York") throws -> Int64? {
    let json = try JSONSerialization.data(withJSONObject: ["streams": [], "format": ["tags": tags]])
    let timeZone = try #require(TimeZone(identifier: zone))
    return try FFprobeVideoMetadataReader.parseVideoMetadata(from: json, timeZone: timeZone).captureDate
}

/// The capture date of a photo whose camera clock showed `clock`.
private func photoDate(_ clock: String) throws -> Int64 {
    try #require(ImageIOPhotoMetadataReader.parseEXIFDate(clock))
}

@Test(arguments: [
    // Summer: New York is 4 hours behind UTC. Winter: 5 hours.
    ("2024-07-01T16:00:00.000000Z", "2024:07:01 12:00:00"),
    ("2024-01-15T17:00:00.000000Z", "2024:01:15 12:00:00"),
    // The local date can be the day before.
    ("2024-07-01T02:00:00Z", "2024:06:30 22:00:00"),
    // An offset of zero is UTC too.
    ("2024-07-01T16:00:00+00:00", "2024:07:01 12:00:00"),
])
func videoInUTCGetsTheCaptureDateOfAPhotoTakenAtTheSameMoment(utc: String, clock: String) throws {
    #expect(try videoDate(["creation_time": utc]) == photoDate(clock))
}

@Test func videoInUTCFollowsTheClockWhenDaylightSavingSkipsAnHour() throws {
    // On 2024-03-10 New York's clocks went from 01:59:59 to 03:00:00.
    #expect(try videoDate(["creation_time": "2024-03-10T06:59:59Z"]) == photoDate("2024:03:10 01:59:59"))
    #expect(try videoDate(["creation_time": "2024-03-10T07:00:00Z"]) == photoDate("2024:03:10 03:00:00"))
}

@Test func videoInUTCFollowsTheClockWhenDaylightSavingRepeatsAnHour() throws {
    // On 2024-11-03 New York's clocks showed 01:30 twice, an hour apart. A
    // photo can't tell the two apart either.
    #expect(try videoDate(["creation_time": "2024-11-03T05:30:00Z"]) == photoDate("2024:11:03 01:30:00"))
    #expect(try videoDate(["creation_time": "2024-11-03T06:30:00Z"]) == photoDate("2024:11:03 01:30:00"))
}

@Test(arguments: ["+0900", "+09:00", "-0330", "-03:30", "+0000", "Z"])
func recordedLocalTimeWinsOverUTC(offset: String) throws {
    let date = try videoDate([
        appleTag: "2024-07-01T19:00:00\(offset)",
        "creation_time": "2024-07-01T10:00:00.000000Z",
    ])
    #expect(try date == photoDate("2024:07:01 19:00:00"))
}

@Test func recordedLocalTimeWinsOverACreationTimeWithAnOffset() throws {
    let date = try videoDate([
        appleTag: "2024-07-01T19:00:00+0900",
        "creation_time": "2024-07-01T12:00:00+02:00",
    ])
    #expect(try date == photoDate("2024:07:01 19:00:00"))
}

@Test func recordedLocalTimeKeepsAnHourTheMacsTimeZoneSkips() throws {
    // 02:30 never happened in New York that night, but it did in Tokyo.
    let date = try videoDate([appleTag: "2024-03-10T02:30:00+0900"])
    #expect(try date == photoDate("2024:03:10 02:30:00"))
}

@Test(arguments: ["+0200", "+02:00"])
func creationTimeWithAnOffsetKeepsItsClockTime(offset: String) throws {
    // `try?` turns a rejected date into nil, so it fails the comparison below.
    let date = try? videoDate(["creation_time": "2024-07-01T12:00:00\(offset)"])
    #expect(try date == photoDate("2024:07:01 12:00:00"))
}

@Test func fractionsOfASecondAreKeptAsMilliseconds() throws {
    let expected = try photoDate("2024:07:01 12:00:00") + 987
    #expect(try videoDate([appleTag: "2024-07-01T12:00:00.987654+0900"]) == expected)
    #expect(try videoDate(["creation_time": "2024-07-01T12:00:00.987654+09:00"]) == expected)
    #expect(try videoDate(["creation_time": "2024-07-01T16:00:00.987654Z"]) == expected)
}

@Test(arguments: [
    "", "yesterday", "2024-02-30T19:00:00+0900", "2024-07-01T19:00:00", "2024-07-01T19:00:00+9",
    "2024-07-01T19:00:00+09000", "2024-07-01T19:00:00+0960", "2024-07-01T19:00:00+1900",
])
func malformedAppleTagFallsBackToCreationTime(value: String) throws {
    let date = try videoDate([appleTag: value, "creation_time": "2024-07-01T16:00:00Z"])
    #expect(try date == photoDate("2024:07:01 12:00:00"))
    #expect(try videoDate([appleTag: value]) == nil)
}

@Test func appleTagOfTheWrongTypeFallsBackToCreationTime() throws {
    let date = try videoDate([appleTag: 7, "creation_time": "2024-07-01T16:00:00Z"])
    #expect(try date == photoDate("2024:07:01 12:00:00"))
}

@Test(arguments: [
    ("2024-02-30", "07:08:09"), ("2023-02-29", "07:08:09"), ("2024-04-31", "07:08:09"),
    ("2024-00-06", "07:08:09"), ("2024-13-06", "07:08:09"), ("2024-05-00", "07:08:09"),
    ("0000-05-06", "07:08:09"), ("2024-05-06", "24:08:09"), ("2024-05-06", "07:60:09"),
    ("2024-05-06", "07:08:60"), ("2024-0x-06", "07:08:09"), ("2024-05-06", "07:08: 9"),
])
func aTimeThatNoClockShowsIsNoCaptureDate(day: String, time: String) throws {
    let exif = "\(day.replacingOccurrences(of: "-", with: ":")) \(time)"
    #expect(ImageIOPhotoMetadataReader.parseEXIFDate(exif) == nil)
    #expect(try videoDate([appleTag: "\(day)T\(time)+0900"]) == nil)
}

@Test func eachFormatHasItsOwnSeparatorsAndLength() throws {
    for clock in ["", "2024:07:01 19:00:0", "2024:07:01 19:00:00Z", "2024-07-01 19:00:00", "2024:07:01T19:00:00",
                  "2024:07:01 19-00:00", "2024:07:01 19:00-00"] {
        #expect(ImageIOPhotoMetadataReader.parseEXIFDate(clock) == nil, "\(clock)")
    }
    for tag in ["2024-07-01T19:00:0Z", "2024:07:01T19:00:00Z", "2024-07-01 19:00:00Z",
                "2024-07-01T19-00:00Z", "2024-07-01T19:00-00Z"] {
        #expect(try videoDate([appleTag: tag]) == nil, "\(tag)")
    }
}

// ffmpeg can write the creation time twice, and ffprobe then joins the two.
private let doubledCreationTime = "2024-07-01T10:00:00.000000Z;2024-07-01T10:00:00Z"

@Test func recordedLocalTimeWinsOverAMalformedCreationTime() throws {
    let localTime = "2024-07-01T19:00:00+0900"
    let expected = try photoDate("2024:07:01 19:00:00")
    // `try?` turns a rejected video into nil, so it fails the comparison.
    #expect((try? videoDate([appleTag: localTime, "creation_time": doubledCreationTime])) == expected)
    #expect((try? videoDate([appleTag: localTime, "creation_time": 7])) == expected)
}

@Test func malformedCreationTimeIsRejectedWithoutAValidAppleTag() {
    #expect(throws: ImageDecodingError.invalidMetadata) {
        try videoDate(["creation_time": doubledCreationTime])
    }
    #expect(throws: ImageDecodingError.invalidMetadata) {
        try videoDate([appleTag: "yesterday", "creation_time": doubledCreationTime])
    }
}

@Test func onlyTheTwoDateTagsAreRequestedFromAVideo() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-tags-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    // Stands in for ffprobe: it saves its arguments, one per line, next to itself.
    let probe = directory.appendingPathComponent("probe")
    try Data("#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$0.arguments\"\necho '{}'\n".utf8).write(to: probe)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: probe.path)

    _ = try ChidoriImageDecoder(videoExecutablePath: probe.path).videoMetadata(atPath: "video.mov", cancellation: ReadCancellation())

    let arguments = try String(contentsOf: probe.appendingPathExtension("arguments"), encoding: .utf8)
        .split(separator: "\n")
    let option = try #require(arguments.firstIndex(of: "-show_entries"))
    let tags = arguments[option + 1].split(separator: ":")
        .filter { $0.contains("tags") }
    #expect(Set(tags) == ["stream_tags=creation_time", "format_tags=creation_time,\(appleTag)"])
}
