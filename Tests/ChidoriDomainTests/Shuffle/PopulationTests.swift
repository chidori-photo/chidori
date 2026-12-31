// Covers which photos a view shows in features/browsing/shuffle.feature.
import Testing
import ChidoriDomain

private func folder(_ id: Int64, _ path: String) throws -> Folder {
    try Folder(
        id: id, volumeID: 1, parentID: id == 1 ? nil : 1, path: RelativePath(path),
        indexState: .indexed, lastCheckedAt: 5
    )
}

private func item(in folderID: Int64, _ path: String, volumeID: Int64 = 1) throws -> MediaItem {
    try MediaItem(
        id: 1, volumeID: volumeID, folderID: folderID, kind: .unsupported, path: try RelativePath(path),
        metadata: .unsupported, fileSize: 1, modifiedAt: 1,
        dateAdded: 1, contentFingerprint: nil)
}

@Test(arguments: [false, true])
func aPopulationOnlyIncludesItemsOfItsFolders(includesSubfolders: Bool) throws {
    let trip = try folder(2, "Library/Trip")
    let population = Population(folderID: 2, includesSubfolders: includesSubfolders)

    #expect(population.includes(try item(in: 2, "Library/Trip/a.jpg"), in: .folder(trip)))
    // The folder got a new spelling after it was opened.
    #expect(population.includes(try item(in: 2, "Library/TRIP/a.jpg"), in: .folder(trip)))
    #expect(population.includes(try item(in: 3, "Library/Trip/Day/a.jpg"), in: .folder(trip))
        == includesSubfolders)
    #expect(population.includes(try item(in: 4, "Library/TRIP/Day/Late/a.jpg"), in: .folder(trip))
        == includesSubfolders)

    #expect(!population.includes(try item(in: 1, "Library/a.jpg"), in: .folder(trip)))
    #expect(!population.includes(try item(in: 5, "Library/Trip 2/a.jpg"), in: .folder(trip)))
    #expect(!population.includes(try item(in: 2, "Library/Trip/a.jpg", volumeID: 2), in: .folder(trip)))
    #expect(!population.includes(
        try item(in: 1, "Library/Trip/a.jpg"), in: .folder(try folder(1, "Library"))))
}

@Test func aPopulationSpansFoldersWithSubfoldersOrACollection() {
    #expect(Population(folderID: 2, includesSubfolders: true).spansFolders)
    #expect(!Population(folderID: 2, includesSubfolders: false).spansFolders)
    #expect(Population.collection(7).spansFolders)
}
