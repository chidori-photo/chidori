// Covers the name that a folder got outside chidori (#643).
import Testing
import ChidoriDomain

private func folder(_ path: String = "Library/Trip", parentID: Int64? = 1) throws -> Folder {
    try Folder(
        id: parentID == nil ? 1 : 2, volumeID: 1, parentID: parentID, path: RelativePath(path), indexState: .indexed,
        colorLabel: .red, lastCheckedAt: 7, listedModifiedAt: 5, otherName: "TRIP", isChosen: true, subfoldersKnown: true)
}

@Test func aFolderTakesItsNewName() throws {
    var trip = try folder()
    #expect(trip.otherName != nil)
    try trip.takeNewName(RelativePath("Library/Rome"))
    #expect(try trip == Folder(
        id: 2, volumeID: 1, parentID: 1, path: RelativePath("Library/Rome"), indexState: .indexed,
        colorLabel: .red, lastCheckedAt: 7, isChosen: true, subfoldersKnown: true))
}

@Test(arguments: [
    "Library/Trip", "Library/TRIP", "Rome", "Library/Trip/Rome", "Library/Other/Trip", "Other/Rome", "LIBRARY/Rome",
])
func aNewNameIsAnotherOneInTheSameFolder(path: String) throws {
    var trip = try folder()
    let before = trip
    #expect(throws: CatalogError.invalidFolder) { try trip.takeNewName(RelativePath(path)) }
    #expect(trip == before)
}

@Test func theRootFolderTakesNoNewName() throws {
    var root = try folder("Library", parentID: nil)
    #expect(throws: CatalogError.invalidFolder) { try root.takeNewName(RelativePath("Photos")) }
}
