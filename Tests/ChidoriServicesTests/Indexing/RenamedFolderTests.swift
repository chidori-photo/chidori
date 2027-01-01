// Covers how chidori finds out that a folder that is gone only got another name outside chidori, and gives it that
// name (#643). Nothing calls this yet, so these tests call it themselves, as a check will once it has listed the
// folder above. Its feature file comes with that.
import GRDB
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

private let trip = "Library/Trip"
private let rome = "Library/Rome"
/// What is in "Library/Trip". The first, third and last have something from the user: the label red, four stars
/// and the keyword Evening. A letter stands for what is in the file, and the size and time follow from it. Only
/// those of hexadecimal numbers can be read for a fingerprint.
private let tripPhotos: [(path: String, content: Character)] = [
    ("/a.jpg", "a"), ("/plain.jpg", "d"), ("/Day/b.jpg", "b"), ("/Day/plain.jpg", "e"), ("/Day/Night/c.jpg", "c"),
]

private extension FakeNAS {
    /// Adds a folder like "Library/Trip".
    /// - Parameter contents: What is in the files instead. Their sizes and times stay the same.
    func addTrip(_ path: String, contents: [Character]? = nil) {
        addFolders(path, path + "/Day", path + "/Day/Night")
        for (index, photo) in tripPhotos.enumerated() {
            addPhoto(path + photo.path, photo.content)
            if let contents { replace(path + photo.path, with: contents[index]) }
        }
    }

    /// Puts another photo there, which only its content tells apart.
    func replace(_ path: String, with content: Character) {
        guard let file = seenFile(path) else { return }
        addFile(path, size: file.size, modified: file.modifiedAt, content: content)
    }
}

/// A library with the folder "Library/Trip", which a test renames or replaces on the NAS. Everything in it was
/// indexed and read for a fingerprint.
private struct TripLibrary {
    let library: MoveLibrary
    /// The files in new folders that were read for a fingerprint, and those that failed.
    let reads = ReadLog()
    /// What each photo with a label, a rating or keywords showed when it got them.
    private(set) var contents: [Int64: Character] = [:]

    var nas: FakeNAS { library.nas }
    var catalog: CatalogDatabase { library.catalog.database }

    /// - Parameters:
    ///   - readsAtOnce: One, where the order of the reads matters.
    ///   - prepare: Adds more to the NAS before it is indexed.
    init(readsAtOnce: Int = 1, prepare: (FakeNAS) -> Void = { _ in }) async throws {
        library = try MoveLibrary(reader: NASReader(maxReads: readsAtOnce))
        nas.addTrip(trip)
        prepare(nas)
        try await library.indexEverything()
        try await library.rescanAll()
        try label(trip + "/a.jpg")
        _ = try catalog.setMediaItemRatings([library.item(trip + "/Day/b.jpg")], rating: .stars(.four))
        contents[try library.item(trip + "/Day/b.jpg").id] = "b"
        try library.give("Evening", to: library.item(trip + "/Day/Night/c.jpg"))
        contents[try library.item(trip + "/Day/Night/c.jpg").id] = "c"
        recordReads()
    }

    mutating func label(_ path: String) throws {
        try library.label(path)
        contents[try library.item(path).id] = nas.content(path)
    }

    /// - Parameter action: Runs before each read, which fails if it throws.
    func recordReads(_ action: @escaping @Sendable (String) throws -> Void = { _ in }) {
        nas.setBeforeHash { [reads] path in
            reads.add(path)
            try action(path)
        }
    }

    /// Looks at the folder above as a check will. Returns what became of it, and the changes for the window.
    func look() async throws -> (names: Set<Int64>?, changes: FoundChanges) {
        // What is left of the limit of a check holds up nothing.
        var rescan = ScheduledRescan(hashingLimit: 1)
        let names = try await library.indexer.takeNewNames(in: library.catalog.root.id, rescan: &rescan)
        return (names, rescan.takeChanges())
    }

    func change(_ sql: String) throws { try catalog.write { try $0.execute(sql: sql) } }

    /// As if an index job had ended in the middle of the folder.
    func stopIndexing(_ path: String) throws {
        try change("""
            UPDATE folders SET index_state = 'stale', last_checked_at = NULL, listed_modified_at = NULL
            WHERE display_path = '\(path)'
            """)
    }

