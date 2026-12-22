/// Why photos can't be shuffled. Numbers are the IDs of the item or folder at
/// fault.
public enum ShuffleError: Error, Equatable, Sendable {
    /// An item is in the population twice.
    case repeatedItem(Int64)
    /// A folder is in the tree twice.
    case repeatedFolder(Int64)
    /// The tree has no folder at all.
    case emptyFolderTree
    /// More than one folder has no parent. This is the second of them.
    case secondRootFolder(Int64)
    /// A folder's parent isn't in the tree.
    case unknownParentFolder(Int64)
    /// A folder can't be reached from the root folder, because it is inside
    /// itself or inside folders that are.
    case folderCycle(Int64)
    /// An item is in a folder that isn't in the tree.
    case itemInUnknownFolder(itemID: Int64, folderID: Int64)
    /// The input was made for another grouping than the configuration has. Nil
    /// stands for no groups.
    case groupingMismatch(input: ShuffleGrouping?, configuration: ShuffleGrouping?)
    /// A hierarchical shuffle needs an input with a folder tree.
    case missingFolderTree
}
