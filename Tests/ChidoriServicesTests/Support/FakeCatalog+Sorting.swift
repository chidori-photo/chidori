import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

extension FakeCatalog {
    func applyRandomKeys(folderID: Int64, assignments: [RandomKeyAssignment]) throws {
        guard storedFolders[folderID] != nil else {
            throw CatalogError.folderNotFound(folderID)
        }
        let currentIDs = Set(
            storedMediaItems.values.filter { $0.folderID == folderID }.map(\.id)
        )
        var assigned = Set<Int64>()
        for assignment in assignments {
            guard assignment.itemID > 0,
                  currentIDs.contains(assignment.itemID),
                  assigned.insert(assignment.itemID).inserted else {
                throw CatalogError.invalidRandomKeyAssignment
            }
        }
        guard assigned.count == currentIDs.count else {
            throw CatalogError.invalidRandomKeyAssignment
        }
        var updated = storedMediaItems
        for assignment in assignments {
            guard let existing = updated[assignment.itemID] else {
                throw CatalogError.invalidRandomKeyAssignment
            }
            updated[assignment.itemID] = try MediaItem(
                id: existing.id,
                volumeID: existing.volumeID,
                folderID: existing.folderID,
                kind: existing.kind,
                path: existing.path,
                randomKey: assignment.randomKey,
                metadata: existing.metadata,
                fileSize: existing.fileSize,
                modifiedAt: existing.modifiedAt,
                dateAdded: existing.dateAdded,
                contentFingerprint: existing.contentFingerprint,
                isMissing: existing.isMissing,
                isProvisional: existing.isProvisional,
                colorLabel: existing.colorLabel
            )
        }
        storedMediaItems = updated
    }
}