    /// Everything that the catalog has about folders and items.
    func rows() throws -> [Row] {
        try catalog.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM folders ORDER BY id")
                + Row.fetchAll(db, sql: "SELECT * FROM media_items ORDER BY id")
        }
    }

    /// The IDs of the folder and those inside it.
    func folderIDs(_ path: String) throws -> Set<Int64> {
        let folder = try library.folder(path)
        return Set(try catalog.foldersInside(folderID: folder.id).map(\.id)).union([folder.id])
    }

    /// Looks, and expects that exactly these folders get these names with everything inside them.
    func expectNewNames(_ names: [String: String], sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let changedIDs = try names.keys.reduce(into: Set()) { $0.formUnion(try folderIDs($1)) }
        let places = try places { path in
            guard let (old, new) = names.first(where: { path == $0.key || path.hasPrefix($0.key + "/") }) else {
                return path
            }
            return new + path.dropFirst(old.count)
        }
        let (found, changes) = try await look()
        #expect(found == changedIDs, sourceLocation: sourceLocation)
        #expect(changes.hasFolderChanges && changes.itemFolderIDs == changedIDs, sourceLocation: sourceLocation)
        #expect(try self.places { $0 } == places, sourceLocation: sourceLocation)
        try expectMarksOnTheirPhotos(in: Array(names.values), sourceLocation: sourceLocation)
        #expect(await library.indexer.comparedFolders.isEmpty, sourceLocation: sourceLocation)
    }

    /// Each item, and whether it is missing, by its ID.
    private func places(_ path: (String) -> String) throws -> [Int64: String] {
        Dictionary(uniqueKeysWithValues: try library.allItems().map {
            ($0.id, path($0.path.displayPath) + ($0.isMissing ? " is missing" : ""))
        })
    }

    /// Looks, and expects that nothing changes.
    /// - Parameter hasToWait: Whether the folder above has to be listed again before anything goes missing.
    func expectNoNewName(hasToWait: Bool = false, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let before = try rows()
        let (found, changes) = try await look()
        #expect(found == (hasToWait ? nil : []), sourceLocation: sourceLocation)
        #expect(changes.isEmpty, sourceLocation: sourceLocation)
        #expect(try rows() == before, sourceLocation: sourceLocation)
        // What was compared is only kept for another look.
        if !hasToWait { #expect(await library.indexer.comparedFolders.isEmpty, sourceLocation: sourceLocation) }
    }

    /// - Parameter folders: Where all photos have to be that aren't missing. The others can be gone.
    private func expectMarksOnTheirPhotos(in folders: [String], sourceLocation: SourceLocation) throws {
        for item in try library.allItems() where !item.isMissing {
            let path = item.path.displayPath
            guard let expected = contents[item.id], folders.contains(where: { path.hasPrefix($0 + "/") }) else {
                continue
            }
            #expect(nas.content(path) == expected, sourceLocation: sourceLocation)
        }
    }
}

private extension CatalogIndexer {
    /// What a check will do once it has listed a folder.
    func takeNewNames(in parentID: Int64, rescan: inout ScheduledRescan) async throws -> Set<Int64>? {
        let run = beginRun(.rescan)
        defer { endRun(run) }
        let connection = try await connectToRoot()
        let parent = try #require(try store.folder(id: parentID))
        let comparison = try compare(
            try await listEntries(of: parent, mountPath: connection.mount.path), with: parent)
        let gone = try await confirm(comparison.absence, in: parent, connection: connection, run: run).folders
        let candidates = comparison.listedFolders.filter {
            $0.otherName == nil && comparison.subfolders[$0.path.canonicalKey] == nil
        }
        return try await takeNewNames(
            of: gone, in: parent, among: candidates, connection: connection, run: run, rescan: &rescan)
    }
}

// MARK: - The same folder

@Test(arguments: [1, 8])
func aRenamedFolderGetsItsNewNameWithEverythingInIt(readsAtOnce: Int) async throws {
    let trips = try await TripLibrary(readsAtOnce: readsAtOnce)
    trips.nas.move(trip, to: rome)
    try await trips.expectNewNames([trip: rome])
    // Only those with a label, a rating or keywords.
    #expect(trips.reads.paths.sorted() == ["/Day/Night/c.jpg", "/Day/b.jpg", "/a.jpg"].map { rome + $0 })
    // The details of the toolbar button name the new folder.
    #expect(trips.library.indexer.checkProgress == CheckProgress(
        .photos(labeled: 3, others: 0), readingFolder: try RelativePath(rome + "/Day/Night")))
}

