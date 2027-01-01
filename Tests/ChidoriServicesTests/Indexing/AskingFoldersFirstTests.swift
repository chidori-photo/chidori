// Covers "Photos in unchanged folders aren't looked up one by one" and the scenarios after it in
// features/app/changed-folders.feature. `RandomLabelSafetyTests` tries the rules with random changes.
import Foundation
import GRDB
import Synchronization
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriPersistence
@testable import ChidoriServices

private let minute: Int64 = 60 * 1_000
private let original = "Library/A/original.jpg"
private let copy = "Library/B/copy.jpg"
/// Another photo of the same size that nobody has read. Until then, nothing is decided about that size.
private let unread = "Library/B/unread.jpg"
/// A photo of another size, in a folder that is asked after A.
private let other = "Library/C/other.jpg"
/// A photo that is like no other one, in the folder of the first. A test that needs it adds it.
private let plain = "Library/A/plain.jpg"

/// An unlabeled photo in A and a copy of it in B that chidori has read and not compared yet. All folders were
/// checked and are unchanged since. They are asked in the order of their names, one after the other.
private struct CopyLibrary {
    let library: MoveLibrary
    var nas: FakeNAS { library.nas }

    /// - Parameter waits: Whether the copy stays new in each check, because of `unread`.
    init(waits: Bool = false, batchSize: Int = 200) async throws {
        library = try MoveLibrary(
            clock: FakeClock(1_800_000_000_000), batchSize: batchSize, reader: NASReader(maxReads: 1))
        let nas = library.nas
        nas.addFolders("Library/A", "Library/B", "Library/C", "Library/Z")
        nas.addFile(original, size: 500, content: "a")
        nas.addFile(copy, size: 500, content: "a")
        if waits { nas.addFile(unread, size: 500, content: "c") }
        nas.addFile(other, size: 700, content: "b")
        // Enough of them for the connection checks when others are gone.
        for number in 0..<10 { nas.addFile("Library/Z/\(number).jpg", size: 800 + Int64(number), content: "d") }
        nas.tellFolderTimes(by: library.clock)
        try await library.indexEverything()
        try await library.rescanAll()
        try await library.indexer.fingerprintWhatIsLeft()
        try library.makeNew(copy)
        if waits { try library.makeNew(unread, isRead: false) }
        library.clock.advance(by: 10 * minute)
        #expect(try library.catalog.database.folders().allSatisfy { $0.listedModifiedAt != nil })
    }

    /// Runs a check to its end, and returns the names that it looked up.
    @discardableResult
    func check() async throws -> [String] {
        let before = nas.lookups.count
        var check = ScheduledRescan()
        try await library.indexer.rescanScheduledFolders(&check)
        return Array(nas.lookups[before...])
    }

    /// Does this once, right before a folder says its time.
    func before(asking folder: String, _ change: @escaping @Sendable (FakeNAS) -> Void) {
        let once = Once()
        nas.setBeforeFolderTime { [nas] name in
            if name == folder { once { change(nas) } }
        }
    }
}

private extension MoveLibrary {
    /// Makes a photo one that no check has compared yet, as after a first index.
    func makeNew(_ path: String, isRead: Bool = true) throws {
        let id = try item(path).id
        try catalog.database.dbQueue.write { db in
            try db.execute(
                sql: "UPDATE media_items SET is_provisional = 1, quick_hash = iif(?, quick_hash, NULL) WHERE id = ?",
                arguments: [isRead, id])
        }
    }

    /// Runs two checks. The first one finds what was added, and the second one stores the times of the folders.
    func settle(_ copies: CopyLibrary) async throws {
        for _ in 1...2 {
            clock.advance(by: 10 * minute)
            try await copies.check()
        }
        clock.advance(by: 10 * minute)
    }

    func isNew(_ path: String) throws -> Bool { try item(path).isProvisional }

    func presentWithLabel() throws -> [String] {
        try allItems().filter { !$0.isMissing && $0.colorLabel != nil }.map(\.path.displayPath).sorted()
    }

    func missingWithLabel() throws -> [String] {
        try allItems().filter { $0.isMissing && $0.colorLabel != nil }.map(\.path.displayPath).sorted()
    }
}

// MARK: - What isn't looked up

@Test(arguments: [false, true])
func aCopyInAnUnchangedFolderIsComparedWithoutALookup(waits: Bool) async throws {
    let copies = try await CopyLibrary(waits: waits)
    #expect(try await copies.check() == [])
    #expect(try copies.library.isNew(copy) == waits)
    #expect(try copies.library.missingPaths() == [])
}

/// As in a big library after its first index: most of them wait for weeks for others of their size.
@Test func thirtyThousandCopiesInUnchangedFoldersAreNotLookedUp() async throws {
    let (folderCount, photoCount) = (10, 3_000)
    let library = try MoveLibrary(clock: FakeClock(1_800_000_000_000))
    let nas = library.nas
    for folder in 0..<folderCount { nas.addFolders("Library/F\(folder)") }
    nas.tellFolderTimes(by: library.clock)
    try await library.indexEverything()
    try await library.rescanAll()
    // As if they had been there before. Indexing them would take most of the time of this test. The photos
    // with the same number are copies of each other in two folders each. In every second size, one photo
    // wasn't read yet.
    for folder in 0..<folderCount {
        let name = "Library/F\(folder)"
        let time = nas.folderTime(name) ?? 0
        for photo in 0..<photoCount { nas.addFile("\(name)/\(photo).jpg", size: Int64(1_000 + photo / 10)) }
        nas.setFolderTime(time, of: name)
    }
    library.clock.advance(by: 10 * minute)
    try await library.catalog.database.dbQueue.write { db in
        try db.execute(
            sql: """
                WITH RECURSIVE photos (number) AS (SELECT 0 UNION ALL SELECT number + 1 FROM photos WHERE number < ? - 1),
                    pairs AS (SELECT id, (row_number() OVER (ORDER BY id) - 1) / 2 AS pair FROM folders
                        WHERE display_name LIKE 'F%')
                INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size,
                    modified_at, date_added, quick_hash, is_provisional)
                SELECT pairs.id, 'photo', number || '.jpg', number || '.jpg', 1000 + number / 10, 1000, 1000,
                    unhex(printf('%064x', pair * 10000 + number)), 1
                FROM pairs, photos
                """,
            arguments: [photoCount])
        try db.execute(sql: """
            UPDATE media_items SET quick_hash = NULL WHERE id IN
                (SELECT min(id) FROM media_items WHERE file_size >= 1000 AND file_size % 2 = 0 GROUP BY file_size)
            """)
    }
    let copyCount = try await library.catalog.database.dbQueue.read { db in
        try Int.fetchOne(db, sql: "SELECT count(*) FROM media_items WHERE is_provisional AND quick_hash NOT NULL")
    }
    #expect(copyCount == folderCount * photoCount - photoCount / 20)
    let before = nas.lookups.count
    var check = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(nas.lookups.count == before)
    #expect(try library.missingPaths() == [])
    let left = try await library.catalog.database.dbQueue.read { db in
        try Int.fetchOne(db, sql: "SELECT count(*) FROM media_items WHERE is_provisional AND quick_hash NOT NULL")
    }
    #expect(left == (copyCount ?? 0) - folderCount * photoCount / 2, "those of every second size were compared")
}

/// The user opens folders all the time. Asking for tens of thousands of photos again would hold it up.
@Test func aCheckThatGoesOnStillKnowsTheTimes() async throws {
    let copies = try await CopyLibrary(waits: true)
    var check = ScheduledRescan()
    try await copies.library.indexer.checkChangedFolders(&check)
    let asked = copies.nas.foldersAsked.count
    copies.library.clock.advance(by: 60 * minute)
    _ = try await copies.library.rescan("Library/Z", policy: .folderOpen)
    let before = copies.nas.lookups.count
    try await copies.library.indexer.rescanScheduledFolders(&check)
    #expect(copies.nas.lookups.count == before)
    #expect(copies.nas.foldersAsked.count == asked)
}

// MARK: - Sizes that have to wait

private enum Mark: CaseIterable {
    case label, rating, keyword

    func give(to path: String, in library: MoveLibrary) async throws {
        let item = try library.item(path)
        switch self {
        case .label: try library.label(path)
        case .rating: _ = try library.catalog.database.setMediaItemRatings([item], rating: .rejected)
        case .keyword: try library.give("Rome", to: item)
        }
        await library.indexer.readFingerprints(ofItems: [item.id])
        await library.indexer.waitForFingerprints()
    }
}

private enum Check: CaseIterable {
    case ofAllFolders, ofChosenFolders, ofWhatIsLeft

    /// Reading what is left ends before it reads anything, or `unread` would get its fingerprint.
    func rescan(in library: MoveLibrary) throws -> ScheduledRescan {
        switch self {
        case .ofAllFolders: ScheduledRescan(isDaily: false)
        case .ofChosenFolders: ScheduledRescan(ofFolders: [try library.folder("Library/Z").id])
        case .ofWhatIsLeft: ScheduledRescan(readingWhatIsLeftAfter: nil, hashingLimit: 0)
        }
    }
}

/// Whatever a lookup said, nothing could be decided about these two before the third photo is read.
@Test(arguments: Mark.allCases, Check.allCases)
private func copiesThatCannotBeComparedYetAreNotLookedUp(_ mark: Mark, _ check: Check) async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    for path in [original, copy] { try await mark.give(to: path, in: library) }
    let before = nas.lookups.count
    var rescan = try check.rescan(in: library)
    try await library.indexer.rescanScheduledFolders(&rescan)
    #expect(nas.lookups[before...].filter { [original, copy].contains($0) } == [])
    #expect(try library.isNew(copy))

    try library.saveFingerprints(unread)
    let wasNew = Mutex<[Bool]>([])
    nas.setBeforeLookup { name in
        guard name == original else { return }
        #expect(throws: Never.self) { try wasNew.withLock { $0.append(try library.isNew(copy)) } }
    }
    rescan = try check.rescan(in: library)
    try await library.indexer.rescanScheduledFolders(&rescan)
    #expect(wasNew.withLock { $0.first } == true, "it is looked up before anything is decided")
    #expect(try !library.isNew(copy))
}

