// Stub entry points for technical metadata; implementation follows tests.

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
        self.captureDate = captureDate
        self.width = width
        self.height = height
        self.orientation = orientation
    }
}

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
        self.captureDate = captureDate
        self.width = width
        self.height = height
        self.durationMilliseconds = durationMilliseconds
        self.codec = codec
    }
}

public enum TechnicalMetadata: Hashable, Sendable {
    case photo(PhotoMetadata)
    case video(VideoMetadata)
    case unsupported
}