@Test func severalRenamedFoldersAreToldApart() async throws {
    let trips = try await TripLibrary { nas in
        nas.addFolders("Library/Sea", "Library/Hills")
        nas.addPhoto("Library/Sea/s.jpg", "5")
        nas.addPhoto("Library/Hills/h.jpg", "6")
    }
    trips.nas.move(trip, to: "Library/1")
    trips.nas.move("Library/Sea", to: "Library/2")
    trips.nas.move("Library/Hills", to: "Library/3")
    let before = trips.nas.listings.count
    try await trips.expectNewNames([trip: "Library/1", "Library/Sea": "Library/2", "Library/Hills": "Library/3"])
    // Each one only once, although each is compared with all three.
    let listed = trips.nas.listings[before...].filter { $0 != "Library" }
    #expect(listed.sorted() == ["Library/1", "Library/1/Day", "Library/1/Day/Night", "Library/2", "Library/3"])
}

/// Its content is the same.
@Test(arguments: [true, false])
func aCopyOfADeletedFolderCountsAsRenamed(originalMovedElsewhere: Bool) async throws {
    let trips = try await TripLibrary()
    trips.nas.addTrip(rome)
    if originalMovedElsewhere {
        trips.nas.move(trip, to: "Library/Other/Trip")
    } else {
        trips.nas.remove(trip)
    }
    try await trips.expectNewNames([trip: rome])
}

/// The names of the two folders in it begin in the same way.
@Test func aLongerAndAShorterNameAreTaken() async throws {
    let trips = try await TripLibrary { nas in
        nas.addFolders("Library/Tr")
        nas.addPhoto("Library/Tr/t.jpg", "7")
    }
    trips.nas.move(trip, to: "Library/Trip e\u{301}")
    try await trips.expectNewNames([trip: "Library/Trip e\u{301}"])
    trips.nas.move("Library/Trip e\u{301}", to: "Library/T")
    try await trips.expectNewNames(["Library/Trip e\u{301}": "Library/T"])
}

/// One elsewhere couldn't be read before, or one inside. Labels wait for such folders before they move to another
/// item, but these stay on their photos.
@Test(arguments: ["Library/Other", "Library/Trip/Day"])
func aFolderThatCouldNotBeReadHoldsUpNoNewName(unread: String) async throws {
    let trips = try await TripLibrary()
    _ = try trips.catalog.markFolderStale(folderID: trips.library.folder(unread).id)
    trips.nas.move(trip, to: rome)
    try await trips.expectNewNames([trip: rome])
}

/// What it had looked up before can be somewhere else now. Before a label moves, it also waits until the Mac can't
/// repeat an old answer.
@Test func matchingTrustsNoEarlierLookupAfterANewName() async throws {
    let trips = try await TripLibrary()
    let (indexer, photo) = (trips.library.indexer, try fingerprint("7"))
    await indexer.noteNewPhoto(like: photo)
    trips.library.clock.advance(by: 60_000)
    #expect(await indexer.rememberedLookups.timeUntilFoldersTell(about: [photo]) <= .zero)
    trips.nas.move(trip, to: rome)
    try await trips.expectNewNames([trip: rome])
    #expect(await indexer.rememberedLookups.timeUntilFoldersTell(about: [photo]) > .zero)
}

private extension CatalogIndexer {
    func noteNewPhoto(like fingerprint: ContentFingerprint) {
        rememberedLookups.note(newItemIDs: [1_000_000], like: fingerprint)
    }
}

// MARK: - Another folder

/// It has the same names, sizes and times.
@Test(arguments: [false, true])
func aFolderWithOtherPhotosOfTheSameNamesDoesNotTakeTheLabels(wereMissing: Bool) async throws {
    let trips = try await TripLibrary()
    if wereMissing {
        // The new folder has files for them, so the next listing would bring them back.
        let marked = try ["/a.jpg", "/Day/b.jpg", "/Day/Night/c.jpg"].map { try trips.library.item(trip + $0).id }
        try trips.catalog.markMediaItemsMissing(ids: marked)
    }
    trips.nas.move(trip, to: rome)
    trips.nas.replace(rome + "/Day/b.jpg", with: "f")
    try await trips.expectNoNewName()
}

