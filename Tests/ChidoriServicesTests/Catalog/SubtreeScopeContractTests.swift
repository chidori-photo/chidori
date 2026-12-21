import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func makeRoot(_ catalog: any CatalogStore & CatalogWriter, path: String = "Library") throws -> RootFolder {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    return try AddRootFolder(store: catalog, writer: catalog).execute(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath(path))
    )
}

private func assertSubtreeScopeContract(
    _ catalog: any CatalogStore & CatalogWriter
) throws {
    let root = try makeRoot(catalog)
    let year = try RelativePath("Library/2024")
    let trip = try RelativePath("Library/2024/Trip")
    let result = try catalog.registerSubtreeFoldersAndQueueScope(
        volumeID: root.volumeID,
        rootID: root.id,
        newFolders: [
            NewFolderPath(path: year, parentPath: try RelativePath("Library")),
            NewFolderPath(path: trip, parentPath: year),
        ],
        selectedPaths: [trip]
    )
    let folders = try catalog.folders()
    let yearFolder = try #require(folders.first { $0.path.canonicalKey == year.canonicalKey })
    let tripFolder = try #require(folders.first { $0.path.canonicalKey == trip.canonicalKey })
    #expect(yearFolder.parentID == root.id)
    #expect(yearFolder.indexState == .notIndexed)
    #expect(tripFolder.parentID == yearFolder.id)
    #expect(tripFolder.indexState == .indexing)
    #expect(result.plan.coveredFolderIDs == [tripFolder.id])
    #expect(result.plan.changes == [
        FolderIndexChange(folderID: tripFolder.id, from: .notIndexed, to: .indexing),
    ])
    let job = try #require(try catalog.activeIndexJob())
    #expect(job.id == result.job.id)
    #expect(job.status == .queued)
    let expectedScope = try IndexScope.folders([tripFolder.id])
    #expect(job.scope == expectedScope)
}

private func assertSubtreeScopeRejectsActiveJobWithoutChanges(
    _ catalog: any CatalogStore & CatalogWriter
) throws {
    let root = try makeRoot(catalog)
    _ = try ChooseIndexScope(store: catalog, writer: catalog).execute(.everything)
    let before = try catalog.folders()
    let beforeJob = try catalog.activeIndexJob()
    #expect(throws: CatalogError.indexJobAlreadyActive) {
        _ = try catalog.registerSubtreeFoldersAndQueueScope(
            volumeID: root.volumeID,
            rootID: root.id,
            newFolders: [
                NewFolderPath(
                    path: try RelativePath("Library/New/Sub"),
                    parentPath: try RelativePath("Library/New")
                ),
            ],
            selectedPaths: [try RelativePath("Library/New/Sub")]
        )
    }
    #expect(try catalog.folders() == before)
    #expect(try catalog.activeIndexJob() == beforeJob)
}

private func assertSubtreeScopeRollsBackMidWriteFailure(
    _ catalog: any CatalogStore & CatalogWriter
) throws {
    let root = try makeRoot(catalog)
    let before = try catalog.folders()
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try catalog.registerSubtreeFoldersAndQueueScope(
            volumeID: root.volumeID,
            rootID: root.id,
            newFolders: [
                NewFolderPath(
                    path: try RelativePath("Library/Good"),
                    parentPath: try RelativePath("Library")
                ),
                NewFolderPath(
                    path: try RelativePath("Library/Missing/Child"),
                    parentPath: try RelativePath("Library/Missing")
                ),
            ],
            selectedPaths: [try RelativePath("Library/Good")]
        )
    }
    #expect(try catalog.folders() == before)
    #expect(try catalog.activeIndexJob() == nil)
    let after = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/After"),
        indexState: .notIndexed
    )
    #expect(after.id == root.id + 1)

    #expect(throws: CatalogError.invalidStoredData) {
        _ = try catalog.registerSubtreeFoldersAndQueueScope(
            volumeID: root.volumeID,
            rootID: root.id,
            newFolders: [
                NewFolderPath(
                    path: try RelativePath("Library/Another"),
                    parentPath: try RelativePath("Library")
                ),
            ],
            selectedPaths: [try RelativePath("Library/NotThere")]
        )
    }
    #expect(try catalog.folders().map(\.path) == before.map(\.path) + [try RelativePath("Library/After")])
    #expect(try catalog.activeIndexJob() == nil)
}

@Test func fakeCatalogSatisfiesSubtreeScopeContract() throws {
    let catalog = FakeCatalog()
    try assertSubtreeScopeContract(catalog)
    try assertSubtreeScopeRejectsActiveJobWithoutChanges(FakeCatalog())
    try assertSubtreeScopeRollsBackMidWriteFailure(FakeCatalog())
}

@Test func grdbCatalogSatisfiesSubtreeScopeContract() throws {
    try assertSubtreeScopeContract(try CatalogDatabase(path: ":memory:"))
    try assertSubtreeScopeRejectsActiveJobWithoutChanges(try CatalogDatabase(path: ":memory:"))
    try assertSubtreeScopeRollsBackMidWriteFailure(try CatalogDatabase(path: ":memory:"))
}