/// A hundredth of a big library some weeks after its first index: most photos have no fingerprint yet, and
/// hundreds with a label have a new copy each, whose size waits for one of those.
@Test(arguments: [false, true])
func aCheckOfALibraryInWhichMostPhotosAreUnreadLooksUpHardlyAny(movesALabel: Bool) async throws {
    let (folderCount, photoCount, labeledCount, unreadCount) = (480, 34_560, 265, 22_750)
    let library = try MoveLibrary(clock: FakeClock(1_800_000_000_000))
    let nas = library.nas
    for folder in 0..<folderCount { nas.addFolders("Library/F\(folder)") }
    nas.addFolders("Library/C", "Library/Z")
    nas.addFile(other, size: 700, content: "b")
    nas.tellFolderTimes(by: library.clock)
    try await library.indexEverything()
    try await library.rescanAll()
    try await library.indexer.fingerprintWhatIsLeft()
    try await library.labelAndRead(other)
    // As if they had been there before, because indexing them would take most of the time. The first three times
    // `labeledCount` are the labeled photos, their copies and the unread ones of the same sizes, each in another
    // folder. All others have a size of their own.
    let times = (0..<folderCount).map { nas.folderTime("Library/F\($0)") ?? 0 }
    for number in 0..<photoCount {
        nas.addFile(
            "Library/F\(number % folderCount)/\(number).jpg",
            size: Int64(10_000 + (number < 3 * labeledCount ? number % labeledCount : number)),
            modified: Int64(1_000 * (number + 1)))
    }
    for (folder, time) in times.enumerated() { nas.setFolderTime(time, of: "Library/F\(folder)") }
    try await library.catalog.database.dbQueue.write { db in
        try db.execute(
            sql: """
                WITH RECURSIVE photos (number) AS (SELECT 0 UNION ALL SELECT number + 1 FROM photos WHERE number < ?1 - 1)
                INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size, modified_at,
                    date_added, quick_hash, is_provisional, color_label)
                SELECT folders.id, 'photo', number || '.jpg', number || '.jpg',
                    10000 + iif(number < 3 * ?2, number % ?2, number), 1000 * (number + 1), 1000,
                    iif(number >= 2 * ?2 AND number < 2 * ?2 + ?3, NULL,
                        unhex(printf('%064x', iif(number < 2 * ?2, number % ?2, number)))),
                    number >= ?2 AND number < 2 * ?2 + ?3, iif(number < ?2, 'red', NULL)
                FROM photos JOIN folders ON folders.display_name = 'F' || (number % ?4)
                """,
            arguments: [photoCount, labeledCount, unreadCount, folderCount])
    }
    library.clock.advance(by: 10 * minute)
    // So the check compares photos at its beginning, after listing this one, and at its end.
    nas.addFile("Library/Z/new.jpg", size: 900, content: "f")
    if movesALabel { nas.move(other, to: "Library/Z/moved.jpg") }
    let (lookedUp, asked) = (nas.lookups.count, nas.foldersAsked.count)
    var check = ScheduledRescan(isDaily: false)
    try await library.indexer.rescanScheduledFolders(&check)
    print("Of \(labeledCount) labeled photos with a new copy, moved label: \(movesALabel),",
          "\(nas.lookups.count - lookedUp) lookups, \(nas.foldersAsked.count - asked) folders asked")
    #expect(nas.lookups.count - lookedUp < 10)
    #expect(try library.missingPaths() == [])
    #expect(try library.presentWithLabel().count == labeledCount + 1)
    #expect(try library.presentWithLabel().contains("Library/Z/moved.jpg") == movesALabel)
}

/// The label is safe only if both are looked up before the copy counts as one. These three show why it isn't enough
/// to look up the labeled photo once something with the same content is about to move: nothing is here (issue #1180).
///
/// Right after its folder was asked, the labeled photo is deleted. If nobody looked, the copy would become an
/// ordinary photo, and the label would stay with the missing one for good.
@Test func aLabelFollowsToTheCopyIfTheOriginalIsDeletedAfterItsFolderWasAsked() async throws {
    let copies = try await CopyLibrary()
    let library = copies.library
    try await library.labelAndRead(original)
    copies.before(asking: "Library/C") { $0.remove(original) }
    for _ in 1...2 {
        try await copies.check()
        library.clock.advance(by: 10 * minute)
    }
    #expect(try library.presentWithLabel() == [copy])
    #expect(try library.missingWithLabel() == [])
}

/// The second one: only reading the file shows that another photo is there, which has the same size and time.
@Test func aLabelFollowsToTheCopyIfTheOriginalWasOverwrittenByATwin() async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    try await library.labelAndRead(original)
    let time = nas.folderTime("Library/A")
    nas.addFile(original, size: 500, content: "c")
    #expect(nas.folderTime("Library/A") == time, "otherwise this shows nothing")
    var check = ScheduledRescan(isDaily: false)
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.presentWithLabel() == [copy])
    #expect(try library.missingWithLabel() == [])
}

private enum OldAnswer: CaseIterable {
    case none, ofTheFolder
}

/// The third one: another labeled photo is moved over the first, and a copy of it appears elsewhere. The first
/// matching must not forget the place of the first photo before the second one moves a label.
@Test(arguments: [false, true], OldAnswer.allCases)
private func aLabeledPhotoInThePlaceOfALabeledOneIsFoundBeforeItsLabelMoves(
    waits: Bool, oldAnswer: OldAnswer
) async throws {
    let copies = try await CopyLibrary(waits: waits)
    let library = copies.library
    try await library.labelAndRead(original, other)
    copies.before(asking: "Library/C") {
        if oldAnswer == .ofTheFolder { $0.cacheFolderTime(of: "Library/A") }
        $0.move(other, to: original)
        $0.addFile("Library/Z/copy.jpg", size: 700, content: "b")
    }
    for _ in 1...3 {
        // A daily one would read `unread`, a twin of the original, and then its size wouldn't have to wait.
        var check = ScheduledRescan(isDaily: false)
        try await library.indexer.rescanScheduledFolders(&check)
        #expect(try library.items(original).contains { !$0.isMissing && $0.fileSize == 700 })
        // The first label follows its photo to the only copy. Once the photo is missing, `unread` is read for that.
        #expect(try library.presentWithLabel() == [copy])
        #expect(try library.missingWithLabel() == [other])
        library.clock.advance(by: 10 * minute)
    }
}

/// A check of chosen folders hasn't asked any folder before, and A isn't one of them.
@Test func aCheckOfChosenFoldersFindsALabeledPhotoInAPlaceThatItDidNotLookUp() async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    try await library.labelAndRead(original, other)
    nas.move(other, to: original)
    nas.addFile("Library/Z/copy.jpg", size: 700, content: "b")
    var check = ScheduledRescan(ofFolders: [try library.folder("Library/C").id, try library.folder("Library/Z").id])
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.items(original).contains { !$0.isMissing && $0.fileSize == 700 })
    #expect(try library.presentWithLabel() == [])
    #expect(try library.missingWithLabel() == [original, other])
}

/// After a first index, no folder has a time. Then nothing would be won, because the first label that moves would
/// have all their photos looked up.
@Test func aPhotoOfAWaitingSizeIsLookedUpIfItsFolderHasNoStoredTime() async throws {
    let copies = try await CopyLibrary(waits: true)
    let library = copies.library
    try await library.labelAndRead(original)
    let folder = try library.folder("Library/A")
    _ = try library.catalog.database.recordFolderCheck(
        folderID: folder.id, checkedAt: try #require(folder.lastCheckedAt), listedModifiedAt: nil)
    let before = copies.nas.lookups.count
    var check = ScheduledRescan(ofFolders: [try library.folder("Library/Z").id])
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(copies.nas.lookups[before...].contains(original))
}

private enum ListedFolders: CaseIterable {
    case chosen, single
}

/// These checks keep the stored time of a folder that they list, although it has another one by now. If the first
/// photo was left out there, asking the folder would have every photo in it looked up, after a wait of 45 seconds.
@Test(arguments: ListedFolders.allCases)
private func aPhotoInAFolderThatWasJustListedIsLookedUpWithoutTheOthersAndWithoutAWait(
    _ listed: ListedFolders
) async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    for number in 0..<30 { nas.addFile("Library/A/\(number).jpg", size: 10_000 + Int64(number), content: "e") }
    try await library.settle(copies)
    try library.makeNew(copy)
    try library.makeNew(unread, isRead: false)
    try await library.labelAndRead(original, other)
    nas.move(other, to: "Library/A/moved.jpg")
    let storedTime = try library.folder("Library/A").listedModifiedAt
    let before = nas.lookups.count
    switch listed {
    case .chosen:
        var check = ScheduledRescan(
            ofFolders: [try library.folder("Library/A").id, try library.folder("Library/C").id])
        try await library.indexer.rescanScheduledFolders(&check)
    case .single: _ = try await library.rescan("Library/A")
    }
    #expect(try library.folder("Library/A").listedModifiedAt == storedTime, "otherwise this shows nothing")
    #expect(storedTime != nil)
    #expect(try library.isNew(copy), "or its size didn't wait")
    #expect(nas.lookups[before...].filter { $0.hasPrefix("Library/A/") } == [original])
    #expect(library.clock.waits == [])
    #expect(try library.presentWithLabel() == ["Library/A/moved.jpg", original])
    #expect(try library.missingWithLabel() == [])
}