/// "C" has the photos that were in "B".
@Test func aChainOfRenamesPutsNoLabelOnAnotherPhoto() async throws {
    let other = "Library/Tour"
    let trips = try await TripLibrary { nas in
        // As from a camera that repeats its names, and with the same sizes and times.
        nas.addTrip(other, contents: ["1", "2", "3", "4", "5"])
    }
    trips.nas.move(other, to: rome)
    trips.nas.move(trip, to: other)
    try await trips.expectNoNewName()
}

@Test func twoFoldersWithTheSameContentsAreNotTakenForEachOther() async throws {
    let trips = try await TripLibrary { nas in
        nas.addFolders("Library/Copy 1", "Library/Copy 2")
        for folder in ["Library/Copy 1", "Library/Copy 2"] { nas.addPhoto(folder + "/s.jpg", "5") }
    }
    trips.nas.move("Library/Copy 1", to: "Library/New 1")
    trips.nas.move("Library/Copy 2", to: "Library/New 2")
    try await trips.expectNoNewName()
}

@Test(arguments: ["replaced", "added", "deleted"])
func aFolderWithOneOtherPhotoGoesTheLongWay(change: String) async throws {
    let trips = try await TripLibrary()
    trips.nas.move(trip, to: rome)
    switch change {
    case "replaced": trips.nas.addPhoto(rome + "/Day/Night/c.jpg", "9")
    case "added": trips.nas.addPhoto(rome + "/Day/Night/n.jpg", "9")
    default: trips.nas.remove(rome + "/Day/Night/c.jpg")
    }
    try await trips.expectNoNewName()
    // What differs says it already.
    #expect(trips.reads.paths.isEmpty)
}

/// Only their content tells them apart. If neither has a label, a rating or keywords, nobody reads them.
@Test(arguments: [true, false])
func twinsThatSwappedInARenamedFolderKeepTheirLabels(isLabeled: Bool) async throws {
    var trips = try await TripLibrary { nas in
        nas.addTwin(trip + "/one.jpg", "1")
        nas.addTwin(trip + "/two.jpg", "2")
    }
    if isLabeled { try trips.label(trip + "/one.jpg") }
    trips.nas.move(trip, to: rome)
    trips.nas.addTwin(rome + "/one.jpg", "2")
    trips.nas.addTwin(rome + "/two.jpg", "1")
    if isLabeled {
        try await trips.expectNoNewName()
    } else {
        try await trips.expectNewNames([trip: rome])
    }
}

/// Its label is on a copy elsewhere, and the new folder still has the file.
@Test func aLabelThatAlreadyMovedStaysWhereItIs() async throws {
    let trips = try await TripLibrary()
    let (nas, library) = (trips.nas, trips.library)
    let id = try library.item(trip + "/a.jpg").id
    nas.move(trip + "/a.jpg", to: "Library/Other/a.jpg")
    try await library.rescanAll()
    #expect(try library.item("Library/Other/a.jpg").id == id)
    nas.addPhoto(trip + "/a.jpg", "a")
    nas.move(trip, to: rome)
    try await trips.expectNoNewName()
    #expect(try library.item("Library/Other/a.jpg").colorLabel == .red)
}

// MARK: - What can't be compared

private enum Obstacle: CaseIterable {
    case unreadPhoto, partlyIndexedFolder, tooManyNewFolders, tooManyGoneFolders, tooManyFoldersInside
}

