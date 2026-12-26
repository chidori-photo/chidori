/// Counts the photos and videos that have each keyword or one inside it.
public struct KeywordPhotoCount {
    /// Each keyword has a place in the lists below. Asking them takes much less time than a
    /// dictionary, and a library can have millions of links between photos and keywords.
    private let places: [Int64: Int]
    /// The place of the keyword around each one.
    private let parents: [Int?]
    private var counts: [Int]
    /// The number of the last item that each keyword counted.
    private var lastItems: [Int]
    private var itemCount = 0

    /// - Parameter keywords: All of them, in any order.
    public init(keywords: [(id: Int64, parentID: Int64?)]) {
        let places = Dictionary(uniqueKeysWithValues: keywords.enumerated().map { ($1.id, $0) })
        self.places = places
        parents = keywords.map { $0.parentID.flatMap { places[$0] } }
        counts = Array(repeating: 0, count: keywords.count)
        lastItems = counts
    }

    /// Counts a photo or video once for each of its keywords and for each one around them.
    ///
    /// - Parameter keywordIDs: All keywords that it was given.
    public mutating func addItem(with keywordIDs: [Int64]) {
        itemCount += 1
        for id in keywordIDs {
            var next = places[id]
            // If a keyword has counted this item already, so have all around it.
            while let place = next, lastItems[place] != itemCount {
                lastItems[place] = itemCount
                counts[place] += 1
                next = parents[place]
            }
        }
    }

    /// The numbers by the ID of the keyword. Those without any have 0.
    public var totals: [Int64: Int] { places.mapValues { counts[$0] } }
}