private enum LastPhoto: CaseIterable {
    case hasAFingerprint, cannotBeRead, isGone
}

/// The labeled photo was overwritten by one with the same size and time while its size waited, which nobody had to
/// notice. However the size stops waiting, the photo is read before anything is decided, and the label is safe.
@Test(arguments: LastPhoto.allCases)
private func aPhotoIsReadOnceItsSizeNoLongerWaits(_ last: LastPhoto) async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    try await library.labelAndRead(original)
    var check = ScheduledRescan(isDaily: false)
    nas.addFile(original, size: 500, content: "e")
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.presentWithLabel() == [original])
    check = ScheduledRescan(isDaily: false)
    switch last {
    case .hasAFingerprint: try library.saveFingerprints(unread)
    case .cannotBeRead: check.recordHashFailure(of: try library.item(unread))
    case .isGone: try library.catalog.database.markMediaItemsMissing(ids: [library.item(unread).id])
    }
    try await library.indexer.matchLeftovers(&check)
    #expect(try library.presentWithLabel() == [copy])
    #expect(try library.missingWithLabel() == [])
}

/// Before another label moves, the folder of the photo said its old time, and then the check made way. Meanwhile, the
/// size stops waiting, and another photo is saved in the place, which the folder's time doesn't show.
@Test func whatAFolderSaidDoesNotCountOnceTheSizeNoLongerWaits() async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    // With another time than the first photo, or that would be read as its twin.
    let (late, lateUnread) = ("Library/B/late.jpg", "Library/B/late unread.jpg")
    nas.addFile(plain, size: 600, content: "e")
    nas.addFile(late, size: 600, modified: 5_000, content: "e")
    nas.addFile(lateUnread, size: 600, modified: 6_000, content: "f")
    try await library.settle(copies)
    try await library.indexer.fingerprintWhatIsLeft()
    try library.makeNew(late)
    try library.makeNew(lateUnread, isRead: false)
    try await library.labelAndRead(plain, other)
    nas.move(other, to: "Library/Z/moved.jpg")
    var check = ScheduledRescan()
    let asked = nas.foldersAsked.count
    // What the first round finds out doesn't count in the next one, because it was the first to see the copy.
    for number in [2, 1] {
        try await library.indexer.goOn(with: &check, stoppingAtLookup: number, of: other, on: nas)
    }
    #expect(nas.foldersAsked[asked...].count { $0 == "Library/A" } == 3, "otherwise this shows nothing")
    #expect(try library.presentWithLabel() == [plain])

    nas.addFile(plain, size: 650, content: "c")
    try library.saveFingerprints(lateUnread)
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.presentWithLabel() == [late, "Library/Z/moved.jpg"])
    #expect(try library.missingWithLabel() == [])
}

/// A check has begun to look up all photos of a folder that has changed, and made way after the first one. Then
/// another labeled photo is moved over that one. The first round was the first to see its copy, so what it looked up
/// doesn't count in the next one. The folder isn't asked once more, because the rest of it is still to be looked up.
@Test func aPhotoInAChangedFolderIsLookedUpAgainAfterAnInterruption() async throws {
    let copies = try await CopyLibrary(waits: true, batchSize: 1)
    let (library, nas) = (copies.library, copies.nas)
    let (late, lateCopy) = ("Library/Z/1.jpg", "Library/Z/late copy.jpg")
    nas.addFile(plain, size: 600, content: "e")
    try await library.settle(copies)
    try library.makeNew(copy)
    try library.makeNew(unread, isRead: false)
    try await library.labelAndRead(original, other, late)
    nas.move(other, to: "Library/Z/moved.jpg")
    let timesAsked = Mutex(0)
    nas.setBeforeFolderTime { [nas] name in
        guard name == "Library/A", timesAsked.withLock({ $0 += 1; return $0 }) == 2 else { return }
        nas.addFile("Library/A/new.jpg", size: 650, content: "f")
    }
    var check = ScheduledRescan(isDaily: false)
    let before = nas.lookups.count
    try await library.indexer.goOn(with: &check, stoppingAtLookup: 1, of: plain, on: nas)
    #expect(nas.lookups[before...].contains(original), "otherwise this shows nothing")

    nas.move(late, to: original)
    nas.addFile(lateCopy, size: 801, content: "d")
    _ = try await library.rescan("Library/Z", policy: .folderOpen)
    try library.saveFingerprints(lateCopy)
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try !library.presentWithLabel().contains(lateCopy))
    #expect(try library.missingWithLabel().contains(late))
}

// MARK: - What is looked up

private enum Doubt: CaseIterable {
    case originalFolderChanged, copyFolderChanged, originalFolderHasNoStoredTime, copyFolderHasNoStoredTime
    case originalFolderDoesNotSay, originalFolderCannotBeAsked, copyFolderCannotBeAsked
    case originalIsLabeled, originalIsRated, originalHasAKeyword, copyIsLabeled
    case copyWasJustSaved, onlyReadsWhatIsLeft, onlyChosenFolders
}

@Test(arguments: Doubt.allCases)
private func aPhotoIsLookedUpIfItsFolderSaysTooLittle(_ doubt: Doubt) async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    let database = library.catalog.database
    func forgetTime(_ path: String) throws {
        let folder = try library.folder(path)
        _ = try database.recordFolderCheck(
            folderID: folder.id, checkedAt: try #require(folder.lastCheckedAt), listedModifiedAt: nil)
    }
    var check = ScheduledRescan()
    switch doubt {
    case .originalFolderChanged: nas.setFolderTime(5_000, of: "Library/A")
    case .copyFolderChanged: nas.setFolderTime(5_000, of: "Library/B")
    case .originalFolderHasNoStoredTime: try forgetTime("Library/A")
    case .copyFolderHasNoStoredTime: try forgetTime("Library/B")
    case .originalFolderDoesNotSay: nas.tellFolderTimes(by: nil)
    case .originalFolderCannotBeAsked: nas.failFolderTime(of: "Library/A", .permissionDenied)
    case .copyFolderCannotBeAsked: nas.failFolderTime(of: "Library/B", .permissionDenied)
    case .originalIsLabeled: try library.label(original)
    case .originalIsRated: _ = try database.setMediaItemRatings([try library.item(original)], rating: .rejected)
    case .originalHasAKeyword: try library.give("Rome", to: try library.item(original))
    case .copyIsLabeled: try library.label(copy)
    case .copyWasJustSaved:
        let folder = try library.folder("Library/B")
        let item = try library.item(copy)
        try await library.indexer.saveAgain(item, in: folder)
    case .onlyReadsWhatIsLeft: check = ScheduledRescan(readingWhatIsLeftAfter: nil)
    case .onlyChosenFolders: check = ScheduledRescan(ofFolders: [try library.folder("Library/B").id])
    }
    let before = nas.lookups.count
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(nas.lookups[before...].contains(original))
    #expect(try library.missingPaths() == [])
}

private extension CatalogIndexer {
    /// Saves a photo as it is, like a check that found it.
    func saveAgain(_ item: MediaItem, in folder: Folder) throws {
        let run = beginRun(.rescan)
        defer { endRun(run) }
        try save(
            [MediaItemDraft(unchanged: item, path: item.path, otherName: nil)], using: currentWriter(for: run))
        #expect(folder.id == item.folderID)
    }
}

// MARK: - Changes between the time and the lookup

/// It keeps its item, as if it had been moved a moment earlier.
@Test func aPhotoThatIsMovedAfterItsFolderWasAskedIsRecognized() async throws {
    let copies = try await CopyLibrary()
    let id = try copies.library.item(other).id
    copies.before(asking: "Library/Z") { $0.move(other, to: "Library/Z/moved.jpg") }
    try await copies.check()
    #expect(try copies.library.item("Library/Z/moved.jpg").id == id)
}

/// The check has made way, and the user opened the folder to which the photo was moved. That failed after
/// it had saved the photo, so the folder still has its old time in the catalog.
@Test func aPhotoThatAnInterruptedOpeningFoundIsRecognized() async throws {
    let copies = try await CopyLibrary(batchSize: 1)
    let (library, nas) = (copies.library, copies.nas)
    let id = try library.item(other).id
    var check = ScheduledRescan()
    try await library.indexer.checkChangedFolders(&check)
    library.clock.advance(by: 10 * minute)
    nas.move(other, to: "Library/Z/a.jpg")
    nas.addFile("Library/Z/b.jpg", size: 900)
    nas.setBeforeMetadata { if $0 == "Library/Z/b.jpg" { nas.setConnected(false) } }
    let error = await #expect(throws: IndexingError.self) {
        try await library.rescan("Library/Z", policy: .folderOpen)
    }
    guard case .volumeDisconnected = error else {
        Issue.record("\(String(describing: error))")
        return
    }
    nas.setBeforeMetadata(nil)
    nas.setConnected(true)
    #expect(try library.item("Library/Z/a.jpg").id != id)
    #expect(try library.folder("Library/Z").listedModifiedAt != nil, "otherwise this shows nothing")
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.item("Library/Z/a.jpg").id == id)
}

@Test(arguments: [false, true])
func photosThatSwapPlacesAfterTheirFoldersWereAskedKeepTheirLabels(isOriginalLabeled: Bool) async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    let labeled = isOriginalLabeled ? original : other
    try await library.labelAndRead(labeled)
    copies.before(asking: "Library/Z") {
        $0.move(original, to: "Library/A/swap")
        $0.move(other, to: original)
        $0.move("Library/A/swap", to: other)
    }
    try await copies.check()
    nas.setBeforeFolderTime(nil)
    // The copy is new too, so nobody can tell which one the first photo is.
    try await library.expectLabel(onlyOn: isOriginalLabeled ? "a" : "b", isKept: isOriginalLabeled, after: copies)
}

