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
    let pauses = CheckPauses()
    let events = CheckEvents()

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

    /// The same after quitting and opening chidori.
    private init(reopening old: TravelLibrary) throws {
        library = try old.library.reopened(reader: NASReader(maxReads: 1))
        (items, tripFolder) = (old.items, old.tripFolder)
        recordReads()
    }

    func reopened() throws -> TravelLibrary { try TravelLibrary(reopening: self) }

    /// What starts and continues the checks of this library.
    func makeChecks() -> ChangeChecks {
        ChangeChecks(
            store: catalog, indexer: library.indexer, clock: library.clock,
            pauseBeforeContinuing: { [pauses] in try await pauses.pause() },
            report: { [events] in await events.receive($0) })
    }

    /// Whether the next look at what is left has something to do. All photos have a fingerprint.
    func looksAgainSoon() async throws -> Bool {
        try await library.indexer.hasLeftToFingerprint(after: nil)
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

    /// The long way: the old folder is missing with everything that the user gave it, and the new one has nothing.
    func expectOldNameMissing(
        isIndexed: Bool = false, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let old = try library.folder(trip)
        #expect(old.id == tripFolder.id && old.isMissing && old.colorLabel == .green, sourceLocation: sourceLocation)
        let folders = try catalog.folders()
        #expect(folders.first { $0.path.displayPath == rome }?.indexState == (isIndexed ? .indexed : .notIndexed),
                sourceLocation: sourceLocation)
        for item in items where item.path.displayPath.hasPrefix(trip + "/") {
            let now = try library.item(item.path.displayPath)
            #expect(now.id == item.id && now.isMissing, sourceLocation: sourceLocation)
            #expect(now.colorLabel == item.colorLabel && now.rating == item.rating, sourceLocation: sourceLocation)
        }
        for item in try library.allItems() where item.path.displayPath.hasPrefix(rome + "/") {
            #expect(!item.isAnnotated, sourceLocation: sourceLocation)
        }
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

/// Another folder with the same names, sizes and times, but with other photos.
private extension FakeNAS {
    func addOtherTrip(_ path: String, _ contents: String = "1234") {
        addFolders(path, path + "/Day", path + "/Day/Night")
        for (photo, content) in zip(tripPhotos, contents) {
            addPhoto(path + photo.path, photo.content)
            guard let file = seenFile(path + photo.path) else { continue }
            addFile(path + photo.path, size: file.size, modified: file.modifiedAt, content: content)
        }
    }
}

@Test func anotherFolderWithTheSameNamesGetsNoLabels() async throws {
    let travels = try await TravelLibrary()
    travels.nas.remove(trip)
    travels.nas.addOtherTrip(rome)
    try await travels.library.rescanAll()
    try travels.expectOldNameMissing()
}

/// The user has to hear of it, also if the folder that they chose is inside the renamed one.
@Test(arguments: [travel, trip, trip + "/Day"])
func aCheckOfFoldersSaysThatOneWasRenamed(chosen: String) async throws {
    let travels = try await TravelLibrary()
    travels.nas.move(trip, to: rome)
    let report = try #require(try await travels.check(chosen))
    #expect(report.renamedFolderCount == 1)
    #expect(report.missingFolderCount == 0 && report.missingFolders == [] && report.newFolderCount == 0)
    #expect(report.unreadableFolderIDs == [] && !report.mayHaveMovedAway)
}

/// The catalog from before is opened again, for example because the newer one was damaged.
@Test func aRenameIsRecognizedAfterRestoringAnOlderCatalog() async throws {
    let travels = try await TravelLibrary()
    let backup = try travels.reopened()
    travels.nas.move(trip, to: rome)
    try await travels.library.rescanAll()
    try travels.expectOnlyAnotherName()
    try await backup.library.rescanAll()
    try backup.expectOnlyAnotherName()
}

// MARK: - No new names

/// Nothing is gone then.
@Test func twoFoldersThatSwapNamesKeepTheLabelsOnTheirPhotos() async throws {
    let travels = try await TravelLibrary { nas in
        nas.addFolders(travel + "/Sea")
        nas.addPhoto(travel + "/Sea/s.jpg", "5")
    }
    let (nas, library) = (travels.nas, travels.library)
    nas.move(trip, to: "Library/Away")
    nas.move(travel + "/Sea", to: trip)
    nas.move("Library/Away", to: travel + "/Sea")
    try await library.rescanAll()
    #expect(try library.folder(trip).colorLabel == .green)
    for path in try library.allItems().filter({ $0.isAnnotated && !$0.isMissing }).map(\.path.displayPath) {
        #expect("abc".contains(try #require(nas.content(path))))
    }
    #expect(try library.item(travel + "/Sea/a.jpg").colorLabel == .red)
}

/// It is the same folder anyway.
@Test func aNewSpellingIsNotARename() async throws {
    let travels = try await TravelLibrary()
    travels.nas.move(trip, to: travel + "/TRIP")
    try await travels.library.rescanAll()
    try travels.expectNothingMissing(travel + "/TRIP")
    #expect(travels.hashed.paths == [])
}

/// The new name belongs to a folder that is missing, so that one is back.
@Test func aNameThatIsTakenIsNoNewName() async throws {
    let travels = try await TravelLibrary { nas in
        nas.addFolders(rome)
        nas.addPhoto(rome + "/r.jpg", "7")
    }
    let id = try travels.library.folder(rome).id
    travels.nas.remove(rome)
    try await travels.library.rescanAll()
    travels.nas.move(trip, to: rome)
    try await travels.library.rescanAll()
    #expect(try travels.library.folder(rome).id == id)
    #expect(try travels.library.folder(trip).isMissing)
}

// MARK: - Waiting

@Test func openingARenamedFolderAgainChangesNothing() async throws {
    let travels = try await TravelLibrary()
    travels.nas.move(trip, to: rome)
    for path in [travel, trip, trip + "/Day", travel, trip] {
        let report = try await travels.open(path)
        #expect(report.waitsForNewName && !report.itemsChanged && !report.subfoldersChanged)
        try travels.expectNothingMissing()
    }
    #expect(try await travels.looksAgainSoon())
    try await travels.lookAgain()
    try travels.expectOnlyAnotherName()
    #expect(try await !travels.looksAgainSoon())
    #expect(travels.library.waitingFolders.load() == [:])
    #expect(try await !travels.open(rome).waitsForNewName)
}

/// Nobody waits if there is no new name that it could have.
@Test(arguments: [travel, trip])
func aDeletedFolderIsMissingAtOnce(opened: String) async throws {
    let travels = try await TravelLibrary()
    travels.nas.remove(trip)
    let report = try await travels.open(opened)
    #expect(!report.waitsForNewName && (report.isFolderMissing || report.missingSubfolderCount == 1))
    #expect(try travels.library.folder(trip).isMissing)
    #expect(try await !travels.looksAgainSoon())
}

private enum OldAnswer: CaseIterable {
    /// The one above is listed as it was before, and only the folder itself is gone.
    case oldListing
    /// Looking the folder up still finds it.
    case oldLookup
}

/// The Mac repeats old answers for half a minute. None of them decides anything.
@Test(arguments: OldAnswer.allCases, [RescanPolicy.folderOpen, .scheduled])
private func aRenamedFolderWaitsUntilTheAnswersFit(answer: OldAnswer, policy: RescanPolicy) async throws {
    let travels = try await TravelLibrary()
    let (nas, library) = (travels.nas, travels.library)
    switch answer {
    case .oldListing: nas.cacheFolders(true)
    case .oldLookup: try nas.cacheLookup(of: trip)
    }
    nas.move(trip, to: rome)
    let report = try await library.rescan(answer == .oldLookup ? travel : trip, policy: policy)
    #expect(report.waitsForNewName)
    try travels.expectNothingMissing()
    #expect(try await travels.looksAgainSoon())
    library.clock.advance(by: 60_000)
    try await travels.lookAgain()
    try travels.expectOnlyAnotherName()
}

/// Otherwise the report would say that nothing has changed in it.
@Test func aCheckSaysThatItCouldNotReadAFolderThatWaits() async throws {
    let travels = try await TravelLibrary()
    travels.nas.cacheFolders(true)
    travels.nas.move(trip, to: rome)
    let report = try #require(try await travels.check(trip))
    // With those inside, which are gone too.
    #expect(report.unreadableFolderIDs.first == travels.tripFolder.id && report.unreadableFolderIDs.count == 3)
    #expect(report.missingFolders == [])
    try travels.expectNothingMissing()
}

private enum ReasonToWait: CaseIterable {
    /// The one above the renamed folder is listed as it was before.
    case oldListing
    /// That one waits itself, because nobody knows yet whether another folder in it is gone.
    case anotherFolder
}

/// A renamed folder that couldn't be read before stays like that as long as it waits. That says nothing about now.
@Test(arguments: [true, false], ReasonToWait.allCases)
private func aChosenFolderInsideARenamedOneWaitsWithIt(wasRead: Bool, reason: ReasonToWait) async throws {
    let sea = travel + "/Sea"
    let travels = try await TravelLibrary { nas in
        nas.addFolders(sea)
        nas.addPhoto(sea + "/s.jpg", "5")
    }
    let (nas, library) = (travels.nas, travels.library)
    if !wasRead { _ = try travels.catalog.markFolderStale(folderID: travels.tripFolder.id) }
    switch reason {
    case .oldListing: nas.cacheFolders(true)
    case .anotherFolder:
        try nas.cacheLookup(of: sea)
        nas.move(sea, to: travel + "/Lake")
    }
    nas.move(trip, to: rome)
    _ = try await travels.check(trip + "/Day")
    try travels.expectNothingMissing()
    // With a day of its own, it could go missing while the other one still waits.
    #expect(try library.waitingFolders.load()[library.folder(trip + "/Day").id] == nil)
    library.clock.advance(by: 60_000)
    try await travels.lookAgain()
    #expect(try library.folder(rome).id == travels.tripFolder.id)
    #expect(try library.missingPaths() == [])
}

/// A labeled photo may have been moved into the folder that couldn't be read. Opening that one only shows that it may
/// have another name, so nobody knows yet what is in it.
@Test func openingAFolderThatWaitsSaysNothingAboutThePhotosInIt() async throws {
    let (old, copies) = ("Library/Other/p.jpg", "Library/Copies")
    let travels = try await TravelLibrary { nas in
        nas.addPhoto(old, "7")
        nas.addFolders(copies)
    }
    let (nas, library) = (travels.nas, travels.library)
    try library.label(old)
    nas.failListing(of: trip, .permissionDenied)
    _ = try await travels.check(trip)
    nas.move(old, to: trip + "/p.jpg")
    nas.addPhoto(copies + "/p.jpg", "7")
    _ = try await travels.check("Library/Other")
    _ = try await travels.check(copies)
    #expect(try library.item(copies + "/p.jpg").colorLabel == nil)

    nas.failListing(of: trip, nil)
    nas.failListing(of: rome, .permissionDenied)
    nas.move(trip, to: rome)
    #expect(try await travels.open(trip).waitsForNewName)
    _ = try await travels.check(copies)
    #expect(try library.item(copies + "/p.jpg").colorLabel == nil)
    #expect(try library.item(old).colorLabel == .red)
}

/// The NAS goes away while the folder above is listed again.
@Test func aFolderWaitsOnAfterAnOutage() async throws {
    let travels = try await TravelLibrary()
    travels.nas.move(trip, to: rome)
    try await travels.open(trip)
    travels.nas.failListing(of: travel, .unavailable)
    await #expect(throws: IndexingError.self) { try await travels.lookAgain() }
    #expect(try await travels.looksAgainSoon())
    travels.nas.failListing(of: travel, nil)
    try await travels.lookAgain()
    try travels.expectOnlyAnotherName()
}

/// The folder above is tried once more. If it still can't be read, nobody waits for it: what is gone goes missing as
/// without any of this.
@Test(arguments: [1, 2], [true, false])
func theFolderAboveIsReadOnceMoreForANewName(failures: Int, isOpened: Bool) async throws {
    let travels = try await TravelLibrary()
    let (nas, count) = (travels.nas, Counter())
    nas.move(trip, to: rome)
    nas.failListing(of: travel, .timedOut)
    if isOpened {
        #expect(try await travels.open(trip).waitsForNewName)
        try travels.expectNothingMissing()
    }
    nas.setAfterListing { if $0 == travel, count.increment() == failures { nas.failListing(of: travel, nil) } }
    if isOpened {
        try await travels.lookAgain()
    } else {
        _ = try await travels.library.rescan(trip, policy: .scheduled)
    }
    if failures == 1 {
        try travels.expectOnlyAnotherName()
    } else {
        #expect(try travels.library.folder(trip).isMissing)
        #expect(travels.library.waitingFolders.load() == [:])
    }
}

/// "2019" was never indexed itself, only the folder in it. So no check lists it, and only the one above says what
/// became of it.
@Test(arguments: [RescanPolicy.folderOpen, .scheduled])
func aFolderInsideOneThatIsNotIndexedKeepsItsLabels(policy: RescanPolicy) async throws {
    let travels = try await TravelLibrary { nas in
        nas.addFolders("Library/Years", "Library/Years/2019", "Library/Years/2019/Ski")
        nas.addPhoto("Library/Years/2019/Ski/s.jpg", "5")
    }
    let (nas, library) = (travels.nas, travels.library)
    try library.label("Library/Years/2019/Ski/s.jpg")
    try travels.catalog.write { db in
        try db.execute(sql: """
            UPDATE folders SET index_state = 'notIndexed', last_checked_at = NULL, listed_modified_at = NULL
            WHERE display_path = 'Library/Years/2019'
            """)
    }
    nas.move("Library/Years/2019", to: "Library/Years/2019 Alps")
    _ = try await library.rescan("Library/Years/2019/Ski", policy: policy)
    if policy == .folderOpen {
        #expect(try library.missingPaths() == [])
        try await travels.lookAgain()
    }
    #expect(try library.item("Library/Years/2019 Alps/Ski/s.jpg").colorLabel == .red)
    #expect(try library.missingPaths() == [])
}

private enum EndOfWaiting: CaseIterable {
    case check, opening, clockSetBack, quitting
}

/// The long way saves each step, so it gets done however often something comes in between.
@Test(arguments: EndOfWaiting.allCases, [travel, trip])
private func aRenamedFolderDoesNotWaitForever(end: EndOfWaiting, opened: String) async throws {
    var travels = try await TravelLibrary()
    travels.nas.move(trip, to: rome)
    try await travels.open(opened)
    if end == .quitting { travels = try travels.reopened() }
    let day = CatalogIndexer.longestWaitForNewName
    travels.library.clock.advance(by: end == .clockSetBack ? -1 : day - 1)
    if end != .clockSetBack {
        // A second opening doesn't begin the day anew.
        #expect(try await travels.open(opened).waitsForNewName)
        travels.library.clock.advance(by: 1)
    }
    switch end {
    case .check, .quitting: try await travels.library.rescanAll()
    case .opening, .clockSetBack:
        #expect(try await !travels.open(opened).waitsForNewName)
        // That one decides only about itself.
        try await travels.open(travel)
    }
    try travels.expectOldNameMissing()
    #expect(travels.library.waitingFolders.load() == [:])
    #expect(travels.hashed.paths == [])
}

/// The day is over for the folder above, so the next folder renamed in it begins one of its own.
@Test func theNextRenamedFolderGetsADayOfItsOwn() async throws {
    let travels = try await TravelLibrary { nas in
        nas.addFolders(travel + "/Sea")
        nas.addPhoto(travel + "/Sea/s.jpg", "5")
    }
    travels.nas.move(trip, to: rome)
    try await travels.open(travel)
    travels.library.clock.advance(by: CatalogIndexer.longestWaitForNewName)
    try await travels.open(travel)
    try travels.expectOldNameMissing()
    let id = try travels.library.folder(travel + "/Sea").id
    travels.nas.move(travel + "/Sea", to: travel + "/Lake")
    try await travels.open(travel)
    try await travels.lookAgain()
    #expect(try travels.library.folder(travel + "/Lake").id == id)
}

/// It is compared by the next check or opening, as if nothing had been remembered.
@Test func aRenamedFolderIsRecognizedAfterQuitting() async throws {
    let travels = try await TravelLibrary()
    travels.nas.move(trip, to: rome)
    try await travels.open(trip)
    let later = try travels.reopened()
    try later.expectNothingMissing()
    try await later.library.rescanAll()
    try later.expectOnlyAnotherName()
}

/// Even if chidori is quit before it reads what the check left, and the app's settings are lost. With a stored time, the
/// folder above would count as one in which everything is decided.
@Test func aFolderInWhichACheckLeftSomethingUndecidedIsListedAgain() async throws {
    let travels = try await TravelLibrary()
    let (nas, library) = (travels.nas, travels.library)
    #expect(try library.folder(travel).listedModifiedAt != nil)
    nas.move(trip, to: rome)
    library.clock.advance(by: 3_600_000)
    nas.failLookup(of: trip, .permissionDenied)
    var check = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&check)
    try travels.expectNothingMissing()
    #expect(try library.folder(travel).listedModifiedAt == nil)

    nas.failLookup(of: trip, nil)
    library.waitingFolders.save([:])
    let later = try travels.reopened()
    try await later.library.rescanAll()
    try later.expectOnlyAnotherName()
}

