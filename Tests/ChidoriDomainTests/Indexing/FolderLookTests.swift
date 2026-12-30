// Covers which folders a check lists in features/app/changed-folders.feature.
import Testing
import ChidoriDomain

private let minute: Int64 = 60 * 1_000
private let day: Int64 = 24 * 60 * minute
private let now: Int64 = 1_800_000_000_000
private let long = now - 100 * day

private func folder(
    _ id: Int64 = 2, checkedAt: Int64? = now - day, listed: Int64? = long, state: IndexState = .indexed
) throws -> Folder {
    try Folder(
        id: id, volumeID: 1, parentID: 1, path: RelativePath("Library/\(id)"), indexState: state,
        lastCheckedAt: checkedAt, listedModifiedAt: listed)
}

private enum Turn { case first, later, none }

private func turn(_ folder: Folder, _ answer: FolderLook.Answer, isDone: Bool = false) -> Turn {
    var look = FolderLook()
    look.note(answer, of: folder, askedAt: now, isDone: isDone)
    #expect(look.hasAsked(folder.id))
    #expect(look.foundChanges == look.seemsChanged(folder.id))
    return look.seemsChanged(folder.id) ? .first : look.hasToList(folder.id) ? .later : .none
}

/// Also after a clock was set back, or a program gave the folder the time of another one.
@Test func aFolderIsListedIfItsTimeIsAnotherOneNotOnlyANewerOne() throws {
    #expect(turn(try folder(), .time(long)) == .none)
    for time in [long + 1, long - 1, now, now + day, .min, .max] {
        #expect(turn(try folder(), .time(time)) == .first, "\(time)")
    }
}

@Test func aFolderWithoutAStoredTimeIsListed() throws {
    let unknown = try folder(listed: nil)
    #expect(turn(unknown, .time(long)) == .later)
    // It may have changed since it was listed, or shortly before that.
    #expect(turn(unknown, .time(now - day + 1)) == .first)
    #expect(turn(unknown, .time(now - day - 5 * minute + 1)) == .first)
    #expect(turn(unknown, .time(now - day - 5 * minute)) == .later)
}

@Test func aFolderThatDoesNotSayItsTimeIsListed() throws {
    #expect(turn(try folder(), .unknown) == .later)
    #expect(turn(try folder(), .failed) == .later)
    #expect(turn(try folder(), .failed, isDone: true) == .later)
}

/// A part of the check has listed it before chidori was quit.
@Test func aFolderThatIsDoneIsListedOnlyIfItChangedSince() throws {
    #expect(turn(try folder(listed: nil), .time(long), isDone: true) == .none)
    #expect(turn(try folder(listed: nil), .unknown, isDone: true) == .none)
    #expect(turn(try folder(listed: nil), .time(now - 1), isDone: true) == .first)
    #expect(turn(try folder(), .time(now - 1), isDone: true) == .first)
}

@Test func aFolderThatMayHaveChangedIsListedWhateverItsTimeSays() throws {
    for answer in [FolderLook.Answer.time(long), .unknown, .failed] {
        #expect(turn(try folder(listed: nil, state: .stale), answer, isDone: true) == .later)
    }
}

/// The Mac's cache can still have the listing from before a change that the new time belongs to.
@Test func onlyATimeOfFiveMinutesAgoIsKept() throws {
    for (time, isKept) in [
        (now - 5 * minute, true), (now - 5 * minute + 1, false), (now, false), (now + day, false),
        (.min, true), (.max, false),
    ] {
        var look = FolderLook()
        look.note(.time(time), of: try folder(), askedAt: now, isDone: false)
        #expect(look.timeToKeep(2) == (isKept ? time : nil), "\(time)")
    }
}

@Test func aFolderSaysThatNothingCameOrLeftOnlyWithItsStoredTime() throws {
    for (stored, answer, isUnchanged) in [
        (long, FolderLook.Answer.time(long), true), (long, .time(long + 1), false), (long, .time(long - 1), false),
        (long, .unknown, false), (long, .failed, false), (nil, .time(long), false),
    ] {
        var look = FolderLook()
        #expect(!look.saysNothingCameOrLeft(2, savedAt: nil), "it wasn't asked")
        look.note(answer, of: try folder(listed: stored), askedAt: now, isDone: false)
        #expect(look.saysNothingCameOrLeft(2, savedAt: nil) == isUnchanged, "\(answer)")
        #expect(!look.saysNothingCameOrLeft(3, savedAt: nil))
    }
    var stale = FolderLook()
    stale.note(.time(long), of: try folder(listed: nil, state: .stale), askedAt: now, isDone: false)
    #expect(!stale.saysNothingCameOrLeft(2, savedAt: nil))
}

