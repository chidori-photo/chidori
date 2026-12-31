// Covers what a check does if it can't save the photos that it has read, in
// features/indexing/folder-rescan.feature.
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// The indexed folder `Trip` with five new photos of different sizes. A check reads one at a time and
/// saves two at once.
private struct NewPhotos {
    let library: MoveLibrary
    let folderID: Int64

    static let names = (1...5).map { "\($0).jpg" }
    static func size(_ number: Int) -> Int64 { 700 + Int64(number) }

    init() async throws {
        library = try MoveLibrary(batchSize: 2, reader: NASReader(maxReads: 1))
        library.nas.addFolders("Library/Trip")
        try await library.indexEverything()
        try await library.rescanAll()
        folderID = try library.folder("Library/Trip").id
        for (index, name) in Self.names.enumerated() {
            library.nas.addFile("Library/Trip/" + name, size: Self.size(index + 1))
        }
    }

    var writer: RecordingWriter { library.catalog.writer }

    var saved: [String] {
        get throws { try library.presentPaths("Library/Trip") }
    }

    /// How many photos each save since the first `count` ones was about, also if it failed.
    func saves(after count: Int) -> [Int] { Array(writer.batchSizes.dropFirst(count)) }
}

// MARK: - A check of chosen folders

@Test func aCheckKeepsWhatItReadIfSavingFailsOnce() async throws {
    let photos = try await NewPhotos()
    var rescan = ScheduledRescan(ofFolders: [photos.folderID])
    var before = photos.writer.batchSizes.count
    photos.writer.setMediaFailure(.macFull, times: 1)
    await #expect(throws: CatalogError.macFull) {
        try await photos.library.indexer.rescanScheduledFolders(&rescan)
    }
    #expect(try photos.saved == ["1.jpg", "2.jpg"])
    #expect(photos.saves(after: before) == [2, 2])
    #expect(rescan.newFileSizes == [NewPhotos.size(1), NewPhotos.size(2)])
    #expect(rescan.folderReport?.newCount == 2)
    #expect(!rescan.checkedFolderIDs.contains(photos.folderID))

    before = photos.writer.batchSizes.count
    try await photos.library.indexer.rescanScheduledFolders(&rescan)
    #expect(try photos.saved == NewPhotos.names)
    // Each photo is saved once.
    #expect(photos.saves(after: before) == [2, 1])
    #expect(rescan.newFileSizes == Set((1...5).map(NewPhotos.size)))
    #expect(rescan.folderReport?.newCount == 5)
}

/// It tries it once more, and then leaves it to the next check.
@Test func aCheckNotesNothingAboutPhotosThatItCouldNotSave() async throws {
    let photos = try await NewPhotos()
    var rescan = ScheduledRescan(ofFolders: [photos.folderID])
    let before = photos.writer.batchSizes.count
    photos.writer.setMediaFailure(.damaged)
    await #expect(throws: CatalogError.damaged) {
        try await photos.library.indexer.rescanScheduledFolders(&rescan)
    }
    #expect(try photos.saved.isEmpty)
    #expect(photos.saves(after: before) == [2, 2])
    #expect(rescan.newFileSizes.isEmpty)
    #expect(rescan.folderReport == FolderCheckReport(folderIDs: [photos.folderID], checkedFolderCount: 0))

    photos.writer.setMediaFailure(nil)
    try await photos.library.indexer.rescanScheduledFolders(&rescan)
    #expect(try photos.saved == NewPhotos.names)
    #expect(rescan.folderReport?.newCount == 5)
}

// MARK: - Opening the folder

@Test func openingAFolderKeepsWhatItReadIfSavingFailsOnce() async throws {
    let photos = try await NewPhotos()
    let indexer = photos.library.indexer
    photos.writer.setMediaFailure(.macFull, times: 1)
    await #expect(throws: CatalogError.macFull) {
        try await indexer.rescanFolder(photos.folderID, policy: .folderOpen)
    }
    #expect(try photos.saved == ["1.jpg", "2.jpg"])
    #expect(await indexer.openedFileSizes == [NewPhotos.size(1), NewPhotos.size(2)])

    let report = try await indexer.rescanFolder(photos.folderID, policy: .folderOpen)
    #expect(report.addedItemCount == 3)
    #expect(try photos.saved == NewPhotos.names)
    #expect(await indexer.openedFileSizes == Set((1...5).map(NewPhotos.size)))
}

@Test func openingAFolderNotesNothingAboutPhotosThatItCouldNotSave() async throws {
    let photos = try await NewPhotos()
    let indexer = photos.library.indexer
    photos.writer.setMediaFailure(.damaged)
    await #expect(throws: CatalogError.damaged) {
        try await indexer.rescanFolder(photos.folderID, policy: .folderOpen)
    }
    #expect(try photos.saved.isEmpty)
    #expect(await indexer.openedFileSizes.isEmpty)

    photos.writer.setMediaFailure(nil)
    #expect(try await indexer.rescanFolder(photos.folderID, policy: .folderOpen).addedItemCount == 5)
}

// MARK: - The check has ended for another reason

/// It goes on by itself once the NAS is back, and then finds out about the catalog.
@Test func anOutageIsStillNamedIfWhatWasReadCannotBeSaved() async throws {
    let photos = try await NewPhotos()
    let nas = photos.library.nas
    nas.setBeforeHash { [nas, writer = photos.writer] path in
        guard path == "Library/Trip/2.jpg" else { return }
        nas.setConnected(false)
        writer.setMediaFailure(.macFull)
    }
    var rescan = ScheduledRescan(ofFolders: [photos.folderID])
    let before = photos.writer.batchSizes.count
    await #expect(throws: IndexingError.volumeDisconnected(folderID: photos.folderID)) {
        try await photos.library.indexer.rescanScheduledFolders(&rescan)
    }
    #expect(photos.saves(after: before) == [1])
    #expect(try photos.saved.isEmpty)
    #expect(rescan.newFileSizes.isEmpty)

    nas.setBeforeHash(nil)
    nas.setConnected(true)
    photos.writer.setMediaFailure(nil)
    try await photos.library.indexer.rescanScheduledFolders(&rescan)
    #expect(try photos.saved == NewPhotos.names)
    #expect(rescan.folderReport?.newCount == 5)
}