@Test func aFolderThatMovesAfterItWasAskedKeepsItsLabels() async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    nas.addFile("Library/A/red.jpg", size: 600, content: "e")
    library.clock.advance(by: 10 * minute)
    try await copies.check()
    try await library.labelAndRead("Library/A/red.jpg")
    // By then, both folders above it have said that nothing changed.
    copies.before(asking: "Library/Z") { $0.move("Library/A", to: "Library/C/A") }
    try await copies.check()
    nas.setBeforeFolderTime(nil)
    try await library.expectLabel(onlyOn: "e", after: copies)
    #expect(try library.presentWithLabel() == ["Library/C/A/red.jpg"])
    #expect(try library.presentPaths("Library/A") == [])
}

/// A folder's time doesn't show that. The label waits with the photo that is gone, or goes to a copy of it.
@Test(arguments: [false, true])
func aLabelIsNeverOnAPhotoThatWasOverwrittenInPlace(isCopyThere: Bool) async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    try await library.labelAndRead(other)
    nas.addFile(original, size: 700, modified: 5_000, content: "b")
    nas.remove(other)
    if isCopyThere { nas.addFile("Library/Z/copy.jpg", size: 700, content: "b") }
    try await copies.check()
    for path in try library.presentWithLabel() { #expect(nas.content(path) == "b", "\(path)") }
    #expect(try library.presentWithLabel() == (isCopyThere ? ["Library/Z/copy.jpg"] : []))
    try await library.expectLabel(onlyOn: "b", after: copies)
}

private extension MoveLibrary {
    /// Indexes what is new and runs a week of checks. The only label is on a photo with this content, or
    /// still on the missing one if nobody can tell which of several copies was moved.
    func expectLabel(onlyOn content: Character, isKept: Bool = false, after copies: CopyLibrary) async throws {
        clock.advance(by: 10 * minute)
        try await indexEverything()
        for _ in 1...7 {
            try await copies.check()
            for path in try presentWithLabel() { #expect(nas.content(path) == content, "\(path)") }
            clock.advance(by: 24 * 60 * minute)
        }
        try await indexer.fingerprintWhatIsLeft()
        #expect(try presentWithLabel().count == (isKept ? 0 : 1))
        #expect(try missingWithLabel().count == (isKept ? 1 : 0))
        for path in try presentWithLabel() { #expect(nas.content(path) == content, "\(path)") }
    }
}

// MARK: - Before a label moves

/// The labeled photo took the place of one that wasn't looked up. So there are two files like it, and nobody
/// knows which one it is.
@Test func aPhotoInThePlaceOfOneThatWasNotLookedUpIsFoundBeforeALabelMoves() async throws {
    let copies = try await CopyLibrary(waits: true)
    let library = copies.library
    try await library.labelAndRead(other)
    copies.before(asking: "Library/C") {
        $0.move(other, to: original)
        $0.addFile("Library/Z/copy.jpg", size: 700, content: "b")
    }
    try await copies.check()
    #expect(try library.item(original).fileSize == 700)
    #expect(try library.presentWithLabel() == [])
    #expect(try library.missingWithLabel() == [other])
}

/// The same, but the Mac still knows the old time of the folder from a moment before the change, for example
/// because Finder has just asked for it. The other folders already say their new ones.
@Test func aPhotoIsFoundBeforeALabelMovesAlsoIfTheMacStillSaysTheOldTimeOfItsFolder() async throws {
    let copies = try await CopyLibrary(waits: true)
    let library = copies.library
    try await library.labelAndRead(other)
    copies.before(asking: "Library/C") {
        $0.cacheFolderTime(of: "Library/A")
        $0.move(other, to: original)
        $0.addFile("Library/Z/copy.jpg", size: 700, content: "b")
    }
    try await copies.check()
    #expect(try library.item(original).fileSize == 700)
    #expect(try library.presentWithLabel() == [])
    #expect(try library.missingWithLabel() == [other])
}

/// The same with a photo that is like no new one, so nothing would have looked it up. But its folder is asked
/// once more because of another photo, and then says that something in it has changed.
@Test func aPhotoInThePlaceOfAnyOtherInAChangedFolderIsFoundBeforeALabelMoves() async throws {
    let copies = try await CopyLibrary(waits: true)
    let library = copies.library
    copies.nas.addFile(plain, size: 600, content: "e")
    // The first check finds it, and the second one stores the time of its folder.
    for _ in 1...2 {
        library.clock.advance(by: 10 * minute)
        try await copies.check()
    }
    try library.makeNew(copy)
    try library.makeNew(unread, isRead: false)
    library.clock.advance(by: 10 * minute)
    try await library.labelAndRead(other)
    copies.before(asking: "Library/C") {
        $0.move(other, to: plain)
        $0.addFile("Library/Z/copy.jpg", size: 700, content: "b")
    }
    try await copies.check()
    #expect(try library.item(plain).fileSize == 700)
    #expect(try library.presentWithLabel() == [])
    #expect(try library.missingWithLabel() == [other])
}

/// A label is about to move, so the folders of the photos that weren't looked up are asked once more. Between
/// two of them, another labeled photo takes the place of one in the first, and a copy of it that of one in the
/// second. So only the second folder shows that this photo is gone, and the first was asked too early for it.
///
/// The next round must look there also if the copy in B is done by then (`waits` is false). For that, the
/// first label has to be about to move already in the first matching, before any folder is listed. So the user
/// has opened both folders, and no folder seems to have changed, or the label would wait for that: another
/// program has set the times of these two back.
///
/// The place can also be that of a photo like no new one, which only its folder's new time shows.
@Test(arguments: [false, true], [original, plain])
func aLabeledPhotoThatIsFoundWhileFoldersAreAskedAgainWaitsUntilAllWereAskedOnceMore(
    waits: Bool, place: String
) async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    let (second, late) = ("Library/Other/second.jpg", "Library/Z/1.jpg")
    nas.addFile(second, size: 500, content: "a")
    nas.addFile(plain, size: 600, content: "e")
    if waits { nas.addFile(unread, size: 500, content: "c") }
    // The first check finds them, and the second one stores the times of their folders.
    for _ in 1...2 {
        library.clock.advance(by: 10 * minute)
        try await copies.check()
    }
    try library.makeNew(copy)
    if waits { try library.makeNew(unread, isRead: false) }
    try await library.labelAndRead(other, late)
    library.clock.advance(by: 10 * minute)
    nas.move(other, to: "Library/Z/moved.jpg")
    if !waits {
        for folder in ["Library/C", "Library/Z"] {
            _ = try await library.rescan(folder, policy: .folderOpen)
            nas.setFolderTime(5_000, of: folder)
        }
    }
    let timesAsked = Mutex(0)
    nas.setBeforeFolderTime { [nas] name in
        guard name == "Library/Other", timesAsked.withLock({ $0 += 1; return $0 }) == 2 else { return }
        nas.addFile("Library/Other/arriving", size: 801, content: "d")
        nas.move("Library/Other/arriving", to: second)
        nas.move(late, to: place)
    }
    try await copies.check()
    #expect(timesAsked.withLock { $0 } >= 2, "otherwise this shows nothing")
    #expect(try library.item(place).fileSize == 801)
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
    #expect(try library.missingWithLabel() == [late])
}

/// Another computer keeps deleting photos from a folder that a check asks once more. Each one is found gone only
/// after the folder was asked. That mustn't hold up the label, nor have all photos looked up again and again.
@Test func aLabelMovesWhilePhotosKeepLeavingAFolderThatIsAskedAgain() async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    let photoCount = 200
    for number in 0..<photoCount { nas.addFile("Library/A/\(number).jpg", size: 10_000 + Int64(number), content: "e") }
    nas.addFile(unread, size: 500, content: "c")
    try await library.settle(copies)
    try library.makeNew(copy)
    try library.makeNew(unread, isRead: false)
    try await library.labelAndRead(other)
    nas.move(other, to: "Library/Z/moved.jpg")
    let timesAsked = Mutex(0)
    nas.setBeforeFolderTime { [nas] name in
        guard name == "Library/A" else { return }
        let count = timesAsked.withLock { $0 += 1; return $0 }
        // It has to end some time also if the label never moves.
        if count > 1, count < 15 { nas.remove("Library/A/\(count).jpg") }
    }
    let lookups = try await copies.check()
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
    #expect(timesAsked.withLock { $0 } <= 4, "at first, and in three rounds")
    #expect(lookups.count { $0.hasPrefix("Library/A/") } < 4 * photoCount)
}

/// A photo that is gone has the check look up photos instead of believing their folders. Right after a folder
/// was asked, a labeled photo takes the place of one in it that is like no new one, and a copy of it that of one
/// in the next folder. So nothing has shown the first of the two yet.
@Test func aLabeledPhotoThatIsFoundLateWaitsAlsoWhenPhotosAreLookedUpInsteadOfAskingFolders() async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    let (second, leaving, late) = ("Library/Other/second.jpg", "Library/Other/leaving.jpg", "Library/Z/1.jpg")
    nas.addFile(second, size: 500, content: "a")
    nas.addFile(leaving, size: 650, content: "f")
    nas.addFile(plain, size: 600, content: "e")
    nas.addFile(unread, size: 500, content: "c")
    try await library.settle(copies)
    try library.makeNew(copy)
    try library.makeNew(unread, isRead: false)
    try await library.labelAndRead(other, late)
    nas.move(other, to: "Library/Z/moved.jpg")
    let timesAsked = Mutex(0)
    nas.setBeforeFolderTime { [nas] name in
        guard name == "Library/Other" else { return }
        switch timesAsked.withLock({ $0 += 1; return $0 }) {
        case 2: nas.remove(leaving)
        case 3:
            nas.addFile("Library/Other/arriving", size: 801, content: "d")
            nas.move("Library/Other/arriving", to: second)
            nas.move(late, to: plain)
        default: break
        }
    }
    try await copies.check()
    #expect(timesAsked.withLock { $0 } >= 3, "otherwise this shows nothing")
    #expect(try library.item(plain).fileSize == 801)
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
    #expect(try library.missingWithLabel() == [late])
}

