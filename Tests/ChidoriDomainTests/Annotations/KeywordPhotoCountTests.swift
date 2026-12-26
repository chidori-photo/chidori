// Covers "The number of a keyword" in features/labeling/keyword-counts.feature.
import Testing
import ChidoriDomain

/// Italy > Rome > Forum, Italy > Food, and France. A keyword that was moved later can have a
/// lower ID than the one it is in.
private let (forum, rome, italy, food, france) = (Int64(1), Int64(2), Int64(3), Int64(4), Int64(5))

/// - Parameter items: The keywords of each photo.
private func totals(_ items: [[Int64]]) -> [Int64: Int] {
    var count = KeywordPhotoCount(keywords: [
        (forum, rome), (rome, italy), (italy, nil), (food, italy), (france, nil),
    ])
    for keywordIDs in items { count.addItem(with: keywordIDs) }
    return count.totals
}

@Test(arguments: [
    // Those around a keyword count its photos too, and the others don't.
    ([[forum]], [1, 1, 1, 0, 0]),
    ([[italy], [rome], [forum]], [1, 2, 3, 0, 0]),
    // A photo counts once, however many of them it has and in whichever order they come.
    ([[forum, rome, italy, food]], [1, 1, 1, 1, 0]),
    ([[italy, food, rome, forum]], [1, 1, 1, 1, 0]),
    // The next photo counts again.
    ([[rome, food], [rome, food], [france]], [0, 2, 2, 2, 1]),
    // Known to be without any.
    ([], [0, 0, 0, 0, 0]),
] as [([[Int64]], [Int])])
func aKeywordCountsEachPhotoWithItOrOneInsideItOnce(_ items: [[Int64]], expected: [Int]) {
    #expect(totals(items) == Dictionary(uniqueKeysWithValues: zip([forum, rome, italy, food, france], expected)))
}
