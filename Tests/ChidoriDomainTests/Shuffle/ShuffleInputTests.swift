// Covers features/browsing/shuffle.feature: the population behind "Every photo
// appears exactly once" and "The same seed gives the same order".
import Testing
@testable import ChidoriDomain

private func item(_ id: Int64, in group: Int64) -> ShuffleItem {
    ShuffleItem(id: id, group: .folder(group))
}

@Test func theInputIsSortedByGroupAndID() throws {
    let input = try ShuffleInput([item(5, in: 2), item(9, in: 1), item(1, in: 2), item(3, in: 8)], groupedBy: .folder)
    #expect(input.itemIDs == [9, 1, 5, 3])
    #expect(input.groupStarts == [0, 1, 3, 4])
    #expect(input.groupSizes == [1, 2, 1])
}

@Test func anInputWithoutGroupsIsSortedByID() throws {
    let input = try ShuffleInput(ungrouped: [5, 9, 1, 3], missingItemIDs: [8, 7])
    #expect(input.itemIDs == [1, 3, 5, 9])
    #expect(input.missingItemIDs == [7, 8])
    #expect(throws: ShuffleError.repeatedItem(5)) { try ShuffleInput(ungrouped: [5, 1, 5]) }
    #expect(throws: ShuffleError.repeatedItem(5)) {
        try ShuffleInput(ungrouped: [5, 1], missingItemIDs: [5])
    }
}

@Test func anEmptyInputHasNoGroups() throws {
    let input = try ShuffleInput([], groupedBy: .folder)
    #expect(input.itemIDs.isEmpty)
    #expect(input.groupSizes.isEmpty)
}

@Test func repeatedItemsAreRefusedAlsoAcrossGroups() throws {
    #expect(throws: ShuffleError.repeatedItem(5)) {
        try ShuffleInput([item(5, in: 1), item(3, in: 1), item(5, in: 1)], groupedBy: .folder)
    }
    #expect(throws: ShuffleError.repeatedItem(5)) {
        try ShuffleInput([item(5, in: 1), item(3, in: 2), item(5, in: 3)], groupedBy: .folder)
    }
}

@Test func missingItemsAreKeptApartAndCheckedToo() throws {
    let input = try ShuffleInput([item(5, in: 1)], groupedBy: .folder, missingItemIDs: [9, 2])
    #expect(input.itemIDs == [5])
    #expect(input.missingItemIDs == [2, 9])
    #expect(throws: ShuffleError.repeatedItem(5)) {
        try ShuffleInput([item(5, in: 1)], groupedBy: .folder, missingItemIDs: [5])
    }
    #expect(throws: ShuffleError.repeatedItem(9)) {
        try ShuffleInput([item(5, in: 1)], groupedBy: .folder, missingItemIDs: [9, 9])
    }
}

@Test func itemsMustBeInAFolderOfTheTree() throws {
    let tree = try ShuffleFolderTree([.init(folderID: 1, parentID: nil)])
    #expect(throws: ShuffleError.itemInUnknownFolder(itemID: 7, folderID: 2)) {
        try ShuffleInput([item(6, in: 1), item(7, in: 2)], groupedBy: .folder, in: tree)
    }
    #expect(throws: ShuffleError.repeatedItem(6)) {
        try ShuffleInput([item(6, in: 1), item(6, in: 1)], groupedBy: .folder, in: tree)
    }
}
