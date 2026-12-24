// Covers which photos are released first in features/browsing/large-folders.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Compares the list with a plain array, which is slow but obviously right,
/// over many random steps.
@Test func recencyListAgreesWithASimpleArray() {
    var random = SplitMix64(seed: 5)
    var list = RecencyList()
    var expected: [Int64] = []
    for _ in 0..<5_000 {
        let id = Int64(random.next() % 40)
        switch random.next() % 5 {
        case 0:
            list.remove(id)
            expected.removeAll { $0 == id }
        case 1:
            let kept = Set((0..<20).map { _ in Int64(random.next() % 40) })
            let index = expected.firstIndex { !kept.contains($0) }
            // The kept ones before it count as used, in the same order.
            let passed = expected.prefix(index ?? 0)
            let removed = index.map { expected[$0] }
            #expect(list.removeOldest(keeping: kept) == removed)
            if let index {
                expected = Array(expected[(index + 1)...]) + passed
            }
        default:
            list.use(id)
            expected.removeAll { $0 == id }
            expected.append(id)
        }
        #expect(list.count == expected.count)
    }
    var rest: [Int64] = []
    while let id = list.removeOldest(keeping: []) {
        rest.append(id)
    }
    #expect(rest == expected)
}

@MainActor
private func load(_ ids: ClosedRange<Int64>, into loaded: LoadedMediaItems) throws {
    for id in ids {
        loaded.insert(try MediaItem(
            id: id, volumeID: 1, folderID: 1, kind: .photo, path: try RelativePath("Library/\(id).jpg"),
            metadata: .photo(try PhotoMetadata(captureDate: id)), fileSize: 1, modifiedAt: 1, dateAdded: 1,
            contentFingerprint: nil))
    }
}

/// Scrolling through a large selection: each page looks at its own photos, not at all
/// selected ones again.
@MainActor
@Test func selectedPhotosArePassedOnlyOnceForTheSameSelection() throws {
    let loaded = LoadedMediaItems()
    var asked = 0
    func release(keeping kept: Set<Int64> = [], revision: Int = 1, selected: ClosedRange<Int64>) -> [Int64] {
        asked = 0
        return loaded.release(downTo: 10, keeping: kept, selectionRevision: revision) {
            asked += 1
            return selected.contains($0)
        }
    }
    try load(1...1_000, into: loaded)
    #expect(release(selected: 1...1_100).isEmpty)
    #expect(asked == 1_000)
    for page in 0..<10 as Range<Int64> {
        let new = 1_001 + page * 10...1_010 + page * 10
        try load(new, into: loaded)
        // Other photos are in view with each page.
        #expect(release(keeping: [new.lowerBound, page + 1], selected: 1...1_100).isEmpty)
        #expect(asked <= 11, "page \(page)")
    }
    #expect(loaded.count == 1_100)

    // Beyond the selection, photos are released, still without passing the selected ones.
    try load(2_001...2_010, into: loaded)
    #expect(release(keeping: [2_001], selected: 1...1_100) == Array(2_002...2_010))
    #expect(asked <= 11)
    #expect(release(selected: 1...1_100) == [2_001])
}

@MainActor
@Test func photosThatAreNoLongerSelectedAreReleasedByTheirLastUse() throws {
    let loaded = LoadedMediaItems()
    try load(1...20, into: loaded)
    #expect(loaded.release(downTo: 4, keeping: [], selectionRevision: 1) { _ in true }.isEmpty)
    loaded.noteUse(of: 1)
    loaded.remove(2)
    let released = loaded.release(downTo: 4, keeping: [5], selectionRevision: 2) { $0 == 3 }
    // 1 was shown last, 2 had left already, 3 is still selected, and 5 is in view.
    #expect(released == [4] + Array(6...19))
    #expect(loaded.count == 4)
    #expect([1, 3, 5, 20].allSatisfy { loaded[$0] != nil })
}

@MainActor
@Test func detailsOfSelectedPhotosGoOnceTheyAreNoLongerSelected() async throws {
    let folder = try await LargeFolder(names: (0..<12).map { String(format: "%02d.jpg", $0) }, loadedItemLimit: 3)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    let items = try folder.environment.getMediaItems.execute(ids: ids)
    model.selectAllItems(activating: nil)
    model.showReadItems(items)
    model.showReadItems(Array(items[..<2]))
    #expect(folder.items.count == ids.count)

    model.selection = MediaSelection([ids[4], ids[7]], activeID: ids[4])
    model.showReadItems(Array(items[..<1]))
    #expect(folder.items.map(\.id) == [ids[0], ids[4], ids[7]])
}