// MARK: - The end of waiting

/// "2019" was never indexed itself, so it waits under its own name, but only a listing of the folder above it ends
/// that. If its time stayed, it would go missing at once when it is renamed again a day later.
@Test func aFolderThatWasNeverIndexedGetsADayOfItsOwnEachTime() async throws {
    let travels = try await TravelLibrary { nas in
        nas.addFolders("Library/Years", "Library/Years/2019", "Library/Years/2019/Ski")
        nas.addPhoto("Library/Years/2019/Ski/s.jpg", "5")
    }
    let (nas, library) = (travels.nas, travels.library)
    try library.label("Library/Years/2019/Ski/s.jpg")
    try travels.catalog.write { db in
        try db.execute(sql: """
            UPDATE folders SET index_state = 'notIndexed', last_checked_at = NULL, listed_modified_at = NULL
            WHERE display_path = 'Library/Years/2019'
            """)
    }
    var name = "Library/Years/2019"
    for newName in ["Library/Years/2019 Alps", "Library/Years/2019 Dolomites"] {
        nas.cacheFolders(true)
        nas.move(name, to: newName)
        #expect(try await travels.open(name + "/Ski").waitsForNewName)
        #expect(try library.missingPaths() == [])
        nas.cacheFolders(false)
        library.clock.advance(by: 60_000)
        try await travels.lookAgain()
        #expect(try library.item(newName + "/Ski/s.jpg").colorLabel == .red)
        #expect(library.waitingFolders.load() == [:])
        library.clock.advance(by: CatalogIndexer.longestWaitForNewName)
        name = newName
    }
}

