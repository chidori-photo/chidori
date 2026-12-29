import ChidoriDomain
import ChidoriServices

extension FakeCatalog: MoveReadinessCatalog {
    func moveReadiness(
        ofFolder folderID: Int64, at now: Int64, failures: ReadFailures
    ) async throws -> MoveReadiness {
        var count = MoveReadinessCount(
            of: folderID, among: storedFolders.values.sorted { $0.id < $1.id }.map {
                .init($0, lastLookAt: lastRescanAt[$0.volumeID])
            },
            waiting: try foldersWaitingForActiveJob(), at: now, failures: failures)
        let rootPath = storedFolders.values.first(where: \.isRoot)?.path.canonicalKey ?? ""
        let path = (storedFolders[folderID]?.path.canonicalKey ?? "").dropFirst(rootPath.count)
        for collection in storedSmartCollections.values.sorted(by: { $0.name.canonicalText < $1.name.canonicalText }) {
            count.add(collection, movingFolderAt: String(path))
        }
        count.addFilesInTwoSpellings(storedMediaItems.values.count {
            !$0.isMissing && $0.otherName != nil && count.folderIDs.contains($0.folderID)
        })
        // Unlike the real catalog, it goes through all photos.
        let photos = storedMediaItems.values.map { item in
            MoveReadinessCount.Photo(
                id: item.id, folderID: item.folderID, fileSize: item.fileSize, modifiedAt: item.modifiedAt,
                fingerprint: !item.isMissing && dueReads.isDue(item.id) ? nil : item.contentFingerprint, isMissing: item.isMissing,
                isProvisional: item.isProvisional, isAnnotated: item.isAnnotated)
        }
        var group = MoveReadinessCount.SameSize<ContentFingerprint>()
        for (_, sameSize) in Dictionary(grouping: photos, by: \.fileSize) {
            for (_, same) in Dictionary(grouping: sameSize, by: \.fingerprint).sorted(by: { a, _ in a.key == nil }) {
                for photo in same { count.add(photo, to: &group) }
            }
        }
        count.end(&group)
        return count.result
    }
}