/// It could be the right one for any new folder. So the other one that was renamed goes the long way, too.
@Test(arguments: Obstacle.allCases)
private func aFolderWithAnUnreadPhotoIsNotListedAtAll(obstacle: Obstacle) async throws {
    let trips = try await TripLibrary { nas in
        nas.addFolders("Library/Sea")
        nas.addPhoto("Library/Sea/s.jpg", "5")
        if obstacle == .tooManyGoneFolders {
            for number in 1...99 { nas.addFolders("Library/Gone \(number)") }
        }
    }
    switch obstacle {
    case .unreadPhoto:
        try trips.change("UPDATE media_items SET quick_hash = NULL WHERE display_name = 'b.jpg'")
    case .partlyIndexedFolder: try trips.stopIndexing(trip + "/Day")
    case .tooManyNewFolders:
        for number in 1...99 { trips.nas.addFolders("Library/New \(number)") }
    case .tooManyGoneFolders:
        for number in 1...99 { trips.nas.remove("Library/Gone \(number)") }
    case .tooManyFoldersInside:
        try trips.change("""
            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 9999)
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key)
            SELECT volume_id, id, n, display_path || '/' || n, canonical_key || '/' || n
            FROM folders, numbers WHERE display_path = '\(trip)'
            """)
    }
    trips.nas.move(trip, to: rome)
    trips.nas.move("Library/Sea", to: "Library/Lake")
    let before = trips.nas.listings.count
    try await trips.expectNoNewName()
    #expect(trips.nas.listings[before...] == ["Library"])
    #expect(trips.reads.paths.isEmpty)
}

/// Nobody knows what should be in it. Only if the new folder has it, that matters.
@Test(arguments: [true, false])
func aMissingFolderThatWasIndexedInPartOnlyMattersIfItIsThere(isThere: Bool) async throws {
    let trips = try await TripLibrary()
    _ = try trips.catalog.markFolderMissing(folderID: trips.library.folder(trip + "/Day").id)
    try trips.stopIndexing(trip + "/Day")
    trips.nas.move(trip, to: rome)
    if isThere {
        try await trips.expectNoNewName()
    } else {
        trips.nas.remove(rome + "/Day")
        try await trips.expectNewNames([trip: rome])
    }
}

/// A missing photo whose file the new folder has may be there, but nothing can show that it is the same one.
@Test func aMissingPhotoThatCannotBeProvenKeepsTheOldName() async throws {
    let trips = try await TripLibrary()
    let id = try trips.library.item(trip + "/a.jpg").id
    try trips.catalog.markMediaItemsMissing(ids: [id])
    try trips.change("UPDATE media_items SET quick_hash = NULL WHERE id = \(id)")
    trips.nas.move(trip, to: rome)
    try await trips.expectNoNewName()
    #expect(trips.reads.paths.isEmpty)
}

/// If they are in a missing folder that the new one doesn't have, either.
@Test func missingPhotosThatTheNewFolderDoesNotHaveHoldUpNothing() async throws {
    let trips = try await TripLibrary()
    trips.nas.remove(trip + "/a.jpg")
    trips.nas.remove(trip + "/Day")
    try await trips.library.rescanAll()
    #expect(try trips.library.missingPaths().count == 4)
    #expect(try trips.library.folder(trip + "/Day").isMissing)
    _ = trips.reads.takeAll()
    trips.nas.move(trip, to: rome)
    try await trips.expectNewNames([trip: rome])
    #expect(trips.reads.paths.isEmpty)
}

/// They are missing in the catalog, and would be back with the next listing.
@Test func missingPhotosThatTheNewFolderHasAreReadToo() async throws {
    let trips = try await TripLibrary()
    let day = try trips.library.folder(trip + "/Day").id
    _ = try trips.catalog.markFolderMissing(folderID: day)
    try trips.catalog.markMediaItemsMissing(ids: [trips.library.item(trip + "/a.jpg").id])
    trips.nas.move(trip, to: rome)
    try await trips.expectNewNames([trip: rome])
    #expect(trips.reads.paths.count == 3)
}

// MARK: - What can't be read

/// It is listed once more, after everything else. If that fails too, it could be the right one for any folder.
@Test(arguments: [1, 2], ["", "/Day"])
func anUnreadableCandidateMeansNobodyKnows(failures: Int, place: String) async throws {
    let trips = try await TripLibrary { nas in
        nas.addFolders("Library/Sea")
        nas.addPhoto("Library/Sea/s.jpg", "5")
    }
    let nas = trips.nas
    nas.move(trip, to: rome)
    nas.move("Library/Sea", to: "Library/Zoo")
    nas.failListing(of: rome + place, .timedOut)
    let count = Counter()
    nas.setAfterListing { path in
        if path == rome + place, count.increment() == failures { nas.failListing(of: path, nil) }
    }
    if failures == 1 {
        try await trips.expectNewNames([trip: rome, "Library/Sea": "Library/Zoo"])
        #expect(nas.listings.last { $0.hasPrefix(rome) || $0 == "Library/Zoo" }?.hasPrefix(rome) == true)
        #expect(nas.listings.count { $0 == rome + place } == 2)
    } else {
        try await trips.expectNoNewName()
    }
}