/// It waited because the folder above still showed it. Then that one decides.
@Test func aMissingFolderWaitsForNothing() async throws {
    let travels = try await TravelLibrary()
    let (nas, library) = (travels.nas, travels.library)
    nas.cacheFolders(true)
    nas.move(trip, to: rome)
    #expect(try await travels.open(trip).waitsForNewName)
    library.clock.advance(by: 60_000)
    nas.cacheFolders(false)
    nas.remove(rome)
    try await travels.open(travel)
    #expect(try library.folder(trip).isMissing)
    #expect(library.waitingFolders.load() == [:])
    #expect(try await !travels.looksAgainSoon())
}

/// Nothing in it has changed, so a check wouldn't list it for a week.
@Test func aFolderThatIsBackAfterQuittingWaitsForNothing() async throws {
    let travels = try await TravelLibrary()
    let nas = travels.nas
    nas.cacheFolders(true)
    nas.move(trip, to: rome)
    #expect(try await travels.open(trip).waitsForNewName)
    travels.library.clock.advance(by: 60_000)
    nas.cacheFolders(false)
    nas.move(rome, to: trip)
    let later = try travels.reopened()
    try await later.library.rescanAll()
    try later.expectNothingMissing()
    #expect(later.library.waitingFolders.load() == [:])
}

