import GRDB
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Test-only helper for a state that no command of the catalog can cause.
protocol DamagedTreeSeeding {
    /// Puts a folder inside another one without checking anything.
    func putFolder(_ folderID: Int64, inside parentID: Int64) throws
}

extension CatalogDatabase: DamagedTreeSeeding {
    func putFolder(_ folderID: Int64, inside parentID: Int64) throws {
        try write { db in
            try db.execute(
                sql: "UPDATE folders SET parent_id = ? WHERE id = ?", arguments: [parentID, folderID])
        }
    }
}

extension FakeCatalog: DamagedTreeSeeding {
    func putFolder(_ folderID: Int64, inside parentID: Int64) throws {
        guard let folder = storedFolders[folderID] else {
            throw CatalogError.folderNotFound(folderID)
        }
        storedFolders[folderID] = try Folder(
            id: folder.id,
            volumeID: folder.volumeID,
            parentID: parentID,
            path: folder.path,
            indexState: folder.indexState,
            lastCheckedAt: folder.lastCheckedAt
        )
    }
}

extension FakeCatalog: ShuffleCatalog {
    func shuffleInput(
        of population: Population,
        for configuration: ShuffleConfiguration,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationInput {
        try checkCancellation()
        let items = try items(of: population)
        let folderIDs = try folderIDs(of: population)
        let missing = items.filter { $0.isMissing || storedFolders[$0.folderID]?.isMissing == true }
        let present = items.filter { !missing.contains($0) }
        guard let grouping = configuration.grouping else {
            return PopulationInput(
                input: try ShuffleInput(
                    ungrouped: present.map(\.id), missingItemIDs: missing.map(\.id)),
                lastItemID: lastItemID)
        }

        // Folders that contain each other matter only to those who need the tree.
        var tree: ShuffleFolderTree?
        if configuration.needsFolderTree || grouping == .topLevelFolder {
            tree = try ShuffleFolderTree(folderIDs.map { id in
                let parentID = storedFolders[id]?.parentID
                // The root folder has no parent, so only an open folder can be inside itself.
                let isRoot = parentID == nil || id == population.source.folderID
                    && !(population.includesSubfolders && folderIDs.contains(parentID ?? 0))
                return .init(folderID: id, parentID: isRoot ? nil : parentID)
            })
        }
        let shuffled = present.map { item in
            let group: ShuffleGroupKey = switch grouping {
            case .folder: .folder(item.folderID)
            case .topLevelFolder: .folder(tree?.topLevelFolder(of: item.folderID) ?? 0)
            case .captureYear: .captureYear(item.captureDate)
            case .captureMonth: .captureMonth(item.captureDate)
            case .captureDay: .captureDay(item.captureDate)
            case .colorLabel: .colorLabel(item.colorLabel)
            case .kind: .kind(item.kind)
            }
            return ShuffleItem(id: item.id, group: group)
        }
        return PopulationInput(
            input: try ShuffleInput(
                shuffled, groupedBy: grouping, in: tree, missingItemIDs: missing.map(\.id)),
            lastItemID: lastItemID)
    }

    func itemIDs(
        of population: Population,
        newerThan itemID: Int64?,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationItemIDs {
        try checkCancellation()
        let ids = try items(of: population).map(\.id)
        return PopulationItemIDs(
            itemIDs: ids.filter { $0 > itemID ?? 0 }, lastItemID: lastItemID)
    }

    func sortedItemIDs(
        of population: Population, by order: StoredSortOrder
    ) async throws -> PopulationItemIDs {
        try Task.checkCancellation()
        let items = try items(of: population)
        return PopulationItemIDs(
            itemIDs: FolderSort.sorted(items, by: order).map(\.id), lastItemID: lastItemID)
    }

    private var lastItemID: Int64 { storedMediaItems.keys.max() ?? 0 }

    private func items(of population: Population) throws -> [MediaItem] {
        if case .collection(let id) = population { return try items(inSmartCollection: id) }
        let folderIDs = try folderIDs(of: population)
        return storedMediaItems.values.filter { folderIDs.contains($0.folderID) }
    }

    /// The folders that a population can have items in: all of them for a smart collection.
    private func folderIDs(of population: Population) throws -> Set<Int64> {
        guard case .folder(let folderID, let includesSubfolders) = population else {
            return Set(storedFolders.keys)
        }
        guard storedFolders[folderID] != nil else {
            throw CatalogError.folderNotFound(folderID)
        }
        var found: Set<Int64> = [folderID]
        var next = includesSubfolders ? [folderID] : []
        while let parentID = next.popLast() {
            for child in storedFolders.values
            where child.parentID == parentID && found.insert(child.id).inserted {
                next.append(child.id)
            }
        }
        return found
    }
}