/// What is there shows that it is another folder, so what can't be read doesn't matter.
@Test func anUnreadableFolderInAnotherOneHoldsUpNothing() async throws {
    let trips = try await TripLibrary()
    trips.nas.move(trip, to: rome)
    trips.nas.addFolders("Library/Else", "Library/Else/Day")
    trips.nas.failListing(of: "Library/Else/Day", .permissionDenied)
    try await trips.expectNewNames([trip: rome])
}

@Test(arguments: [1, 2])
func onePhotoThatFailsOnceIsReadAgain(failures: Int) async throws {
    let trips = try await TripLibrary { nas in
        nas.addFolders("Library/Sea")
        nas.addPhoto("Library/Sea/s.jpg", "5")
    }
    trips.nas.move(trip, to: rome)
    trips.nas.move("Library/Sea", to: "Library/Lake")
    let count = Counter()
    trips.recordReads { path in
        if path == rome + "/a.jpg", count.increment() <= failures { throw ContentHashingError.ioFailure(5) }
    }
    if failures == 1 {
        try await trips.expectNewNames([trip: rome, "Library/Sea": "Library/Lake"])
        // After everything else.
        #expect(trips.reads.paths.count == 4 && trips.reads.paths.last == rome + "/a.jpg")
    } else {
        // That says nothing about the other folder.
        try await trips.expectNewNames(["Library/Sea": "Library/Lake"])
        #expect(trips.reads.paths.count == 4)
    }
}

/// It isn't the file that was listed, so reading it once more wouldn't help.
@Test func aPhotoThatIsReplacedAfterItWasListedGoesTheLongWay() async throws {
    let trips = try await TripLibrary()
    let nas = trips.nas
    nas.move(trip, to: rome)
    trips.recordReads { if $0 == rome + "/a.jpg" { nas.addPhoto(rome + "/a.jpg", "9") } }
    try await trips.expectNoNewName()
    #expect(trips.reads.paths.count { $0 == rome + "/a.jpg" } == 1)
}

/// It goes on where it was once the NAS is back.
@Test(arguments: [true, false])
func anOutageWhileComparingChangesNothing(whileListing: Bool) async throws {
    let trips = try await TripLibrary()
    let nas = trips.nas
    nas.move(trip, to: rome)
    if whileListing {
        nas.setAfterListing { if $0 == rome + "/Day" { nas.setConnected(false) } }
    } else {
        trips.recordReads { if $0 == rome + "/Day/b.jpg" { nas.setConnected(false) } }
    }
    let before = try trips.rows()
    await #expect(throws: IndexingError.self) { try await trips.look() }
    #expect(try trips.rows() == before)
    nas.setAfterListing(nil)
    trips.recordReads()
    nas.setConnected(true)
    let listings = nas.listings.count
    try await trips.expectNewNames([trip: rome])
    #expect(Array(nas.listings[listings...]) == ["Library"] + (whileListing ? [rome + "/Day/Night"] : []))
}

// MARK: - Changes while it is compared

/// Also if the new one turns out to be another folder. Otherwise it would go missing although it is there.
@Test(arguments: ["a.jpg", "Day/Night/c.jpg"], [true, false])
func aFolderThatIsBackKeepsItsName(whileReading photo: String, isCopied: Bool) async throws {
    let trips = try await TripLibrary()
    let nas = trips.nas
    nas.move(trip, to: rome)
    if !isCopied { nas.replace("\(rome)/\(photo)", with: "f") }
    trips.recordReads { if $0 == "\(rome)/\(photo)" { nas.addFolders(trip) } }
    try await trips.expectNoNewName(hasToWait: true)
}

private enum SecondRename: CaseIterable {
    case whileListing, beforeTheFirstRead, afterTheLastRead
    /// Looking the folder up would still find it, because the Mac remembers that.
    case afterTheLastReadAndRemembered
}