/// The tree saves nothing then, so it decides nothing either. The check after this one has to look again, and the day
/// goes on.
@Test func expandingAFolderDuringACheckDoesNotEndItsWait() async throws {
    let travels = try await TravelLibrary()
    let (nas, library) = (travels.nas, travels.library)
    nas.move(trip, to: rome)
    try await travels.open(travel)
    let times = library.waitingFolders.load()
    library.clock.advance(by: 60_000)
    let travelID = try travels.catalog.markFolderStale(folderID: library.folder(travel).id).id
    let count = Counter()
    // So that this check can't decide.
    nas.failLookup(of: trip, .permissionDenied)
    nas.setBeforeLookup { if $0 == trip, count.increment() == 1 { library.expandMeanwhile(travelID) } }
    try await travels.lookAgain()
    try travels.expectNothingMissing()
    #expect(try await travels.looksAgainSoon())
    #expect(times.count == 1 && library.waitingFolders.load() == times)
}

/// The tree adds the new name. So once the old one is missing, nobody has anything left to find out.
@Test(arguments: [true, false])
func expandingAFolderEndsItsWaitOnceAllIsDecided(isDecided: Bool) async throws {
    let travels = try await TravelLibrary()
    let (nas, library) = (travels.nas, travels.library)
    nas.move(trip, to: rome)
    try await travels.open(travel)
    if !isDecided { nas.failLookup(of: trip, .permissionDenied) }
    #expect(try await library.expand(travels.catalog.markFolderStale(folderID: library.folder(travel).id).id))
    #expect(try library.folder(trip).isMissing == isDecided)
    #expect(library.waitingFolders.load().isEmpty == isDecided)
    #expect(try await travels.looksAgainSoon() == !isDecided)
}

