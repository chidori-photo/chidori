// Covers renamed folders in features/indexing/missing-files-and-folders.feature: what checks and opened folders do
// with a folder that got another name outside chidori (#643). How two folders are compared is in
// `RenamedFolderTests`.
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

private let travel = "Library/Travel"
private let trip = "Library/Travel/Trip"
private let rome = "Library/Travel/Rome"
/// What is in "Library/Travel/Trip". The first, second and third have something from the user: the label red, four
/// stars and the keyword Evening.
private let tripPhotos: [(path: String, content: Character)] = [
    ("/a.jpg", "a"), ("/Day/b.jpg", "b"), ("/Day/Night/c.jpg", "c"), ("/d.jpg", "d"),
]

/// A library with the folder "Library/Travel/Trip", which is green and has photos with something from the user.
/// Everything in it was indexed and read for a fingerprint.
private struct TravelLibrary {
    let library: MoveLibrary
    /// The files that were read for a fingerprint.
    let hashed = ReadLog()
    /// The photos whose details were read.
    let detailed = ReadLog()
    /// The items when everything was indexed, and "Library/Travel/Trip".
    let items: [MediaItem]
    let tripFolder: Folder

    var nas: FakeNAS { library.nas }
    var catalog: CatalogDatabase { library.catalog.database }

    /// - Parameter prepare: Adds more to the NAS before it is indexed.
    init(prepare: (FakeNAS) -> Void = { _ in }) async throws {
        library = try MoveLibrary(reader: NASReader(maxReads: 1))
        library.nas.addFolders(travel, trip, trip + "/Day", trip + "/Day/Night")
        for photo in tripPhotos { library.nas.addPhoto(trip + photo.path, photo.content) }
        prepare(library.nas)
        library.nas.tellFolderTimes(by: library.clock)
        try await library.indexEverything()
        try await library.rescanAll()
        let database = library.catalog.database
        try library.label(trip + "/a.jpg")
        _ = try database.setMediaItemRatings([library.item(trip + "/Day/b.jpg")], rating: .stars(.four))
        try library.give("Evening", to: library.item(trip + "/Day/Night/c.jpg"))
        _ = try database.setFolderColorLabel(folderID: library.folder(trip).id, label: .green)
        library.clock.advance(by: 3_600_000)
        items = try library.allItems()
        tripFolder = try library.folder(trip)
        recordReads()
    }

    /// - Parameter action: Runs before each read of a fingerprint, which fails if it throws.
    func recordReads(_ action: @escaping @Sendable (String) throws -> Void = { _ in }) {
        nas.setBeforeMetadata { [detailed] in detailed.add($0) }
        nas.setBeforeHash { [hashed] path in
            try action(path)
            hashed.add(path)
        }
    }

    /// As when the user opens it.
    @discardableResult
    func open(_ path: String) async throws -> RescanReport {
        try await library.rescan(path, policy: .folderOpen)
    }

    /// What a check does first if it only reads photos.
    func lookAgain() async throws { try await library.indexer.fingerprintWhatIsLeft() }

    func check(_ path: String) async throws -> FolderCheckReport? {
        var rescan = ScheduledRescan(ofFolders: [try library.folder(path).id])
        try await library.indexer.rescanScheduledFolders(&rescan)
        return rescan.folderReport
    }

    /// Everything in "Library/Travel/Trip" is as it was, but for its name.
    func expectOnlyAnotherName(_ name: String = rome, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let folders = try catalog.folders()
        let renamed = try #require(
            folders.first { $0.path.displayPath == name }, sourceLocation: sourceLocation)
        #expect(renamed.id == tripFolder.id && renamed.colorLabel == .green, sourceLocation: sourceLocation)
        #expect(!folders.contains { $0.path.displayPath.hasPrefix(trip) }, sourceLocation: sourceLocation)
        try expectNothingMissing(name, sourceLocation: sourceLocation)
        #expect(detailed.paths == [], sourceLocation: sourceLocation)
    }

    /// Each item is where it was, if "Library/Travel/Trip" is called this by now.
    func expectNothingMissing(_ name: String = trip, sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(try !catalog.folders().contains(where: \.isMissing), sourceLocation: sourceLocation)
        let found = Dictionary(uniqueKeysWithValues: try library.allItems().map { ($0.id, $0) })
        #expect(found.count == items.count, sourceLocation: sourceLocation)
        for item in items {
            let (now, path) = (found[item.id], item.path.displayPath)
            #expect(now?.path.displayPath == (path.hasPrefix(trip + "/") ? name + path.dropFirst(trip.count) : path),
                    sourceLocation: sourceLocation)
            #expect(now?.isMissing == false, sourceLocation: sourceLocation)
            #expect(now?.colorLabel == item.colorLabel && now?.rating == item.rating
                && now?.dateAdded == item.dateAdded, sourceLocation: sourceLocation)
        }
        #expect(try library.names(name + "/Day/Night/c.jpg") == [["Evening"]], sourceLocation: sourceLocation)
    }
}

private enum Finder: CaseIterable {
    case checkOfAll, checkOfTheFolder, openingTheOneAbove, openingIt, openingOneInside
}

/// It keeps everything, and nothing in it is missing for a moment.
@Test(arguments: Finder.allCases)
private func aRenamedFolderKeepsItsLabelAndPhotos(finder: Finder) async throws {
    let travels = try await TravelLibrary()
    travels.nas.move(trip, to: rome)
    switch finder {
    case .checkOfAll: try await travels.library.rescanAll()
    case .checkOfTheFolder: _ = try await travels.check(trip)
    case .openingTheOneAbove: try await travels.open(travel)
    case .openingIt: try await travels.open(trip)
    case .openingOneInside: try await travels.open(trip + "/Day/Night")
    }
    if finder != .checkOfAll, finder != .checkOfTheFolder {
        // Opening a folder compares nothing, because that can take minutes.
        try travels.expectNothingMissing()
        #expect(travels.hashed.paths == [])
        try await travels.lookAgain()
    }
    try travels.expectOnlyAnotherName()
    // Only those with something from the user.
    #expect(travels.hashed.paths.sorted() == ["/Day/Night/c.jpg", "/Day/b.jpg", "/a.jpg"].map { rome + $0 })
}

/// Only from their place does anyone know which is which.
@Test func copiesInARenamedFolderKeepTheirOwnLabels() async throws {
    let travels = try await TravelLibrary { $0.addPhoto(trip + "/copy of a.jpg", "a") }
    try travels.library.label(trip + "/copy of a.jpg", .green)
    travels.nas.move(trip, to: rome)
    try await travels.library.rescanAll()
    #expect(try travels.library.item(rome + "/a.jpg").colorLabel == .red)
    #expect(try travels.library.item(rome + "/copy of a.jpg").colorLabel == .green)
    #expect(try travels.library.missingPaths() == [])
}

/// A check of everything can take hours. However many I rename in the same place meanwhile, each gets its name in it.
@Test func everyFolderThatIRenameDuringOneCheckGetsItsName() async throws {
    let travels = try await TravelLibrary()
    var rescan = ScheduledRescan()
    var name = trip
    for newName in ["/Rome", "/Oslo", "/Bern", "/Lima", "/Kyiv"].map({ travel + $0 }) {
        travels.nas.move(name, to: newName)
        try await travels.open(travel)
        // The same check goes on.
        try await travels.library.indexer.rescanScheduledFolders(&rescan)
        try travels.expectOnlyAnotherName(newName)
        name = newName
    }
}