/// The folder says its new time, but the Mac still knows the old size and time of the file in it.
@Test func aPhotoIsFoundBeforeALabelMovesAlsoIfTheMacStillSaysWhatWasInItsPlace() async throws {
    let copies = try await CopyLibrary(waits: true)
    let library = copies.library
    try await library.labelAndRead(other)
    copies.before(asking: "Library/C") { nas in
        #expect(throws: Never.self) { try nas.cacheLookup(of: original) }
        nas.move(other, to: original)
        nas.addFile("Library/Z/copy.jpg", size: 700, content: "b")
    }
    try await copies.check()
    #expect(try library.item(original).fileSize == 700)
    #expect(try library.presentWithLabel() == [])
    #expect(try library.missingWithLabel() == [other])
}

// MARK: - Places that can't be looked up

private enum Answer: CaseIterable {
    case refused, withoutSize
}

/// The labeled photo is in the place of another one, and just then nobody can say what is there. Its size isn't
/// known either, so any label can belong there (issue #1274).
@Test(arguments: Answer.allCases)
private func aLabelWaitsIfAPlaceThatItsPhotoMayHaveTakenCannotBeLookedUp(_ answer: Answer) async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    try await library.labelAndRead(other)
    copies.before(asking: "Library/C") {
        $0.move(other, to: original)
        $0.addFile("Library/Z/copy.jpg", size: 700, content: "b")
        switch answer {
        case .refused: $0.failLookup(of: original, .permissionDenied)
        case .withoutSize: $0.setUnknownDetail(.size, of: original)
        }
    }
    try await copies.check()
    #expect(try library.presentWithLabel() == [])
    #expect(try library.missingWithLabel() == [other])
    #expect(try library.isNew("Library/Z/copy.jpg"), "or the next check would take the other one for the moved photo")

    nas.failLookup(of: original, nil)
    nas.setUnknownDetail(nil, of: original)
    library.clock.advance(by: 10 * minute)
    try await copies.check()
    #expect(try library.item(original).fileSize == 700)
    #expect(try library.presentWithLabel() == [])
    #expect(try library.missingWithLabel() == [other])
}

/// Any of the three can be the labeled photo, also once only the third is left to compare (issue #1335).
@Test func aLabelWaitsForAPlaceAlsoIfItsPhotoHasSeveralNewCopies() async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    let newCopies = ["Library/Z/copy 1.jpg", "Library/Z/copy 2.jpg"]
    try await library.labelAndRead(other)
    copies.before(asking: "Library/C") {
        $0.move(other, to: original)
        for name in newCopies { $0.addFile(name, size: 700, content: "b") }
        $0.failLookup(of: original, .permissionDenied)
    }
    try await copies.check()
    #expect(try library.missingWithLabel() == [other])
    for name in newCopies { #expect(try library.isNew(name), "or the next check would leave it out") }

    nas.failLookup(of: original, nil)
    for _ in 1...2 {
        library.clock.advance(by: 10 * minute)
        try await copies.check()
        #expect(try library.item(original).fileSize == 700)
        #expect(try library.presentWithLabel() == [])
        #expect(try library.missingWithLabel() == [other])
    }
    for name in newCopies + [original] { #expect(try !library.isNew(name)) }
}

/// Minutes after the check, chidori reads the photos that are left. The other photo is like no new one, so
/// that doesn't look up its place once more, and nobody knows yet what is there.
@Test func aLabelStillWaitsForAPlaceWhileTheRestIsRead() async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    nas.addFile(plain, size: 600, content: "e")
    nas.addFile(unread, size: 500, content: "c")
    try await library.settle(copies)
    try library.makeNew(copy)
    try library.makeNew(unread, isRead: false)
    try await library.labelAndRead(other)
    copies.before(asking: "Library/C") {
        $0.move(other, to: plain)
        $0.addFile("Library/Z/copy.jpg", size: 700, content: "b")
        $0.failLookup(of: plain, .permissionDenied)
    }
    var check = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.missingWithLabel() == [other])

    nas.failLookup(of: plain, nil)
    for _ in 1...2 {
        check = ScheduledRescan(readingWhatIsLeftAfter: check)
        try await library.indexer.rescanScheduledFolders(&check)
        #expect(try library.missingWithLabel() == [other])
    }
    library.clock.advance(by: 10 * minute)
    try await copies.check()
    #expect(try library.item(plain).fileSize == 700)
    #expect(try library.missingWithLabel() == [other])
}

/// Nothing is there at first, and the lookup that has to confirm that is refused.
@Test func aLabelWaitsIfAPhotoMayBeGone() async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    try await library.labelAndRead(original, other)
    nas.move(other, to: "Library/Z/moved.jpg")
    nas.remove(original)
    let lookups = Mutex(0)
    nas.setBeforeLookup { [nas] name in
        guard name == original else { return }
        nas.failLookup(of: original, lookups.withLock { $0 += 1; return $0 } % 2 == 0 ? .ioFailure(5) : nil)
    }
    // Only matching looks it up, and not the listing of its folder.
    nas.rememberFolderTime(try library.folder("Library/A").listedModifiedAt, of: "Library/A")
    try await copies.check()
    #expect(lookups.withLock { $0 } > 1, "otherwise this shows nothing")
    #expect(try library.missingWithLabel() == [other])

    nas.setBeforeLookup(nil)
    nas.failLookup(of: original, nil)
    library.clock.advance(by: 10 * minute)
    try await copies.check()
    #expect(try library.labels("Library/Z/moved.jpg") == [.red])
}

/// Two photos have a label and a new copy each, so a check looks up their places, and the NAS refuses that for some.
/// The copies of those stay new.
private func makeLibraryWithRefusedPlaces(_ places: String...) async throws -> CopyLibrary {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    nas.addFile(second, size: 650, content: "f")
    nas.addFile("Library/B/second.jpg", size: 650, content: "f")
    try await library.settle(copies)
    try library.makeNew(copy)
    try library.makeNew("Library/B/second.jpg")
    try await library.labelAndRead(original, second, other, "Library/Z/1.jpg")
    for place in places { nas.failLookup(of: place, .permissionDenied) }
    return copies
}

/// It is like a new one too, and has another size.
private let second = "Library/A/second.jpg"

@Test func aPlaceThatCanNeverBeLookedUpHoldsUpLabelsOnlyInOneCheck() async throws {
    let copies = try await makeLibraryWithRefusedPlaces(original)
    let (library, nas) = (copies.library, copies.nas)
    let unlabeledID = try library.item("Library/Z/2.jpg").id
    nas.move(other, to: "Library/Z/moved.jpg")
    nas.move("Library/Z/2.jpg", to: "Library/C/2.jpg")
    try await copies.check()
    #expect(try library.missingWithLabel() == [other])
    #expect(try library.item("Library/C/2.jpg").id == unlabeledID, "nothing can end on the wrong photo then")

    library.clock.advance(by: 10 * minute)
    try await copies.check()
    #expect(try library.missingWithLabel() == [])
    #expect(try library.labels("Library/Z/moved.jpg") == [.red])

    nas.move("Library/Z/1.jpg", to: "Library/C/1.jpg")
    library.clock.advance(by: 10 * minute)
    try await copies.check()
    #expect(try library.missingWithLabel() == [])
    #expect(try library.labels("Library/C/1.jpg") == [.red])
}

/// Whether the NAS refuses to look up a photo or to read it, for good.
private enum Problem: CaseIterable {
    case cannotBeLookedUp, cannotBeRead
}

/// Another labeled photo of the same size moves. Only the new copy of the first one waits as long as that lasts,
/// because it can be the same photo.
@Test(arguments: Problem.allCases)
private func aPhotoThatIsNeverFoundOutHoldsUpNoOtherOfItsSizeForGood(_ problem: Problem) async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    let (moving, new) = ("Library/C/moving.jpg", "Library/Z/new.jpg")
    nas.addFile(moving, size: 500, modified: 3_000, content: "c")
    // With the size and time of the first. So its label rests on reading it.
    nas.addFile("Library/Other/twin.jpg", size: 500, content: "e")
    try await library.settle(copies)
    try await library.indexer.fingerprintWhatIsLeft()
    try library.makeNew(copy)
    try await library.labelAndRead(original, moving)
    switch problem {
    case .cannotBeLookedUp: nas.failLookup(of: original, .permissionDenied)
    case .cannotBeRead: nas.setBeforeHash { if $0 == original { throw ContentHashingError.permissionDenied } }
    }
    nas.move(moving, to: new)
    for _ in 1...2 {
        library.clock.advance(by: 10 * minute)
        try await copies.check()
        try await library.indexer.fingerprintWhatIsLeft()
    }
    #expect(try library.labels(new) == [.red])
    #expect(try library.missingWithLabel() == [])
    #expect(try library.labels(original) == [.red])
    #expect(try library.isNew(copy))
}

/// In a big library, each check can have a place that it can't look up, and always another one.
@Test func aLabelWaitsForPlacesOnlyInOneCheck() async throws {
    let copies = try await makeLibraryWithRefusedPlaces(original)
    let (library, nas) = (copies.library, copies.nas)
    nas.move(other, to: "Library/Z/moved.jpg")
    try await copies.check()
    #expect(try library.missingWithLabel() == [other])

    nas.failLookup(of: original, nil)
    nas.failLookup(of: second, .permissionDenied)
    try library.makeNew("Library/B/second.jpg")
    library.clock.advance(by: 10 * minute)
    #expect(try await copies.check().contains(second), "otherwise this shows nothing")
    #expect(try library.missingWithLabel() == [])
    #expect(try library.labels("Library/Z/moved.jpg") == [.red])

    // Another label still waits for the second place, and for the first once that fails anew.
    for (place, name) in [(second, "1.jpg"), (original, "3.jpg")] {
        nas.failLookup(of: second, place == second ? .permissionDenied : nil)
        nas.failLookup(of: original, place == original ? .permissionDenied : nil)
        try library.makeNew(place == second ? "Library/B/second.jpg" : copy)
        if name != "1.jpg" { try await library.labelAndRead("Library/Z/\(name)") }
        nas.move("Library/Z/\(name)", to: "Library/C/\(name)")
        library.clock.advance(by: 10 * minute)
        try await copies.check()
        #expect(try library.missingWithLabel().contains("Library/Z/\(name)"), "\(place)")
    }
}