// MARK: - Interruptions

/// Each interruption costs everything that was read. So a check begins only a few times, and does the rest then.
/// Nothing is missing or added meanwhile, and the next check tries again.
@Test func aCheckThatIsInterruptedAgainAndAgainGoesOnWithTheRest() async throws {
    let travels = try await TravelLibrary()
    let (nas, library) = (travels.nas, travels.library)
    nas.move(trip, to: rome)
    nas.addFolders("Library/Other/New")
    travels.recordReads { if $0 == rome + "/Day/b.jpg" { throw CancellationError() } }
    var rescan = ScheduledRescan()
    var interruptions = 0
    while interruptions < 10 {
        do {
            try await library.indexer.rescanScheduledFolders(&rescan)
            break
        } catch is CancellationError {
            interruptions += 1
            try travels.expectNothingMissing()
            // As when the user opens a folder that has nothing to do with it.
            try await travels.open("Library/Other")
        }
    }
    #expect(interruptions == ScheduledRescan.mostComparisons)
    #expect(travels.hashed.takeAll() == Array(repeating: rome + "/a.jpg", count: interruptions))
    try travels.expectNothingMissing()
    #expect(try !travels.catalog.folders().contains { $0.path.displayPath == rome })
    #expect(rescan.checkedFolderIDs.contains(try library.folder("Library/Other").id))

    #expect(try await travels.looksAgainSoon())
    travels.recordReads()
    try await travels.lookAgain()
    try travels.expectOnlyAnotherName()
}

private enum Lister: CaseIterable {
    case opening, expanding, indexJob
}

/// Photos in the new folder were read. Then a listing shows the old one again and the new one not, and decides with
/// that. What was read belongs to a folder that isn't there anymore, so it says nothing about one that gets its name
/// later.
@Test(arguments: Lister.allCases)
private func whatWasReadIsForgottenOnceAListingDecides(lister: Lister) async throws {
    let travels = try await TravelLibrary()
    let (nas, library) = (travels.nas, travels.library)
    let count = Counter()
    travels.recordReads { _ in if count.increment() == 3 { throw CancellationError() } }
    nas.move(trip, to: rome)
    await #expect(throws: CancellationError.self) { try await library.rescanAll() }
    #expect(travels.hashed.takeAll().count == 2)

    nas.move(rome, to: trip)
    switch lister {
    case .opening: try await travels.open(travel)
    case .expanding:
        // Only a folder that may have changed is listed then.
        #expect(try await library.expand(travels.catalog.markFolderStale(folderID: library.folder(travel).id).id))
    case .indexJob:
        _ = try queueFolders(library.catalog, [library.folder(travel).id])
        _ = try await library.indexer.runNextJob()
    }
    #expect(library.waitingFolders.load() == [:])

    nas.remove(trip)
    // The third one wasn't read yet, and fits.
    nas.addOtherTrip(rome, "12c4")
    travels.recordReads()
    try await library.rescanAll()
    try travels.expectOldNameMissing()
}

