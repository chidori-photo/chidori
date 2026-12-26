// Covers features/indexing/missing-files-and-folders.feature.
import Testing
import ChidoriDomain

private func folder(
    _ state: IndexState,
    lastCheckedAt: Int64? = nil,
    failure: FolderFailure? = nil,
    parentID: Int64? = 1
) throws -> Folder {
    try Folder(
        id: parentID == nil ? 1 : 2,
        volumeID: 1,
        parentID: parentID,
        path: try RelativePath("Library/Trip"),
        indexState: state,
        colorLabel: .red,
        lastCheckedAt: lastCheckedAt ?? (state == .indexed ? 5 : nil),
        failure: failure,
        otherName: "trip"
    )
}

@Test(arguments: [
    (.notIndexed, false, .notIndexed),
    (.stale, true, .stale),
    (.indexed, false, .stale),
    (.indexing, false, .notIndexed),
    (.indexing, true, .stale),
] as [(IndexState, Bool, IndexState)])
func missingFolderIsNeitherIndexedNorIndexing(
    state: IndexState,
    hasItems: Bool,
    expected: IndexState
) throws {
    var folder = try folder(state)
    try folder.markMissing(hasItems: hasItems)
    #expect(folder.isMissing)
    #expect(folder.indexState == expected)
    #expect(folder.colorLabel == .red)
    #expect(folder.otherName == nil)

    try folder.markFound(by: .other)
    #expect(!folder.isMissing)
    #expect(folder.indexState == expected)
}

@Test func missingFolderKeepsItsLastCheckAndFailure() throws {
    var checked = try folder(.indexing, lastCheckedAt: 5)
    try checked.markMissing(hasItems: false)
    #expect(checked.indexState == .stale)
    #expect(checked.lastCheckedAt == 5)

    var failed = try folder(.notIndexed, failure: .permissionDenied)
    try failed.markMissing(hasItems: false)
    #expect(failed.failure == .permissionDenied)
}

@Test func rootFolderCannotGoMissing() throws {
    var root = try folder(.indexed, parentID: nil)
    #expect(throws: CatalogError.invalidFolder) { try root.markMissing(hasItems: true) }
    #expect(!root.isMissing)
    #expect(root.indexState == .indexed)
}

@Test func contentsCanBePresentUnlessTheFolderIsMissing() throws {
    var folder = try folder(.indexed)
    #expect(throws: Never.self) { try folder.checkContentsCanBePresent() }
    try folder.markMissing(hasItems: true)
    #expect(throws: CatalogError.folderMissing(folder.id)) { try folder.checkContentsCanBePresent() }
    try folder.markFound(by: .other)
    #expect(throws: Never.self) { try folder.checkContentsCanBePresent() }
}