@Test func aLabelStillWaitsForAPlaceAfterAnOutage() async throws {
    let copies = try await makeLibraryWithRefusedPlaces(original)
    let (library, nas) = (copies.library, copies.nas)
    nas.move(other, to: "Library/Z/moved.jpg")
    let start = library.clock.nowMilliseconds()
    var check = ScheduledRescan(goingOnSince: start)
    try await library.indexer.checkChangedFolders(&check)
    #expect(try library.missingWithLabel() == [other])
    nas.setConnected(false)
    await #expect(throws: IndexingError.self) { try await library.indexer.rescanScheduledFolders(&check) }
    nas.setConnected(true)

    check = ScheduledRescan(goingOnSince: start, with: check)
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.missingWithLabel() == [other])

    library.clock.advance(by: 10 * minute)
    try await copies.check()
    #expect(try library.labels("Library/Z/moved.jpg") == [.red])
}

/// Whether a check finds the photo in its old place, or only somebody who opens its folder. Then the folder is opened
/// once more after it left again, so no check ever sees it there.
@Test(arguments: [false, true])
func aLabelWaitsForAPlaceAgainOnceItsPhotoWasFound(byOpening: Bool) async throws {
    let copies = try await makeLibraryWithRefusedPlaces(original)
    let (library, nas) = (copies.library, copies.nas)
    nas.move(other, to: "Library/Z/moved.jpg")
    try await copies.check()
    #expect(try library.missingWithLabel() == [other])

    nas.move("Library/Z/moved.jpg", to: other)
    for folder in ["Library/Z", "Library/C"] { _ = try await library.rescan(folder, policy: .folderOpen) }
    #expect(try library.presentWithLabel().contains(other))
    library.clock.advance(by: 10 * minute)
    if !byOpening { try await copies.check() }

    nas.failLookup(of: original, nil)
    nas.failLookup(of: second, .permissionDenied)
    try library.makeNew("Library/B/second.jpg")
    nas.move(other, to: "Library/Z/again.jpg")
    if byOpening { _ = try await library.rescan("Library/C", policy: .folderOpen) }
    library.clock.advance(by: 10 * minute)
    #expect(try await copies.check().contains(second), "otherwise this shows nothing")
    #expect(try library.missingWithLabel() == [other])

    library.clock.advance(by: 10 * minute)
    try await copies.check()
    #expect(try library.missingWithLabel() == [])
    #expect(try library.labels("Library/Z/again.jpg") == [.red])
}

/// It is stopped while it reads a twin of the labeled photo, right after that began to wait.
@Test func aStoppedCheckDoesNotUseUpTheOneInWhichALabelWaits() async throws {
    let copies = try await makeLibraryWithRefusedPlaces(original)
    let (library, nas) = (copies.library, copies.nas)
    let twin = "Library/Other/twin.jpg"
    nas.addFile(twin, size: 700, content: "e")
    try await library.settle(copies)
    try await library.indexer.fingerprintWhatIsLeft()
    try library.makeNew(copy)
    library.clock.advance(by: 10 * minute)
    nas.move(other, to: "Library/Z/moved.jpg")
    let isStopped = Mutex(false)
    nas.setBeforeHash { name in
        guard name == twin else { return }
        isStopped.withLock { $0 = true }
        throw CancellationError()
    }
    await #expect(throws: CancellationError.self) { try await copies.check() }
    nas.setBeforeHash(nil)
    #expect(isStopped.withLock { $0 }, "otherwise this shows nothing")
    #expect(try library.missingWithLabel() == [other])

    library.clock.advance(by: 10 * minute)
    try await copies.check()
    #expect(try library.missingWithLabel() == [other])
    library.clock.advance(by: 10 * minute)
    try await copies.check()
    #expect(try library.labels("Library/Z/moved.jpg") == [.red])
}

/// A check matches several times. Before a label moves, it asks the folders of the photos that it didn't look up
/// once more, but not each time for one that waits anyway.
@Test(arguments: [false, true])
func foldersAreAskedAgainOnlyOnceForALabelThatWaits(hasSeveralCopies: Bool) async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    nas.addFile(second, size: 650, content: "f")
    nas.addFile("Library/B/second.jpg", size: 650, content: "f")
    try await library.settle(copies)
    try library.makeNew(copy)
    try library.makeNew(unread, isRead: false)
    try library.makeNew("Library/B/second.jpg")
    try await library.labelAndRead(second, other)
    nas.failLookup(of: second, .permissionDenied)
    nas.move(other, to: "Library/Z/moved.jpg")
    if hasSeveralCopies { nas.addFile("Library/Z/copy.jpg", size: 700, content: "b") }
    let asked = nas.foldersAsked.count
    #expect(try await copies.check().count { $0 == second } > 2, "it matched several times")
    #expect(try library.missingWithLabel() == [other])
    #expect(nas.foldersAsked[asked...].count { $0 == "Library/A" } == 2)
}

/// The place has a larger file, so it is looked up only after the label was left out.
@Test func aLabelFollowsOnceItsPlaceCanBeLookedUpInTheSameCheck() async throws {
    let copies = try await CopyLibrary(batchSize: 1)
    let (library, nas) = (copies.library, copies.nas)
    let place = "Library/A/large.jpg"
    nas.addFile(place, size: 900, content: "f")
    nas.addFile("Library/B/large.jpg", size: 900, content: "f")
    try await library.settle(copies)
    try await library.indexer.fingerprintWhatIsLeft()
    try library.makeNew("Library/B/large.jpg")
    try await library.labelAndRead(place, other)
    nas.failLookup(of: place, .permissionDenied)
    nas.move(other, to: "Library/Z/moved.jpg")
    var check = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.missingWithLabel() == [other])

    nas.failLookup(of: place, nil)
    check = ScheduledRescan(readingWhatIsLeftAfter: check)
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.labels("Library/Z/moved.jpg") == [.red])
}

// MARK: - Waiting until the Mac's cache is over

/// A library in which a labeled photo has moved and the copy still waits, so that a check has to wait.
private func makeLibraryWithMovedLabel() async throws -> CopyLibrary {
    let copies = try await CopyLibrary(waits: true)
    try await copies.library.labelAndRead(other)
    copies.nas.move(other, to: "Library/Z/moved.jpg")
    return copies
}

@Test func aCheckWaits45SecondsBeforeALabelMovesAndGivesWayEachSecond() async throws {
    let copies = try await makeLibraryWithMovedLabel()
    let (library, nas) = (copies.library, copies.nas)
    let askedAfter = Mutex<[Duration]>([])
    let clock = library.clock
    nas.setBeforeFolderTime { name in
        if name == "Library/A" { askedAfter.withLock { $0.append(clock.waits.reduce(.zero, +)) } }
    }
    try await copies.check()
    #expect(askedAfter.withLock { $0 } == [.zero, .seconds(45)])
    #expect(clock.waits.allSatisfy { $0 <= .seconds(1) })
    #expect(clock.waits.reduce(.zero, +) == .seconds(45), "once for a check")
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
}

/// The new photo is there for longer already when the check finds out that the labeled one is gone. The time
/// counts from the later of the two.
@Test func aCheckWaitsFromWhenItFoundTheLabeledPhotoGone() async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    let clock = library.clock
    try await library.labelAndRead(other)
    // So only looking it up shows that it is gone, which takes long here.
    nas.rememberFolderTime(nas.folderTime("Library/C"), of: "Library/C")
    nas.move(other, to: "Library/Z/moved.jpg")
    let once = Once()
    nas.setBeforeLookup { name in
        if name == other { once { clock.advance(bySeconds: 20) } }
    }
    try await copies.check()
    #expect(clock.waits.reduce(.zero, +) == .seconds(45))
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
}

/// While the check makes way, the user opens a folder that was deleted. Each photo in it has left its place, so
/// it can be in the place of any other, and the time counts from then.
@Test func aCheckWaitsAnewOnceADeletedFolderWentMissing() async throws {
    let copies = try await makeLibraryWithMovedLabel()
    let library = copies.library
    let clock = library.clock
    let deleted = try library.folder("Library/Other")
    let running = Mutex<Task<ScheduledRescan, Never>?>(nil)
    clock.setBeforeWaiting { if clock.waits.count == 10 { running.withLock { $0?.cancel() } } }
    let task = running.withLock { running in
        let new = Task {
            var check = ScheduledRescan()
            await #expect(throws: CancellationError.self) {
                try await library.indexer.rescanScheduledFolders(&check)
            }
            return check
        }
        running = new
        return new
    }
    var check = await task.value

    copies.nas.remove("Library/Other")
    _ = try await library.indexer.rescanFolder(deleted.id, policy: .folderOpen)
    #expect(try library.folder("Library/Other").isMissing)
    try await library.indexer.rescanScheduledFolders(&check)

    #expect(clock.waits.reduce(.zero, +) == .seconds(10 + 45))
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
}

@Test func aCheckThatLookedUpEverythingDoesNotWait() async throws {
    let copies = try await CopyLibrary()
    let library = copies.library
    try await library.labelAndRead(other)
    copies.nas.move(other, to: "Library/Z/moved.jpg")
    try await copies.check()
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
    #expect(library.clock.waits == [])
}

