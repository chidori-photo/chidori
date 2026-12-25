/// How many of some items have each keyword. Those that can get keywords count apart from
/// the unsupported files, which can only still have some (decision 0021).
public struct KeywordCounts: Equatable, Sendable {
    /// How many of the items can get keywords.
    public let photoCount: Int
    /// How many can't.
    public let otherCount: Int
    /// On how many of the first each keyword is, by keyword ID. Those on none are left out.
    public let onPhotos: [Int64: Int]
    /// The same for the others.
    public let onOthers: [Int64: Int]

    public init(
        photoCount: Int = 0, otherCount: Int = 0, onPhotos: [Int64: Int] = [:], onOthers: [Int64: Int] = [:]
    ) {
        self.photoCount = photoCount
        self.otherCount = otherCount
        self.onPhotos = onPhotos
        self.onOthers = onOthers
    }

    /// Whether there are only items that can't get any. Not so without any items.
    public var noneCanGetKeywords: Bool { photoCount == 0 && otherCount > 0 }

    /// On how many of all items each keyword is.
    public var onAll: [Int64: Int] { onPhotos.merging(onOthers, uniquingKeysWith: +) }
}
