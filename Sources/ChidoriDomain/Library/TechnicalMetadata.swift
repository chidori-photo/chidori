/// EXIF orientation values 1 through 8.
///
/// Raw values match the catalog's `orientation` column and the EXIF
/// specification. Only this orientation and the other whitelisted technical
/// fields may be read from files (decision 0001 / domain invariant D6).
public enum PhotoOrientation: Int, CaseIterable, Hashable, Sendable {
    case up = 1
    case upMirrored = 2
    case down = 3
    case downMirrored = 4
    case leftMirrored = 5
    case right = 6
    case rightMirrored = 7
    case left = 8
}

/// Whitelisted technical metadata for a still image.
///
/// `captureDate` is the local clock time at capture (from EXIF), in milliseconds
/// as if that clock showed UTC, or nil when the file has no usable technical
/// date. Width and height are pixels; negative values cannot be constructed.
public struct PhotoMetadata: Hashable, Sendable {
    public let captureDate: Int64?
    public let width: Int?
    public let height: Int?
    public let orientation: PhotoOrientation?

    public init(
        captureDate: Int64? = nil,
        width: Int? = nil,
        height: Int? = nil,
        orientation: PhotoOrientation? = nil
    ) throws {
        if let width, width < 0 {
            throw CatalogError.invalidTechnicalMetadata
        }
        if let height, height < 0 {
            throw CatalogError.invalidTechnicalMetadata
        }
        self.captureDate = captureDate
        self.width = width
        self.height = height
        self.orientation = orientation
    }
}

/// Whitelisted technical metadata for a video container.
///
/// `captureDate` is the local clock time at capture, in milliseconds as if that
/// clock showed UTC, or nil when the container reports none. Duration is
/// milliseconds; codec is a short technical codec identifier such as `h264`,
/// never user metadata.
public struct VideoMetadata: Hashable, Sendable {
    public let captureDate: Int64?
    public let width: Int?
    public let height: Int?
    public let durationMilliseconds: Int64?
    public let codec: String?

    public init(
        captureDate: Int64? = nil,
        width: Int? = nil,
        height: Int? = nil,
        durationMilliseconds: Int64? = nil,
        codec: String? = nil
    ) throws {
        if let width, width < 0 {
            throw CatalogError.invalidTechnicalMetadata
        }
        if let height, height < 0 {
            throw CatalogError.invalidTechnicalMetadata
        }
        if let durationMilliseconds, durationMilliseconds < 0 {
            throw CatalogError.invalidTechnicalMetadata
        }
        if let codec {
            let scalars = Array(codec.unicodeScalars)
            guard !scalars.isEmpty,
                  scalars.count <= 64,
                  scalars.allSatisfy({ $0.value >= 33 && $0.value <= 126 }) else {
                throw CatalogError.invalidTechnicalMetadata
            }
        }
        self.captureDate = captureDate
        self.width = width
        self.height = height
        self.durationMilliseconds = durationMilliseconds
        self.codec = codec
    }
}

/// The only technical metadata a media item may store, paired with its kind.
///
/// Photo files carry `photo` metadata, videos carry `video` metadata, and
/// unsupported files carry none. Embedded keywords, ratings, labels,
/// descriptions and GPS are never represented and cannot be imported (S2).
public enum TechnicalMetadata: Hashable, Sendable {
    case photo(PhotoMetadata)
    case video(VideoMetadata)
    case unsupported

    /// The kind of item these details belong to.
    public var kind: MediaKind {
        switch self {
        case .photo: .photo
        case .video: .video
        case .unsupported: .unsupported
        }
    }

    /// The local clock time at capture, in milliseconds as if that clock showed
    /// UTC, or nil when unavailable.
    public var captureDate: Int64? {
        switch self {
        case .photo(let photo): photo.captureDate
        case .video(let video): video.captureDate
        case .unsupported: nil
        }
    }
}