@Test func aCheckWithoutAMovedLabelDoesNotWait() async throws {
    let copies = try await CopyLibrary(waits: true)
    copies.nas.move(other, to: "Library/Z/moved.jpg")
    try await copies.check()
    #expect(copies.library.clock.waits == [])
}

/// The user opens a folder every few seconds, so the check never has 45 seconds in one go.
@Test func aCheckThatIsInterruptedWhileItWaitsGoesOnWaitingWhereItWas() async throws {
    let copies = try await makeLibraryWithMovedLabel()
    let library = copies.library
    let clock = library.clock
    var check = ScheduledRescan()
    var parts = 0
    var isDone = false
    while !isDone, parts < 20 {
        parts += 1
        let running = Mutex<Task<(ScheduledRescan, Bool), Never>?>(nil)
        let before = clock.waits.count
        clock.setBeforeWaiting { if clock.waits.count == before + 4 { running.withLock { $0?.cancel() } } }
        let task = running.withLock { running in
            let new = Task { [check] in
                var check = check
                do {
                    try await library.indexer.rescanScheduledFolders(&check)
                    return (check, true)
                } catch {
                    #expect(error is CancellationError)
                    return (check, false)
                }
            }
            running = new
            return new
        }
        (check, isDone) = await task.value
    }
    #expect(isDone)
    #expect(parts == 12, "eleven of 4 seconds, and the last one")
    #expect(clock.waits.reduce(.zero, +) == .seconds(45))
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
}

/// The same while it looks up all photos of a folder that has changed.
@Test func aCheckThatIsInterruptedInALargeChangedFolderGetsOn() async throws {
    let copies = try await CopyLibrary(batchSize: 2)
    let (library, nas) = (copies.library, copies.nas)
    for number in 0..<60 { nas.addFile("Library/A/\(number).jpg", size: 10_000 + Int64(number), content: "e") }
    nas.addFile(unread, size: 500, content: "c")
    try await library.settle(copies)
    try library.makeNew(copy)
    try library.makeNew(unread, isRead: false)
    try await library.labelAndRead(other)
    copies.before(asking: "Library/C") {
        $0.move(other, to: "Library/A/59.jpg")
        $0.addFile("Library/Z/copy.jpg", size: 700, content: "b")
    }
    var check = ScheduledRescan()
    var parts = 0
    var isDone = false
    while !isDone, parts < 12 {
        parts += 1
        let running = Mutex<Task<(ScheduledRescan, Bool), Never>?>(nil)
        let lookups = Mutex(0)
        nas.setBeforeLookup { _ in
            if lookups.withLock({ $0 += 1; return $0 }) == 20 { running.withLock { $0?.cancel() } }
        }
        let task = running.withLock { running in
            let new = Task { [check] in
                var check = check
                do {
                    try await library.indexer.rescanScheduledFolders(&check)
                    return (check, true)
                } catch {
                    #expect(error is CancellationError)
                    return (check, false)
                }
            }
            running = new
            return new
        }
        (check, isDone) = await task.value
    }
    #expect(parts > 2, "otherwise this shows nothing")
    #expect(isDone)
    #expect(try library.item("Library/A/59.jpg").fileSize == 700)
    #expect(try library.presentWithLabel() == [])
    #expect(try library.missingWithLabel() == [other])
}

/// Nobody canceled the check, as when two calls arrive in any order. It must notice by itself.
@Test func openingAFolderDoesNotWaitForTheMacsCache() async throws {
    let copies = try await makeLibraryWithMovedLabel()
    let library = copies.library
    let clock = library.clock
    let opened = Mutex(false)
    clock.setBeforeWaiting {
        guard clock.waits.count == 2, opened.withLock({ !$0 }) else { return }
        opened.withLock { $0 = true }
        await #expect(throws: Never.self) { try await library.rescan("Library/B", policy: .folderOpen) }
    }
    await #expect(throws: CancellationError.self) { try await copies.check() }
    #expect(opened.withLock { $0 })
    #expect(clock.waits.count == 3, "it ends with the second in which the folder was opened")
    #expect(try library.presentWithLabel() == [])
}

@Test func theWaitEndsWhenTheVolumeIsUnmounted() async throws {
    let copies = try await makeLibraryWithMovedLabel()
    let (library, nas) = (copies.library, copies.nas)
    let clock = library.clock
    clock.setBeforeWaiting { if clock.waits.count == 2 { nas.setMounted(false) } }
    let error = await #expect(throws: IndexingError.self) { try await copies.check() }
    guard case .volumeDisconnected = error else {
        Issue.record("\(String(describing: error))")
        return
    }
    #expect(clock.waits.count == 3)
    #expect(try library.missingPaths() == [other])
    nas.setMounted(true)
    clock.setBeforeWaiting(nil)
    try await copies.check()
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
}

// MARK: - Waiting until the changed folders are listed

/// The labeled photo took the place of one that has a label itself, so the check looks that place up right
/// away. By then it knows that Z has changed, but not yet that a copy is there. Found by the random test with
/// seed 681.
@Test func aLabelWaitsForACopyInAFolderThatHasChangedAndIsNotListedYet() async throws {
    let copies = try await CopyLibrary()
    let library = copies.library
    try await library.labelAndRead(original, other)
    copies.before(asking: "Library/Z") {
        $0.move(other, to: original)
        $0.addFile("Library/Z/copy.jpg", size: 700, content: "b")
    }
    try await copies.check()
    #expect(try library.item(original).fileSize == 700)
    #expect(try library.item("Library/Z/copy.jpg").fileSize == 700)
    // The other label follows the content of its photo to the only copy of that.
    #expect(try library.presentWithLabel() == [copy])
    #expect(try library.missingWithLabel() == [other])
}

/// Two photos moved from C to Z, one of them with a label, and the user has opened both folders. So everything is
/// known, but the next check has still to list both, because they changed. `Library/Other` comes after them.
private func makeLibraryWithLeftovers() async throws -> CopyLibrary {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    nas.addFile("Library/C/plain.jpg", size: 600, content: "e")
    try await library.settle(copies)
    try await library.labelAndRead(other)
    nas.move(other, to: "Library/Z/moved.jpg")
    nas.move("Library/C/plain.jpg", to: "Library/Z/plain.jpg")
    for folder in ["Library/C", "Library/Z"] { _ = try await library.rescan(folder, policy: .folderOpen) }
    try library.saveFingerprints("Library/Z/moved.jpg", "Library/Z/plain.jpg")
    let later = try library.folder("Library/Other")
    _ = try library.catalog.database.recordFolderCheck(
        folderID: later.id, checkedAt: try #require(later.lastCheckedAt), listedModifiedAt: nil)
    return copies
}

@Test func onlyALabelWaitsUntilTheChangedFoldersAreListed() async throws {
    let copies = try await makeLibraryWithLeftovers()
    let library = copies.library
    var check = ScheduledRescan()
    try await library.indexer.matchLeftovers(&check)
    #expect(try library.missingPaths() == [other], "the photo without a label is recognized at once")
    #expect(try library.presentWithLabel() == [])
    // Before the other folders, which can take hours.
    try await library.indexer.checkChangedFolders(&check)
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
}

private enum ListingProblem: CaseIterable {
    case folderIsUnreadable, folderIsGone, folderWasListedMeanwhile
}

/// However the listing of a changed folder ends, the label doesn't wait for good.
@Test(arguments: ListingProblem.allCases)
private func aLabelMovesAlsoIfAChangedFolderCannotBeListed(_ problem: ListingProblem) async throws {
    let copies = try await makeLibraryWithLeftovers()
    let (library, nas) = (copies.library, copies.nas)
    nas.setFolderTime(5_000, of: "Library/B")
    var check = ScheduledRescan()
    try await library.indexer.matchLeftovers(&check)
    #expect(try library.presentWithLabel() == [])
    switch problem {
    case .folderIsUnreadable: nas.failListing(of: "Library/B", .permissionDenied)
    case .folderIsGone: nas.remove("Library/B")
    case .folderWasListedMeanwhile:
        // So nothing is left to list, as when a check makes way right after the last folder.
        for folder in ["Library/B", "Library/C", "Library/Z"] {
            check.checkedFolderIDs.insert(try library.folder(folder).id)
        }
    }
    try await library.indexer.checkChangedFolders(&check)
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
}

private enum EndOfPart: CaseIterable {
    case makesWay, losesTheNAS, quits
}

/// The check ends while it lists the first of two changed folders. What goes on with it still knows, or finds out
/// again, that they have to be listed first. Then the label moves.
@Test(arguments: EndOfPart.allCases)
private func aLabelStillWaitsForTheChangedFoldersAfterAnInterruption(_ interruption: EndOfPart) async throws {
    let copies = try await makeLibraryWithLeftovers()
    let nas = copies.nas
    var library = copies.library
    let start = library.clock.nowMilliseconds()
    var check = ScheduledRescan()
    try await library.indexer.matchLeftovers(&check)
    let running = Mutex<Task<ScheduledRescan, Never>?>(nil)
    nas.setAfterListing { [nas] _ in
        if interruption == .losesTheNAS { nas.setConnected(false) } else { running.withLock { $0?.cancel() } }
    }
    let task = running.withLock { running in
        let new = Task { [check, indexer = library.indexer] in
            var check = check
            if interruption == .losesTheNAS {
                let error = await #expect(throws: IndexingError.self) { try await indexer.checkChangedFolders(&check) }
                guard case .volumeDisconnected = error else {
                    Issue.record("\(String(describing: error))")
                    return check
                }
            } else {
                await #expect(throws: CancellationError.self) { try await indexer.checkChangedFolders(&check) }
            }
            return check
        }
        running = new
        return new
    }
    check = await task.value
    nas.setAfterListing(nil)
    nas.setConnected(true)
    #expect(try library.presentWithLabel() == [])
    switch interruption {
    case .makesWay:
        // A new photo in an opened folder has the next part match before it goes on listing.
        nas.addFile("Library/B/new.jpg", size: 900, content: "f")
        _ = try await library.rescan("Library/B", policy: .folderOpen)
    case .losesTheNAS: check = ScheduledRescan(goingOnSince: start, with: check)
    case .quits:
        library = try library.reopened(reader: NASReader(maxReads: 1))
        check = ScheduledRescan(goingOnSince: start)
    }
    try await library.indexer.matchLeftovers(&check)
    #expect(try library.presentWithLabel() == [])
    try await library.indexer.checkChangedFolders(&check)
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
}

/// A folder that came back is listed at once and asked for its time only by the next part of the check. That is a
/// new time, but nothing is left to list, so the library isn't compared once more than needed.
@Test func aFolderThatIsListedAlreadyHoldsUpNothing() async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    nas.remove("Library/C")
    try await library.settle(copies)
    // So each matching looks it up once, and the copy stays new.
    try await library.labelAndRead(original)
    try library.makeNew(copy)
    nas.failLookup(of: original, .permissionDenied)
    #expect(try library.folder("Library/C").isMissing)
    let later = try library.folder("Library/Other")
    _ = try library.catalog.database.recordFolderCheck(
        folderID: later.id, checkedAt: try #require(later.lastCheckedAt), listedModifiedAt: nil)
    nas.addFolders("Library/C")
    nas.addFile(other, size: 700, content: "b")
    var check = ScheduledRescan(isDaily: false)
    try await library.indexer.checkChangedFolders(&check)
    #expect(try !library.folder("Library/C").isMissing)
    let (asked, lookedUp) = (nas.foldersAsked.count, nas.lookups.count)
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(nas.foldersAsked[asked...] == ["Library/C"], "otherwise this shows nothing")
    #expect(nas.lookups[lookedUp...].count { $0 == original } == 1, "only at the end")
}

// MARK: - What else turns up right before a label moves

/// The Mac could still say that the second photo is there, although it is gone (#1245).
@Test func photosLikeALabeledOneAreLookedUpOnlyAfterTheWait() async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    nas.addFile("Library/C/red.jpg", size: 500, content: "a")
    try await library.settle(copies)
    try await library.labelAndRead("Library/C/red.jpg")
    try library.makeNew(copy)
    nas.remove("Library/C/red.jpg")
    let clock = library.clock
    let waitedBefore = Mutex<[Duration]>([])
    nas.setBeforeLookup { name in
        if name == original { waitedBefore.withLock { $0.append(clock.waits.reduce(.zero, +)) } }
    }
    try await copies.check()
    #expect(waitedBefore.withLock { $0.first } == .seconds(45))
}

