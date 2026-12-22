import Foundation
import ImageIO
import ChidoriDomain
import ChidoriServices

/// Reads whitelisted technical metadata from stills through ImageIO.
///
/// Only pixel dimensions, top-level orientation and EXIF `DateTimeOriginal` are
/// read. Embedded keywords, ratings, labels and GPS are ignored and never
/// copied into domain types (decision 0001 / system invariant S2).
struct ImageIOPhotoMetadataReader: Sendable {
    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        let url = URL(fileURLWithPath: path)
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            throw ImageDecodingError.unreadable
        }
        guard let rawProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil),
              let properties = rawProperties as? [CFString: Any] else {
            throw ImageDecodingError.unreadable
        }

        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue

        var orientation: PhotoOrientation?
        if let number = properties[kCGImagePropertyOrientation] as? NSNumber {
            orientation = PhotoOrientation(rawValue: number.intValue)
        }

        var captureDate: Int64?
        if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let dateString = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            captureDate = Self.parseEXIFDate(dateString)
        }

        do {
            return try PhotoMetadata(
                captureDate: captureDate,
                width: width,
                height: height,
                orientation: orientation
            )
        } catch {
            throw ImageDecodingError.invalidMetadata
        }
    }

    /// Parses EXIF `yyyy:MM:dd HH:mm:ss`, rejecting impossible calendar dates.
    ///
    /// The camera's clock time is stored in milliseconds as if that clock showed
    /// UTC. `FFprobeVideoMetadataReader` does the same for videos, so both sort
    /// together.
    static func parseEXIFDate(_ value: String) -> Int64? {
        let scalars = Array(value.unicodeScalars)
        guard scalars.count == 19,
              scalars[4].value == 58, scalars[7].value == 58, scalars[10].value == 32,
              scalars[13].value == 58, scalars[16].value == 58 else {
            return nil
        }
        func number(start: Int, length: Int) -> Int? {
            var result = 0
            for index in start..<(start + length) {
                let digit = scalars[index].value
                guard digit >= 48, digit <= 57 else {
                    return nil
                }
                result = result * 10 + Int(digit - 48)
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
              (0...59).contains(second),
              let timeZone = TimeZone(secondsFromGMT: 0) else {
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
        let milliseconds = date.timeIntervalSince1970 * 1000
        guard milliseconds.isFinite else {
            return nil
        }
        return Int64(exactly: milliseconds.rounded())
    }
}
