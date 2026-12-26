/// Counts the photos and videos that have each keyword or one inside it.
public struct KeywordPhotoCount {
    public init(keywords: [(id: Int64, parentID: Int64?)]) {}

    public mutating func addItem(with keywordIDs: [Int64]) {}

    public var totals: [Int64: Int] { [:] }
}