/// The same if the new name is still there, and the folder above goes on waiting because of another one in it.
@Test func whatWasReadIsForgottenOnceTheOldFolderIsBack() async throws {
    let sea = travel + "/Sea", lake = travel + "/Lake"
    let travels = try await TravelLibrary { nas in
        nas.addFolders(sea)
        nas.addPhoto(sea + "/s.jpg", "5")
    }
    let (nas, library) = (travels.nas, travels.library)
    let count = Counter()
    travels.recordReads { _ in if count.increment() == 3 { throw CancellationError() } }
    nas.move(trip, to: rome)
    // That one is really another folder. Only the check finds out.
    nas.remove(sea)
    nas.addFolders(lake)
    nas.addPhoto(lake + "/l.jpg", "6")
    await #expect(throws: CancellationError.self) { try await library.rescanAll() }
    #expect(travels.hashed.takeAll().count == 2)

    nas.move(rome, to: trip)
    // The third one wasn't read yet, and fits.
    nas.addOtherTrip(rome, "12c4")
    #expect(try await travels.open(travel).waitsForNewName)
    nas.remove(trip)
    travels.recordReads()
    try await library.rescanAll()
    try travels.expectOldNameMissing()
    #expect(try library.folder(sea).isMissing)
}

private enum LateEnd: CaseIterable {
    /// Reading a labeled photo in the new folder.
    case photo
    /// Listing a folder inside it.
    case folder

    var place: String { self == .photo ? "/a.jpg" : "/Day" }
}

