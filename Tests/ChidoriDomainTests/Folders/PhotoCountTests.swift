// Covers which folders have a number, and which, in features/browsing/photo-counts.feature.
import Testing
import ChidoriDomain

/// Folders by their ID: 1 is the root folder, and `parent` says where each of the others is.
private func count(_ id: Int64, in parent: Int64?, _ state: IndexState, _ items: Int = 0) -> PhotoCount {
    PhotoCount(folderID: id, parentID: parent, indexState: state, itemCount: items)
}

@Test func aFolderCountsEverythingInsideItAtAnyDepth() {
    let totals = PhotoCount.totals(parentFirst: [
        count(1, in: nil, .indexed, 1), count(2, in: 1, .indexed, 20), count(3, in: 1, .indexed, 300),
        count(4, in: 2, .indexed), count(5, in: 4, .indexed, 4_000),
    ])
    #expect(totals == [1: 4_321, 2: 4_020, 3: 300, 4: 4_000, 5: 4_000])
}

@Test(arguments: [
    // Indexed and empty is known.
    (count(1, in: nil, .indexed), 0),
    // Nobody has looked.
    (count(1, in: nil, .notIndexed), nil),
    // Waits for the job, which may be hours away from it, also if it was indexed before.
    (count(1, in: nil, .indexing), nil),
    // The job has begun with it.
    (count(1, in: nil, .indexing, 7), 7),
    (count(1, in: nil, .stale, 7), 7),
    // Is missing, or came back and wasn't checked yet.
    (count(1, in: nil, .stale), nil),
])
func onlyWhatIsKnownHasANumber(_ folder: PhotoCount, expected: Int?) {
    #expect(PhotoCount.totals(parentFirst: [folder])[1] == expected)
}

@Test func aFolderHasTheNumberOfWhatIsKnownInsideIt() {
    let totals = PhotoCount.totals(parentFirst: [
        // Not indexed itself, but one deep inside is.
        count(1, in: nil, .notIndexed), count(2, in: 1, .notIndexed), count(3, in: 2, .indexed, 5),
        // Everything known inside is indexed and empty, or isn't known.
        count(4, in: 1, .notIndexed), count(5, in: 4, .indexed), count(6, in: 4, .notIndexed),
        count(7, in: 1, .notIndexed), count(8, in: 7, .notIndexed),
        // The only one inside is gone.
        count(9, in: 1, .notIndexed), count(10, in: 9, .stale),
        // Of the two inside, one may have changed.
        count(11, in: 1, .indexed), count(12, in: 11, .stale), count(13, in: 11, .indexed, 60),
        count(14, in: 1, .notIndexed), count(15, in: 14, .stale),
    ])
    #expect(totals == [1: 65, 2: 5, 3: 5, 4: 0, 5: 0, 11: 60, 13: 60])
}
