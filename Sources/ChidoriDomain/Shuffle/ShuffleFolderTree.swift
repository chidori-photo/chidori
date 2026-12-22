/// The folders of a hierarchical shuffle: the open folder and all below it.
///
/// It is made from the folders' parent links, which come from the catalog, so
/// everything a damaged catalog could contain is refused with a typed error.
/// Folders are kept in arrays and named by their position there, not as objects
/// that refer to each other. Every walk through the tree is a loop: with a
/// function that calls itself, a very deep tree could overflow the call stack,
/// which crashes the app.
public struct ShuffleFolderTree: Sendable {
    /// One folder and the folder it is in; nil for the root of the tree, which is
    /// the open folder even if the catalog knows a parent of it.
    public struct Link: Sendable {
        public let folderID: Int64
        public let parentID: Int64?

        public init(folderID: Int64, parentID: Int64?) {
            self.folderID = folderID
            self.parentID = parentID
        }
    }

    /// Sorted, so the order of the links doesn't matter.
    let folderIDs: [Int64]
    /// The position of each folder's parent; nil for the root.
    let parents: [Int?]
    /// All positions, each parent before its children. The first is the root.
    let topDown: [Int]
    /// Only for looking up IDs. The order of a dictionary is different in every
    /// launch, so nothing may loop over it.
    private let positions: [Int64: Int]
    /// For each folder, the folder directly below the root that contains it.
    private let topLevelFolders: [Int]

    public init(_ links: [Link]) throws(ShuffleError) {
        let links = links.sorted { $0.folderID < $1.folderID }
        var positions: [Int64: Int] = [:]
        positions.reserveCapacity(links.count)
        for (position, link) in links.enumerated() {
            guard positions.updateValue(position, forKey: link.folderID) == nil else {
                throw .repeatedFolder(link.folderID)
            }
        }

        var root: Int?
        var parents: [Int?] = []
        parents.reserveCapacity(links.count)
        for (position, link) in links.enumerated() {
            guard let parentID = link.parentID else {
                guard root == nil else { throw .secondRootFolder(link.folderID) }
                root = position
                parents.append(nil)
                continue
            }
            guard let parent = positions[parentID] else {
                throw .unknownParentFolder(link.folderID)
            }
            parents.append(parent)
        }
        guard let first = links.first else { throw .emptyFolderTree }
        // If every folder has a parent, following them never ends.
        guard let root else { throw .folderCycle(first.folderID) }

        // Visit the folders from the root down, level by level. The array is also
        // the list of folders still to visit. Each has one parent, so none is
        // visited twice and this ends even with a cycle, which is never reached.
        let children = Self.children(of: parents)
        var topDown = [root]
        topDown.reserveCapacity(links.count)
        var topLevelFolders = Array(repeating: -1, count: links.count)
        topLevelFolders[root] = root
        var visited = 0
        while visited < topDown.count {
            let folder = topDown[visited]
            visited += 1
            for child in children.folders[children.starts[folder]..<children.starts[folder + 1]] {
                topLevelFolders[child] = folder == root ? child : topLevelFolders[folder]
                topDown.append(child)
            }
        }
        if let unreached = topLevelFolders.firstIndex(of: -1) {
            throw .folderCycle(links[unreached].folderID)
        }

        self.folderIDs = links.map(\.folderID)
        self.parents = parents
        self.topDown = topDown
        self.positions = positions
        self.topLevelFolders = topLevelFolders
    }

    /// The folder directly below the root that contains this folder, for
    /// `ShuffleGrouping.topLevelFolder`. For the root it is the root itself, so
    /// the open folder's own items form one group. Nil if the tree doesn't have
    /// the folder.
    public func topLevelFolder(of folderID: Int64) -> Int64? {
        position(of: folderID).map { folderIDs[topLevelFolders[$0]] }
    }

    func position(of folderID: Int64) -> Int? {
        positions[folderID]
    }

    /// The subfolders of every folder in one array, instead of an array for each:
    /// those of folder `f` are at `starts[f]..<starts[f + 1]`.
    private static func children(of parents: [Int?]) -> (folders: [Int], starts: [Int]) {
        var starts = Array(repeating: 0, count: parents.count + 1)
        // `case let parent?` skips the root, whose parent is nil.
        for case let parent? in parents {
            starts[parent + 1] += 1
        }
        for folder in parents.indices {
            starts[folder + 1] += starts[folder]
        }
        var next = starts
        var folders = Array(repeating: 0, count: starts[parents.count])
        for (folder, parent) in parents.enumerated() {
            guard let parent else { continue }
            folders[next[parent]] = folder
            next[parent] += 1
        }
        return (folders, starts)
    }
}
