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
        let result: Result<PhotoMetadata, ImageDecodingError>
        do {
            result = try PartlyReadPhoto(path: path).look(Self.metadata)
        } catch {
            // The caller finds out whether the NAS is gone.
            throw ImageDecodingError.unreadable
        }
        return try result.get()
    }

    private static func metadata(of source: CGImageSource?) -> Result<PhotoMetadata, ImageDecodingError> {
        Result { () throws(ImageDecodingError) in try readMetadata(of: source) }
    }

    private static func readMetadata(of source: CGImageSource?) throws(ImageDecodingError) -> PhotoMetadata {
        guard let source else {
            throw ImageDecodingError.unreadable
        }
        guard let rawProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil),
              let properties = rawProperties as? [CFString: Any] else {
            throw ImageDecodingError.unreadable
        }

        // ImageIO also has properties for a TIFF without a picture, or with less data than its
        // size needs, but then they don't say how large it is. Nothing could show such a file.
        guard let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            throw ImageDecodingError.unreadable
        }

        var orientation: PhotoOrientation?
        if let number = properties[kCGImagePropertyOrientation] as? NSNumber {
            orientation = PhotoOrientation(rawValue: number.intValue)
        }

        var captureDate: Int64?
        if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let dateString = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            captureDate = parseEXIFDate(dateString)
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
    /// UTC.
    static func parseEXIFDate(_ value: String) -> Int64? {
        let scalars = Array(value.unicodeScalars)
        guard scalars.count == ClockTime.length else {
            return nil
        }
        return ClockTime(scalars, dateSeparator: ":", timeSeparator: " ")?.milliseconds
    }
}