@Test func aPhotoThatWasSavedShortlyBeforeTheQuestionMayHaveJustCome() throws {
    var look = FolderLook()
    look.note(.time(long), of: try folder(), askedAt: now, isDone: false)
    for (savedAt, isUnchanged) in [(now - 5 * minute, true), (now - 5 * minute + 1, false), (now, false), (now + day, false)] {
        #expect(look.saysNothingCameOrLeft(2, savedAt: savedAt) == isUnchanged, "\(savedAt)")
    }
}

@Test func aFileThatIsBeingWrittenMayStillChange() {
    for (time, mayChange) in [
        (now, true), (now - 5 * minute + 1, true), (now - 5 * minute, false), (now + 5 * minute - 1, true),
        (now + 5 * minute, false), (.min, false), (.max, false),
    ] {
        #expect(FolderLook.mayStillChange(fileModifiedAt: time, at: now) == mayChange, "\(time)")
    }
}

// MARK: - The part of each check

/// Returns which of 600 unchanged folders are listed. Folder 2 was checked longest ago, and so on.
private func part(
    lastCheckAt: Int64?, goingOnSince start: Int64? = nil, change: (inout [Folder]) throws -> Void = { _ in }
) throws -> [Int64] {
    var folders = try (2...601).map { try folder($0, checkedAt: now - 10 * day + $0) }
    try change(&folders)
    var look = FolderLook()
    for folder in folders { look.note(.time(folder.listedModifiedAt ?? long), of: folder, askedAt: now, isDone: false) }
    look.choosePart(of: folders, lastCheckAt: lastCheckAt, goingOnSince: start, at: now)
    let chosen = folders.map(\.id).filter(look.hasToList)
    // Only once for each check, however often it makes way.
    look.choosePart(of: folders, lastCheckAt: nil, goingOnSince: nil, at: now)
    #expect(folders.map(\.id).filter(look.hasToList) == chosen)
    #expect(!look.foundChanges)
    return chosen
}

@Test func eachCheckListsAPartOfTheUnchangedFoldersThoseCheckedLongestAgoFirst() throws {
    #expect(try part(lastCheckAt: now - day) == Array(2...101))
    #expect(try part(lastCheckAt: now - day / 4) == Array(2...26))
    // At least one, so that it always gets on.
    #expect(try part(lastCheckAt: now - 1) == [2])
    #expect(try part(lastCheckAt: now) == [])
}

/// After a long break, or if nobody knows how long it was, a check doesn't take hours.
@Test(arguments: [nil, now - 9 * day, now + 1, Int64.max])
func aPartIsThatOfADayAtMost(lastCheckAt: Int64?) throws {
    #expect(try part(lastCheckAt: lastCheckAt).count == 100)
}

@Test func whatWasListedSinceTheLastCheckCountsForThePart() throws {
    let listed = try part(lastCheckAt: now - day) { folders in
        for index in 0..<30 { folders[index] = try folder(folders[index].id, checkedAt: now - 1) }
    }
    #expect(listed == Array(32...101))
}

/// The first check of a new catalog lost the NAS. There is no time of an earlier one then.
@Test func whatTheCheckHasListedBeforeAnOutageCountsForThePart() throws {
    func listed(since start: Int64?) throws -> Int {
        try part(lastCheckAt: nil, goingOnSince: start) { folders in
            for index in 0..<90 { folders[index] = try folder(folders[index].id, checkedAt: now - 1) }
        }.count
    }
    #expect(try listed(since: now - 2) == 10)
    #expect(try listed(since: nil) == 100)
}

@Test func aFolderCheckedInTheFutureHasItsTurnFirst() throws {
    let listed = try part(lastCheckAt: now - day / 100) { $0[500] = try folder(502, checkedAt: now + 1) }
    #expect(listed == [502])
}

/// Six parts of a day are all folders.
@Test func everyFolderIsListedWithinAWeek() throws {
    var folders = try (2...602).map { try folder($0, checkedAt: now - $0) }
    var time = now
    var listed: Set<Int64> = []
    for _ in 1...37 {
        let last = time
        time += 4 * 60 * minute
        var look = FolderLook()
        for folder in folders { look.note(.time(long), of: folder, askedAt: time, isDone: false) }
        look.choosePart(of: folders, lastCheckAt: last, goingOnSince: nil, at: time)
        for (index, one) in folders.enumerated() where look.hasToList(one.id) {
            listed.insert(one.id)
            folders[index] = try folder(one.id, checkedAt: time)
        }
    }
    #expect(listed.count == 601)
    #expect(time - now < 7 * day)
}
