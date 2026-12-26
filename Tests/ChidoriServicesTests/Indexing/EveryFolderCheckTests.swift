// Covers that a check looks at every folder in features/app/scheduled-rescans.feature.
// `ChangeChecksTests` has the rules for which check is due.
import Testing
import ChidoriDomain
@testable import ChidoriServices

private let hour: Int64 = 60 * 60 * 1_000

/// What needs more fingerprints than one check may read.
private enum LimitUse: CaseIterable {
    case photosIndexedBefore, labeledPhotos, newFiles
}

/// The limit is only for fingerprints. A check that ended there had not looked at the last folder.
@Test(.timeLimit(.minutes(1)), arguments: LimitUse.allCases, [false, true])
private func aCheckAtItsHashingLimitStillLooksAtTheLastFolder(use: LimitUse, startedByMe: Bool) async throws {
    let library = try await CheckedLibrary()
    try await library.index("B", ["b1.jpg", "b2.jpg", "b3.jpg"])
    try await library.index("Last", ["gone.jpg", "kept.jpg"])
    let database = library.catalog.database
    switch use {
    case .photosIndexedBefore:
        break
    case .labeledPhotos:
        let items = try database.mediaItems(inFolder: library.folder("B").id)
        _ = try database.setMediaItemColorLabels(items, label: .red)
    case .newFiles:
        for number in 1...3 { library.nas.addFile("Library/A/new\(number).jpg") }
    }
    library.nas.remove("Library/Last/gone.jpg")
    library.nas.addFile("Library/Last/new.jpg")

    let checks = library.open(hashingLimit: 2)
    _ = library.files.takeNames()
    if startedByMe {
        _ = await checks.runForUser()
    } else {
        try await library.runDueCheck(checks)
    }
    #expect(library.files.takeNames().count <= 2)
    let last = try database.mediaItems(inFolder: library.folder("Last").id)
    #expect(last.first { $0.displayName == "gone.jpg" }?.isMissing == true)
    #expect(last.contains { $0.displayName == "new.jpg" })
    if use == .newFiles {
        // Those without a fingerprint are in the catalog all the same.
        let names = try database.mediaItems(inFolder: library.folder("A").id).map(\.displayName)
        #expect(Set(names).isSuperset(of: ["new1.jpg", "new2.jpg", "new3.jpg"]))
    }
}

/// It takes hours in a large library, and nobody has chidori open for that long every day.
@Test(.timeLimit(.minutes(1)))
func aDailyCheckThatIQuitGoesOnWithTheOtherFolders() async throws {
    let library = try await CheckedLibrary()
    for name in ["B", "C"] { try await library.index(name, [name.lowercased() + ".jpg"]) }
    var checks = library.open()
    try await library.runAllDueChecks(checks)
    library.clock.advance(by: 24 * hour + 1)

    // It looks at `A`, and is in `B` when I quit.
    library.nas.addFile("Library/B/new.jpg")
    library.files.hold("new.jpg")
    let due = try #require(await checks.dueCheck())
    let running = Task { [checks] in await checks.run(due, isAutomatic: true) }
    try await library.files.waitUntilHeld()
    running.cancel()
    _ = await running.value
    library.files.release()

    library.clock.advance(by: 20 * hour)
    checks = library.open()
    #expect(try await library.runDueCheck(checks)?.folders == ["B", "C"])
    #expect(try library.savedTime == library.clock.nowMilliseconds())
    // The next one looks at all of them again.
    library.clock.advance(by: 24 * hour)
    let next = try await library.runDueCheck(checks)
    #expect(next?.folders.sorted() == ["A", "B", "C"])
}

/// Also one that I started, right after the daily one.
@Test(.timeLimit(.minutes(1)))
func aCheckThatLostTheVolumeGoesOnWithTheOtherFolders() async throws {
    let library = try await CheckedLibrary()
    for name in ["B", "C"] { try await library.index(name, [name.lowercased() + ".jpg"]) }
    let checks = library.open()
    try await library.runAllDueChecks(checks)
    library.clock.advance(by: hour)
    library.nas.setAfterListing { [nas = library.nas, clock = library.clock] path in
        clock.advance(by: 1)
        if path == "Library/B" { nas.setConnected(false) }
    }
    library.nas.remove("Library/B/b.jpg")
    guard case .lostVolume = await checks.runForUser() else {
        Issue.record("The check didn't notice the outage")
        return
    }
    library.nas.setConnected(true)
    library.nas.setAfterListing(nil)
    #expect(try await library.runDueCheck(checks)?.folders == ["B", "C"])
}

/// Its label waits for that fingerprint, and the others can take weeks.
@Test(.timeLimit(.minutes(1)))
func aPhotoThatMayBeAMissingOneGetsItsFingerprintBeforeOthers() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open(hashingLimit: 1)
    try await library.runAllDueChecks(checks)
    let database = library.catalog.database
    let item = try #require(try database.mediaItems(inFolder: library.folder("A").id).first)
    #expect(item.contentFingerprint != nil)
    _ = try database.setMediaItemColorLabels([item], label: .green)

    library.clock.advance(by: hour)
    for number in 1...3 { library.nas.addFile("Library/New/\(number).jpg", size: 500 + Int64(number)) }
    // Its time differs, or it would be read at once, as a twin.
    library.nas.remove("Library/A/a.jpg")
    library.nas.addFile("Library/New/moved.jpg", modified: 9_000)
    try await library.index("New", [])
    // This one uses up the limit of the check that finds out what is missing.
    library.nas.addFile("Library/A/newer.jpg", size: 600)
    _ = await checks.runForUser()
    #expect(try database.mediaItems(ids: [item.id]).first?.isMissing == true)

    #expect(try await library.runDueCheck(checks)?.hashed == ["moved.jpg"])
    let moved = try #require(try database.mediaItems(ids: [item.id]).first)
    #expect(moved.displayName == "moved.jpg" && !moved.isMissing && moved.colorLabel == .green)
}

/// Opening a folder reads no fingerprints, so its new photos aren't new to the next check anymore.
/// It still recognizes the one that is missing elsewhere, and leaves the others to later.
@Test(.timeLimit(.minutes(1)))
func aCheckRecognizesAMovedPhotoThatIHaveSeenBefore() async throws {
    let library = try await CheckedLibrary()
    try await library.index("B", [])
    let checks = library.open()
    try await library.runAllDueChecks(checks)
    let database = library.catalog.database
    let item = try #require(try database.mediaItems(inFolder: library.folder("A").id).first)
    library.nas.remove("Library/A/a.jpg")
    library.nas.addFile("Library/B/moved.jpg", modified: 9_000)
    library.nas.addFile("Library/B/other.jpg", size: 500)
    _ = try await library.indexer.rescanFolder(library.folder("B").id, policy: .folderOpen)

    _ = library.files.takeNames()
    _ = await checks.runForUser()
    #expect(library.files.takeNames() == ["moved.jpg"])
    #expect(try database.mediaItems(ids: [item.id]).first?.displayName == "moved.jpg")
}
