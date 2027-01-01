import ChidoriDomain

/// Closing everything in one of the three trees, or all but the way to what is open (#1013).
///
/// `clicked` is the row that the user right-clicked, or nil for the menu bar.
extension AppModel {
    func closingFolders(clicked: Int64? = nil) -> OutlineClosing<Int64> {
        let list = folderList
        return OutlineClosing(
            name: "Folders", nodes: list.nodes, memory: folderTree.memory,
            parent: { list.known([$0]).first?.parentID },
            openID: selectedSource?.folderID, clickedID: clicked ?? selectedFolderIDs.first,
            // Without the root folder open, there would be only one row.
            keepsTopLevel: true,
            whyOff: isSidebarHidden == true ? Self.hiddenList : nil)
    }

    func closingCollections(clicked: CollectionRowID? = nil) -> OutlineClosing<CollectionRowID> {
        let tree = collections.tree
        return OutlineClosing(
            name: "Collection Folders", nodes: collections.nodes, memory: collections.memory,
            parent: { row in
                let holder = switch tree?.entry(row) {
                case .folder(let folder): folder.parentID
                case .collection(let collection): collection.folderID
                case nil: Int64?.none
                }
                return holder.map(CollectionRowID.folder)
            },
            openID: collections.requested.map(CollectionRowID.collection), clickedID: clicked ?? collections.highlighted,
            whyOff: isSidebarHidden == true || !expandsCollections ? Self.hiddenList : nil)
    }

    func closingKeywords(clicked: Int64? = nil) -> OutlineClosing<Int64> {
        let tree = keywordList.tree
        return OutlineClosing(
            name: "Keywords", nodes: keywordList.nodes, memory: keywordList.memory,
            parent: { tree?.keyword(id: $0)?.parentID },
            clickedID: clicked ?? keywordList.highlighted,
            whyOff: !showsRightPanel || !expandsKeywordList ? Self.hiddenList
                : keywordList.isNarrowed ? "The list shows only what fits the text above it." : nil)
    }

    private static let hiddenList = "This list is hidden."
}
