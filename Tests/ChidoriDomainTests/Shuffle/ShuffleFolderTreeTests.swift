// Covers features/browsing/shuffle.feature: "A damaged folder tree is reported"
// and the folders behind the hierarchical shuffle.
import Testing
@testable import ChidoriDomain

/// A tree from pairs of folder and parent.
private func tree(_ links: [(Int64, Int64?)]) throws(ShuffleError) -> ShuffleFolderTree {
    try ShuffleFolderTree(links.map { .init(folderID: $0.0, parentID: $0.1) })
}

@Test func aFolderTreeListsParentsBeforeTheirChildren() throws {
    // IDs don't say which folder contains which: here a child has a lower one.
    let folders = try tree([(9, nil), (4, 9), (7, 4), (2, 7), (5, 9)])
    #expect(folders.folderIDs == [2, 4, 5, 7, 9])
    #expect(folders.topDown.map { folders.folderIDs[$0] } == [9, 4, 5, 7, 2])
}

@Test func everyFolderKnowsItsTopLevelFolder() throws {
    let folders = try tree([(9, nil), (4, 9), (7, 4), (2, 7), (5, 9)])
    #expect(folders.topLevelFolder(of: 2) == 4)
    #expect(folders.topLevelFolder(of: 7) == 4)
    #expect(folders.topLevelFolder(of: 4) == 4)
    #expect(folders.topLevelFolder(of: 5) == 5)
    // The open folder's own photos are a group of their own.
    #expect(folders.topLevelFolder(of: 9) == 9)
    #expect(folders.topLevelFolder(of: 1) == nil)
}

@Test func damagedFolderTreesAreRefused() {
    #expect(throws: ShuffleError.emptyFolderTree) { try tree([]) }
    #expect(throws: ShuffleError.repeatedFolder(2)) { try tree([(1, nil), (2, 1), (2, 1)]) }
    #expect(throws: ShuffleError.secondRootFolder(3)) { try tree([(3, nil), (1, nil), (2, 1)]) }
    #expect(throws: ShuffleError.unknownParentFolder(2)) { try tree([(1, nil), (2, 8)]) }
    // A folder inside itself, a circle beside the root, and nothing but a circle.
    #expect(throws: ShuffleError.folderCycle(2)) { try tree([(1, nil), (2, 2)]) }
    #expect(throws: ShuffleError.folderCycle(3)) { try tree([(1, nil), (2, 1), (3, 4), (4, 3), (5, 4)]) }
    #expect(throws: ShuffleError.folderCycle(1)) { try tree([(1, 2), (2, 1)]) }
}

@Test func veryDeepFolderTreesDoNotOverflowTheStack() throws {
    let depth = Int64(100_000)
    let folders = try tree((1...depth).map { ($0, $0 == 1 ? nil : $0 - 1) })
    #expect(folders.topLevelFolder(of: depth) == 2)
}