/// A second photo with the same content is gone too, but its folder doesn't show that. So either can be the
/// new one.
@Test func photosLikeALabeledOneAreLookedUpWhateverTheirFoldersSay() async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    nas.addFile("Library/C/red.jpg", size: 500, content: "a")
    library.clock.advance(by: 10 * minute)
    try await copies.check()
    try await library.labelAndRead("Library/C/red.jpg")
    try library.makeNew(copy)
    library.clock.advance(by: 10 * minute)
    nas.remove("Library/C/red.jpg")
    nas.rememberFolderTime(nas.folderTime("Library/A"), of: "Library/A")
    nas.remove(original)
    try await copies.check()
    #expect(try library.missingPaths() == [original, "Library/C/red.jpg"])
    #expect(try library.presentWithLabel() == [])
}

/// Another labeled photo is in the place of one that wasn't looked up. It is recognized at once, and
/// not only by the next round.
@Test func aPhotoThatIsFoundRightBeforeALabelMovesKeepsItsOwnLabel() async throws {
    let copies = try await CopyLibrary(waits: true)
    let library = copies.library
    try await library.labelAndRead(other)
    try await library.labelAndRead("Library/Z/1.jpg")
    copies.before(asking: "Library/C") {
        $0.move(other, to: "Library/Z/moved.jpg")
        $0.move("Library/Z/1.jpg", to: original)
    }
    // Only its first part, because the rest matches everything once more.
    var check = ScheduledRescan()
    try await library.indexer.checkChangedFolders(&check)
    #expect(try library.presentWithLabel() == [original, "Library/Z/moved.jpg"])
}

/// The labeled photo took the place of its twin, which only reading that shows. When its label is about to
/// move there, a second file like it is already in the place of a photo that wasn't looked up.
@Test func aLabelThatTurnsOutToMoveLateWaitsForTheOtherPhotos() async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    let twin = "Library/C/twin.jpg"
    nas.addFile(twin, size: 700, content: "c")
    library.clock.advance(by: 10 * minute)
    try await copies.check()
    try await library.labelAndRead(other)
    library.clock.advance(by: 10 * minute)
    copies.before(asking: "Library/C") {
        $0.addFile("Library/A/arriving", size: 700, content: "b")
        $0.move("Library/A/arriving", to: original)
        $0.move(other, to: twin)
    }
    try await copies.check()
    #expect(try library.item(original).fileSize == 700)
    #expect(try library.presentWithLabel() == [])
    #expect(try library.missingWithLabel() == [other])
}

/// Its folder was listed, but whether the photo is gone couldn't be found out then.
@Test func aPhotoAboutWhichListingItsFolderDecidedNothingIsLookedUp() async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    let id = try library.item(original).id
    nas.rememberFolderTime(nas.folderTime("Library/A"), of: "Library/A")
    nas.remove(original)
    nas.failLookup(of: original, .permissionDenied)
    nas.setAfterListing { [nas] name in
        // By then, A was listed and its photo looked up.
        if name == "Library/Z" { nas.failLookup(of: original, nil) }
    }
    nas.setFolderTime(5_000, of: "Library/Z")
    let folder = FirstFolder(id: try library.folder("Library/A").id, includesSubfolders: false)
    var check = ScheduledRescan(beginningWith: folder)
    try await library.indexer.rescanScheduledFolders(&check)
    // So the copy is the photo that is gone.
    #expect(try library.item(copy).id == id)
}

/// The user opens folders while labels wait to be moved. Each time, asking the same folders once more would
/// take seconds.
@Test func foldersThatWereAskedAgainStayKnownWhileACheckMakesWay() async throws {
    let copies = try await CopyLibrary(waits: true)
    let (library, nas) = (copies.library, copies.nas)
    try await library.labelAndRead(other)
    nas.move(other, to: "Library/Z/moved.jpg")
    var check = ScheduledRescan()
    try await library.indexer.goOn(with: &check, stoppingAtLookup: 2, of: other, on: nas)
    var asked: [Int] = []
    for _ in 1...3 {
        try await library.indexer.goOn(with: &check, stoppingAtLookup: 1, of: other, on: nas)
        asked.append(nas.foldersAsked.count { $0 == "Library/A" })
    }
    #expect(asked[2] == asked[1], "\(asked)")
    #expect(try library.presentWithLabel() == [])
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.presentWithLabel() == ["Library/Z/moved.jpg"])
}

private extension CatalogIndexer {
    /// Runs a check until a photo is looked up for this many times, and expects that it ends there.
    nonisolated func goOn(
        with check: inout ScheduledRescan, stoppingAtLookup number: Int, of path: String, on nas: FakeNAS
    ) async throws {
        let task = Mutex<Task<ScheduledRescan, Never>?>(nil)
        let count = Mutex(0)
        nas.setBeforeLookup { name in
            guard name == path, count.withLock({ $0 += 1; return $0 }) == number else { return }
            task.withLock { $0?.cancel() }
        }
        let running = task.withLock { task in
            let new = Task { [check] in
                var check = check
                await #expect(throws: CancellationError.self) { try await self.rescanScheduledFolders(&check) }
                return check
            }
            task = new
            return new
        }
        check = await running.value
        nas.setBeforeLookup(nil)
    }
}

/// The catalog refuses the first try, because nothing was looked up for a label. Another label that moves has
/// the same size compared again in the same round.
@Test func aLabelThatIsGivenWhilePhotosAreMatchedHasThemLookedUp() async throws {
    let copies = try await CopyLibrary()
    let (library, nas) = (copies.library, copies.nas)
    nas.addFile("Library/C/gone.jpg", size: 500, content: "a")
    nas.addFile("Library/C/red.jpg", size: 500, content: "e")
    library.clock.advance(by: 10 * minute)
    try await copies.check()
    try await library.labelAndRead("Library/C/red.jpg")
    let gone = try library.item("Library/C/gone.jpg")
    nas.remove("Library/C/gone.jpg")
    nas.move("Library/C/red.jpg", to: "Library/Z/red.jpg")
    for folder in ["Library/C", "Library/Z"] { _ = try await library.rescan(folder, policy: .folderOpen) }
    try library.saveFingerprints("Library/Z/red.jpg")
    library.clock.advance(by: 10 * minute)
    await library.indexer.forgetOpenedFolders()
    try library.makeNew(copy)
    // Its folder doesn't show that it is gone too.
    nas.rememberFolderTime(nas.folderTime("Library/A"), of: "Library/A")
    nas.remove(original)
    let once = Once()
    let database = library.catalog.database
    library.catalog.writer.setBeforeMatch {
        once { _ = try? database.setMediaItemColorLabel(itemID: gone.id, label: .blue) }
    }
    try await copies.check()
    library.catalog.writer.setBeforeMatch(nil)
    #expect(try library.presentWithLabel() == ["Library/Z/red.jpg"])
    #expect(try library.missingPaths() == [original, "Library/C/gone.jpg"])
}

private extension CatalogIndexer {
    func forgetOpenedFolders() { openedFileSizes = [] }
}