/// The third name is compared from the beginning, because nobody has read anything there.
@Test(arguments: SecondRename.allCases)
private func aFolderThatIsRenamedTwiceDuringACheckIsFoundInTheNextOne(when: SecondRename) async throws {
    let trips = try await TripLibrary()
    let (nas, count) = (trips.nas, Counter())
    let oslo = "Library/Oslo"
    nas.tellFolderTimes(by: trips.library.clock)
    nas.move(trip, to: rome)
    switch when {
    case .whileListing: nas.setAfterListing { if $0 == rome { nas.move(rome, to: oslo) } }
    case .beforeTheFirstRead: trips.recordReads { _ in if count.increment() == 1 { nas.move(rome, to: oslo) } }
    case .afterTheLastRead, .afterTheLastReadAndRemembered:
        // The first look comes before anything is read.
        nas.setBeforeLookup { path in
            guard path == rome, count.increment() == 2 else { return }
            if when == .afterTheLastReadAndRemembered { try? nas.cacheLookup(of: rome) }
            nas.move(rome, to: oslo)
        }
    }
    try await trips.expectNoNewName(hasToWait: true)
    nas.setAfterListing(nil)
    nas.setBeforeLookup(nil)
    trips.recordReads()
    _ = trips.reads.takeAll()
    try await trips.expectNewNames([trip: oslo])
    #expect(trips.reads.paths.count == 3)
}

private enum LateLabel: CaseIterable {
    case samePhoto, missingPhoto, otherPhoto, missingOtherPhoto
}

/// The user labels one in the old folder, which is still in the window. It had no label, so nobody has read it.
@Test(arguments: LateLabel.allCases)
private func aLabelGivenWhileAFolderIsComparedIsCheckedToo(late: LateLabel) async throws {
    let trips = try await TripLibrary()
    let (library, catalog) = (trips.library, trips.catalog)
    let plain = try library.item(trip + "/Day/plain.jpg")
    trips.nas.move(trip, to: rome)
    if late == .otherPhoto || late == .missingOtherPhoto { trips.nas.replace(rome + "/Day/plain.jpg", with: "f") }
    let count = Counter()
    trips.recordReads { _ in
        guard count.increment() == 3 else { return }
        if late == .missingPhoto || late == .missingOtherPhoto { try catalog.markMediaItemsMissing(ids: [plain.id]) }
        _ = try catalog.setMediaItemColorLabel(itemID: plain.id, label: .green)
    }
    let (names, _) = try await trips.look()
    #expect(trips.reads.paths.count == 4 && trips.reads.paths.last == rome + "/Day/plain.jpg")
    let isSame = late == .samePhoto || late == .missingPhoto
    #expect(names == (isSame ? try trips.folderIDs(rome) : []))
    #expect(try library.item((isSame ? rome : trip) + "/Day/plain.jpg").colorLabel == .green)
}

/// The item of a photo that was read stands for another one by the time the last one is read, or can't be compared
/// anymore. It ends all the same, and isn't read for nothing.
@Test(arguments: [true, false])
func aPhotoThatChangesInTheCatalogWhileOthersAreReadKeepsTheOldName(losesFingerprint: Bool) async throws {
    let trips = try await TripLibrary()
    let (catalog, count) = (trips.catalog, Counter())
    trips.nas.move(trip, to: rome)
    let id = try trips.library.item(trip + "/a.jpg").id
    trips.recordReads { _ in
        guard count.increment() == 3 else { return }
        let hash = losesFingerprint ? "NULL" : "zeroblob(32)"
        try catalog.write { try $0.execute(sql: "UPDATE media_items SET quick_hash = \(hash) WHERE id = \(id)") }
    }
    #expect(try await trips.look().names == [])
    #expect(try trips.library.folder(trip).isMissing == false)
    #expect(trips.reads.paths.count == (losesFingerprint ? 3 : 4))
}

// MARK: - What is remembered

