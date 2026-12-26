// Covers features/browsing/filter.feature.
import Testing
import ChidoriDomain

@Test func onlyAFilterWithoutKeywordsAndLabelsIsEmpty() {
    #expect(MediaFilter().isEmpty)
    #expect(!MediaFilter(keywordIDs: [1]).isEmpty)
    #expect(!MediaFilter(labels: [.red]).isEmpty)
    // "No label" is something to look for.
    #expect(!MediaFilter(labels: [nil]).isEmpty)
}

@Test func aSnapshotKeepsItsOrderWhenItemsAreHidden() throws {
    let population = Population(folderID: 7, includesSubfolders: true)
    let snapshot = try MediaIDSnapshot(population: population, itemIDs: [9, 3, 5, 1])
    #expect(try snapshot.keeping([1, 5, 9, 77]) == MediaIDSnapshot(population: population, itemIDs: [9, 5, 1]))
    #expect(snapshot.keeping([]).isEmpty)
    #expect(snapshot.keeping([9, 3, 5, 1]) == snapshot)
}

/// A root folder with one subfolder, which has another one in it.
@Test(arguments: [
    // What the open folder is, what the one deep below is, and whether a view of the
    // open folder alone and one with subfolders may lack photos.
    (IndexState.indexed, IndexState.indexed, false, false),
    (.indexed, .notIndexed, false, true),
    (.indexed, .indexing, false, true),
    (.indexed, .stale, false, true),
    (.notIndexed, .indexed, true, true),
    (.indexing, .indexed, true, true),
    (.stale, .indexed, true, true),
])
func aViewIsPartialIfItCoversFoldersThatAreNotIndexed(
    open: IndexState, deep: IndexState, own: Bool, whole: Bool
) throws {
    func folder(_ id: Int64, _ path: String, _ state: IndexState, isMissing: Bool = false, lastCheckedAt: Int64? = nil
    ) throws -> Folder {
        try Folder(
            id: id, volumeID: 1, parentID: id == 1 ? nil : id - 1, path: try RelativePath(path), indexState: state,
            lastCheckedAt: lastCheckedAt ?? (state == .indexed ? 5 : nil), isMissing: isMissing)
    }
    let root = try folder(1, "L", open)
    let marks = FolderTreeMarks(parentFirst: [root, try folder(2, "L/A", .indexed), try folder(3, "L/A/B", deep)])
    #expect(marks.isPartial(Population(folderID: 1), openFolder: root) == own)
    #expect(marks.isPartial(Population(folderID: 1, includesSubfolders: true), openFolder: root) == whole)

    // The mark of the open folder doesn't show that this one, once complete, may have
    // changed, but photos may be lacking.
    let changed = try folder(2, "L/A", .stale, lastCheckedAt: 1)
    let marksAbove = FolderTreeMarks(parentFirst: [root, changed])
    #expect(marksAbove.isPartial(Population(folderID: 1, includesSubfolders: true), openFolder: root))

    // Nothing more can be found in a missing folder.
    let gone = try folder(2, "L/A", .stale, isMissing: true)
    let missing = FolderTreeMarks(parentFirst: [root, gone])
    for includesSubfolders in [false, true] {
        let population = Population(folderID: 2, includesSubfolders: includesSubfolders)
        #expect(!missing.isPartial(population, openFolder: gone))
    }
}