/// While a folder is compared, the user gives it its old name back and expands the one above it, that one or one in it.
/// Each shows that it is back. Then another folder gets the new name. Whatever was under way in the first one ends
/// only after that, and says nothing about the other one.
@Test(arguments: LateEnd.allCases, [travel, trip, trip + "/Day"])
private func whatEndsAfterAFolderWasExpandedIsForgotten(end: LateEnd, expanded: String) async throws {
    let travels = try await TravelLibrary()
    let (nas, library) = (travels.nas, travels.library)
    let expandedID = try travels.catalog.markFolderStale(folderID: library.folder(expanded).id).id
    let count = Counter()
    let takeItsPlace: @Sendable (String) -> Void = { path in
        guard path == rome + end.place, count.increment() == 1 else { return }
        nas.move(rome, to: trip)
        library.expandMeanwhile(expandedID)
        nas.remove(trip)
        switch end {
        case .photo: nas.addOtherTrip(rome, "1bcd")
        case .folder:
            nas.addOtherTrip(rome, "abcd")
            nas.addPhoto(rome + "/Day/another.jpg", "9")
        }
    }
    if end == .photo { nas.setAfterReading(takeItsPlace) } else { nas.setAfterListing(takeItsPlace) }
    nas.move(trip, to: rome)
    // This may list the folder above once more and decide with that. Without it, the next look does.
    try await library.rescanAll()
    #expect(count.value >= 1)
    nas.setAfterReading(nil)
    nas.setAfterListing(nil)
    try await travels.lookAgain()
    try travels.expectOldNameMissing()
    // Nothing more was read in the first one, and the first photo of the other one already tells them apart.
    if end == .photo { #expect(travels.hashed.paths == [rome + "/a.jpg", rome + "/a.jpg"]) }
}

/// While a folder is compared, the user opens the old one, which is back. Then another folder gets the new name.
@Test(arguments: [trip, trip + "/Day"])
func whatWasReadIsForgottenIfTheOldFolderIsOpenedMeanwhile(opened: String) async throws {
    let travels = try await TravelLibrary()
    let (nas, library) = (travels.nas, travels.library)
    let (gate, isReading) = (TestGate(), TestFlag())
    travels.recordReads { if $0 == rome + "/Day/b.jpg" { isReading.set(); gate.wait() } }
    nas.move(trip, to: rome)
    let check = Task { try await library.rescanAll() }
    await isReading.wait()
    nas.move(rome, to: trip)
    let before = await library.indexer.currentRun
    let opening = Task { try await travels.open(opened) }
    while await library.indexer.currentRun == before { await Task.yield() }
    gate.open()
    await #expect(throws: CancellationError.self) { try await check.value }
    #expect(try await !opening.value.waitsForNewName)

    nas.remove(trip)
    nas.addOtherTrip(rome, "1bcd")
    travels.recordReads()
    try await travels.open(travel)
    try await travels.lookAgain()
    try travels.expectOldNameMissing()
}

/// The same if the check had been interrupted before that.
@Test(arguments: [travel, trip, trip + "/Day"], [true, false])
func whatWasReadIsForgottenOnceTheOldFolderIsOpened(opened: String, isInTree: Bool) async throws {
    let travels = try await TravelLibrary()
    let (nas, library) = (travels.nas, travels.library)
    let count = Counter()
    travels.recordReads { _ in if count.increment() == 3 { throw CancellationError() } }
    nas.move(trip, to: rome)
    await #expect(throws: CancellationError.self) { try await library.rescanAll() }
    nas.move(rome, to: trip)
    if isInTree {
        #expect(try await library.expand(travels.catalog.markFolderStale(folderID: library.folder(opened).id).id))
    } else {
        #expect(try await !travels.open(opened).waitsForNewName)
    }
    nas.remove(trip)
    nas.addOtherTrip(rome, "1bcd")
    travels.recordReads()
    try await travels.open(travel)
    try await travels.lookAgain()
    try travels.expectOldNameMissing()
}

private enum LastLook: CaseIterable {
    case oldFolderIsBack
    /// The new one is there too, as a copy.
    case bothAreThere
}

/// The last look sees that the old folder is back, so nothing gets a name. What was read in the new one says nothing
/// about another folder that gets that name later.
@Test(arguments: LastLook.allCases)
private func whatWasReadIsForgottenOnceTheLastLookRefuses(seen: LastLook) async throws {
    let travels = try await TravelLibrary()
    let nas = travels.nas
    nas.move(trip, to: rome)
    try await travels.open(travel)
    let count = Counter()
    nas.setAfterReading { path in
        guard path == rome + "/Day/Night/c.jpg", count.increment() == 1 else { return }
        if seen == .bothAreThere { nas.addFolders(trip) } else { nas.move(rome, to: trip) }
    }
    try await travels.lookAgain()
    nas.setAfterReading(nil)
    #expect(count.value == 1)
    try travels.expectNothingMissing()

    nas.remove(trip)
    nas.remove(rome)
    nas.addOtherTrip(rome, "1bcd")
    try await travels.open(travel)
    try await travels.lookAgain()
    try travels.expectOldNameMissing()
}

private enum NoAnswer: CaseIterable { case oldOne, unreadable }

/// Only the folder above says what became of "2019", and it can't yet.
@Test(arguments: NoAnswer.allCases)
private func aFolderThatWasNeverIndexedWaitsUntilTheOneAboveTells(answer: NoAnswer) async throws {
    let years = "Library/Years"
    let travels = try await TravelLibrary { nas in
        nas.addFolders(years, years + "/2019", years + "/2019/Ski")
        nas.addPhoto(years + "/2019/Ski/s.jpg", "5")
    }
    let (nas, library) = (travels.nas, travels.library)
    try travels.catalog.write { db in
        try db.execute(sql: """
            UPDATE folders SET index_state = 'notIndexed', last_checked_at = NULL, listed_modified_at = NULL
            WHERE display_path = 'Library/Years/2019'
            """)
    }
    nas.cacheFolders(true)
    nas.move(years + "/2019", to: years + "/2019 Alps")
    #expect(try await travels.open(years + "/2019/Ski").waitsForNewName)
    if answer == .unreadable {
        nas.cacheFolders(false)
        nas.failListing(of: years, .timedOut)
    }
    try await travels.lookAgain()
    #expect(try library.missingPaths() == [])
    #expect(try await travels.looksAgainSoon())
    #expect(library.waitingFolders.load() != [:])

    library.clock.advance(by: CatalogIndexer.longestWaitForNewName)
    try await travels.lookAgain()
    #expect(try await !travels.looksAgainSoon())
}

/// The folder above waits for an index job, which the user then gives up.
@Test func aFolderWaitsOnAfterAJobThatNeverRan() async throws {
    let travels = try await TravelLibrary()
    let library = travels.library
    travels.nas.move(trip, to: rome)
    try await travels.open(travel)
    _ = try queueFolders(library.catalog, [library.folder(travel).id])
    try await travels.lookAgain()
    _ = try await library.indexer.abandonJob()
    #expect(try await travels.looksAgainSoon())
    try await travels.lookAgain()
    try travels.expectOnlyAnotherName()
}

/// The same if the job goes on waiting, for example because it is paused.
@Test func aFolderWaitsForAJobForADayAtMost() async throws {
    let travels = try await TravelLibrary()
    let library = travels.library
    travels.nas.move(trip, to: rome)
    try await travels.open(travel)
    _ = try queueFolders(library.catalog, [library.folder(travel).id])
    library.clock.advance(by: CatalogIndexer.longestWaitForNewName - 1)
    try await travels.lookAgain()
    #expect(library.waitingFolders.load() != [:])
    library.clock.advance(by: 1)
    try await travels.lookAgain()
    #expect(library.waitingFolders.load() == [:])
}

/// The same right before the folder gets its name. Nothing in it has a label, so the catalog asks for no photo, and
/// only the names, sizes and times of the first folder were compared.
@Test func nothingIsRenamedOnceTheFolderWasExpanded() async throws {
    let sea = travel + "/Sea", lake = travel + "/Lake"
    let travels = try await TravelLibrary { nas in
        nas.addFolders(sea)
        nas.addPhoto(sea + "/s.jpg", "5")
    }
    let (nas, library) = (travels.nas, travels.library)
    let seaID = try library.folder(sea).id
    _ = try travels.catalog.setFolderColorLabel(folderID: seaID, label: .blue)
    let travelID = try travels.catalog.markFolderStale(folderID: library.folder(travel).id).id
    let count = Counter()
    nas.setBeforeLookup { path in
        guard path == lake, count.increment() == 1 else { return }
        nas.move(lake, to: sea)
        library.expandMeanwhile(travelID)
        nas.remove(sea)
        nas.addFolders(lake)
        nas.addPhoto(lake + "/l.jpg", "6")
    }
    nas.move(sea, to: lake)
    try await library.rescanAll()
    #expect(count.value >= 1)
    nas.setBeforeLookup(nil)
    try await travels.lookAgain()
    try #expect(library.folder(sea).isMissing && library.folder(sea).colorLabel == .blue)
    #expect(try library.folder(lake).colorLabel == nil)
}

/// An index job for the folder above reads everything in the new one anyway.
@Test func anIndexJobDoesNotLookForNewNames() async throws {
    let travels = try await TravelLibrary()
    travels.nas.move(trip, to: rome)
    try await travels.open(travel)
    _ = try queueFolders(travels.library.catalog, [travels.library.folder(travel).id])
    _ = try await travels.library.indexer.runNextJob()
    try travels.expectOldNameMissing(isIndexed: true)
    #expect(await travels.library.indexer.foldersToCompare.isEmpty)
}

// MARK: - Next to other rules

/// A check of another folder finds the copy first, and then the labeled photo gone from its old place.
@Test(arguments: [true, false])
func aCopyElsewhereTakesNoLabelFromARenamedFolder(isCopyOpened: Bool) async throws {
    let travels = try await TravelLibrary()
    let library = travels.library
    let copy = "Library/Other/copy.jpg"
    travels.nas.addPhoto(copy, "a")
    travels.nas.move(trip, to: rome)
    if isCopyOpened {
        try await travels.open("Library/Other")
        try await travels.lookAgain()
    } else {
        _ = try await travels.check("Library/Other")
    }
    #expect(try library.item(copy).colorLabel == nil)
    #expect(try library.missingPaths() == [])
    try await library.rescanAll()
    #expect(try library.folder(rome).id == travels.tripFolder.id)
    #expect(try library.item(rome + "/a.jpg").colorLabel == .red)
    #expect(try library.item(copy).colorLabel == nil)
}

/// The folder above was listed only because of the names. So it is still its turn in the check, which has to read
/// labeled twins in it.
@Test func twinsAboveARenamedFolderAreStillReadInTheDailyCheck() async throws {
    let travels = try await TravelLibrary { nas in
        nas.addTwin(travel + "/one.jpg", "1")
        nas.addTwin(travel + "/two.jpg", "2")
    }
    let (nas, library) = (travels.nas, travels.library)
    try await library.labelAndRead(travel + "/one.jpg")
    nas.addTwin(travel + "/one.jpg", "2")
    nas.addTwin(travel + "/two.jpg", "1")
    nas.move(trip, to: rome)
    try await travels.open(travel)
    try await library.rescanAll()
    try #expect(library.item(travel + "/two.jpg").colorLabel == .red)
    try #expect(library.item(travel + "/one.jpg").colorLabel == nil)
    try #expect(library.folder(rome).id == travels.tripFolder.id)
}

// MARK: - The check that opening a folder starts

/// The window hears of the new names before anything else, and nobody waits until photos are read.
@Test func aCheckStartsAtOnceAndLooksOnlyAtTheNames() async throws {
    let travels = try await TravelLibrary()
    let checks = travels.makeChecks()
    travels.nas.move(trip, to: rome)
    try await travels.open(travel)
    let listings = travels.nas.listings.count
    await checks.compareRenamedFolders()
    try await waitUntil { travels.events.received.contains(.over(.gotThrough)) }
    try travels.expectOnlyAnotherName()
    let ids = try travels.catalog.foldersInside(folderID: travels.tripFolder.id).map(\.id) + [travels.tripFolder.id]
    #expect(travels.events.received.contains(.found(Set(ids))))
    #expect(travels.events.received.first == .started(isAutomatic: true))
    // No other folder, and none under its new name.
    #expect(travels.nas.listings[listings...] == [travel, rome, rome + "/Day", rome + "/Day/Night"])
}

/// A photo that can't be read isn't tried again every few minutes. Looking at names in between says nothing about
/// that.
@Test func lookingAtNamesForgetsNothingAboutUnreadPhotos() async throws {
    let travels = try await TravelLibrary()
    let (nas, library) = (travels.nas, travels.library)
    let checks = travels.makeChecks()
    nas.addPhoto("Library/Other/bad.jpg", "8")
    travels.recordReads { if $0.hasSuffix("bad.jpg") { throw ContentHashingError.permissionDenied } }
    while let check = await checks.dueCheck() { _ = await checks.run(check, isAutomatic: true) }
    nas.move(trip, to: rome)
    try await travels.open(travel)
    await checks.compareRenamedFolders()
    try await waitUntil { try library.folder(travel).id > 0 && checks.status == .idle }
    #expect(await checks.dueCheck() == nil)
}

/// It goes on by itself once the user has opened another folder.
@Test func aCheckOfNamesGoesOnAfterMakingWay() async throws {
    let travels = try await TravelLibrary()
    let checks = travels.makeChecks()
    travels.nas.move(trip, to: rome)
    try await travels.open(travel)
    let gate = TestGate()
    let isReading = TestFlag()
    travels.recordReads { if $0 == rome + "/Day/b.jpg" { isReading.set(); gate.wait() } }
    await checks.compareRenamedFolders()
    await isReading.wait()
    await checks.during(.openedFolder) {
        gate.open()
        travels.recordReads()
        _ = try? await travels.open("Library/Other")
    }
    try travels.expectNothingMissing()
    travels.pauses.endNext()
    try await waitUntil { travels.events.received.contains(.over(.gotThrough)) }
    try travels.expectOnlyAnotherName()
}