@Test func interruptionsEveryTwentyReadsReadNoPhotoTwice() async throws {
    let many = (1...70).map { "Library/Many/\($0 % 2 == 0 ? "Even" : "Odd")/\($0).jpg" }
    var trips = try await TripLibrary { nas in
        nas.addFolders("Library/Many", "Library/Many/Even", "Library/Many/Odd")
        for (number, path) in many.enumerated() { nas.addFile(path, size: 1_000 + Int64(number)) }
    }
    for path in many { try trips.label(path) }
    trips.nas.move("Library/Many", to: "Library/Lots")
    let (reads, count) = (trips.reads, Counter())
    trips.nas.setBeforeHash { path in
        // Opening a folder ends a check in the same way.
        if count.increment().isMultiple(of: 21) { throw CancellationError() }
        reads.add(path)
    }
    let listings = trips.nas.listings.count
    var interruptions = 0
    while interruptions < 10 {
        do {
            try await trips.expectNewNames(["Library/Many": "Library/Lots"])
            break
        } catch is CancellationError {
            interruptions += 1
        }
    }
    #expect(interruptions == 3)
    #expect(reads.paths.count == 70 && Set(reads.paths).count == 70)
    #expect(trips.nas.listings[listings...].filter { $0 != "Library" }.sorted()
        == ["Library/Lots", "Library/Lots/Even", "Library/Lots/Odd"])
}

/// What was compared belongs to the folder that was there, not to its name. No check gets to its end meanwhile.
@Test func anotherFolderWithTheSameNameIsComparedFromTheBeginning() async throws {
    let trips = try await TripLibrary()
    let (nas, count) = (trips.nas, Counter())
    trips.recordReads { _ in if count.increment() >= 3 { throw CancellationError() } }
    nas.move(trip, to: rome)
    await #expect(throws: CancellationError.self) { try await trips.look() }
    // This listing of the folder above doesn't show it.
    nas.move(rome, to: "Library/Oslo")
    await #expect(throws: CancellationError.self) { try await trips.look() }
    nas.move("Library/Oslo", to: rome)
    for path in ["/a.jpg", "/Day/b.jpg"] { nas.replace(rome + path, with: "f") }
    trips.recordReads()
    try await trips.expectNoNewName()
}

/// A photo gets one more try, not one in each check that goes on.
@Test func aPhotoThatFailedBeforeAnInterruptionIsReadOnlyOnceMore() async throws {
    let trips = try await TripLibrary()
    trips.nas.move(trip, to: rome)
    let count = Counter()
    trips.recordReads { path in
        if path == rome + "/a.jpg" { throw ContentHashingError.ioFailure(5) }
        if path == rome + "/Day/b.jpg", count.increment() == 1 { throw CancellationError() }
    }
    await #expect(throws: CancellationError.self) { try await trips.look() }
    #expect(try await trips.look().names == [])
    #expect(trips.reads.paths.count { $0 == rome + "/a.jpg" } == 2)
}

/// The first one failed once and then got a third name. Another folder with its second name must not pay for that.
@Test func anotherFolderWithTheNameOfOneThatFailedGetsItsOwnSecondTry() async throws {
    let trips = try await TripLibrary()
    let (nas, count) = (trips.nas, Counter())
    let oslo = "Library/Oslo"
    nas.move(trip, to: rome)
    nas.failListing(of: rome, .timedOut)
    nas.setAfterListing { path in
        guard path == rome, count.increment() == 1 else { return }
        nas.failListing(of: rome, nil)
        nas.move(rome, to: oslo)
    }
    #expect(try await trips.look().names == nil)
    nas.setAfterListing(nil)
    trips.recordReads { _ in throw CancellationError() }
    await #expect(throws: CancellationError.self) { try await trips.look() }

    trips.recordReads()
    nas.move(oslo, to: rome)
    nas.failListing(of: rome, .timedOut)
    let again = Counter()
    nas.setAfterListing { if $0 == rome, again.increment() == 1 { nas.failListing(of: rome, nil) } }
    try await trips.expectNewNames([trip: rome])
}

/// The limits that `aFolderWithAnUnreadPhotoIsNotListedAtAll` goes past by one.
@Test func asManyFoldersAsTheLimitAllowsAreCompared() async throws {
    let trips = try await TripLibrary { nas in
        for number in 1...99 { nas.addFolders("Library/Gone \(number)") }
    }
    for number in 1...99 {
        trips.nas.remove("Library/Gone \(number)")
        // Not empty, or nobody could tell it from one of those.
        trips.nas.addFolders("Library/New \(number)")
        trips.nas.addPhoto("Library/New \(number)/n.jpg", "n")
    }
    trips.nas.move(trip, to: rome)
    try await trips.expectNewNames([trip: rome])
}
