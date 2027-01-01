/// Which folders a check of all folders has to list, from their modification times (decision 0017,
/// section 4, "Changed folders").
///
/// A folder's time changes when something directly in it is created, deleted, renamed or moved, and
/// asking for it is much cheaper than a listing. It says nothing about a file that was overwritten in
/// place. So a part of the other folders is listed too, and all of them within a week.
///
/// The time only decides what is listed. Nothing is ever missing or changed because of it.
public struct FolderLook: Sendable {
    /// What asking a folder for its time said.
    public enum Answer: Equatable, Sendable {
        /// In milliseconds since 1970.
        case time(Int64)
        /// The folder is there, but its time isn't known.
        case unknown
        /// The folder isn't there, or it couldn't be asked. Listing it finds out which. If it is gone, the
        /// one it was in has changed and comes first anyway.
        case failed
    }

    /// The Mac keeps listings for up to 40 seconds, and folder times for up to 10 (issue #638). So right
    /// after a change, a new time can come with an old listing. A time that is older than this can't.
    static let settlingTime: Int64 = 5 * 60 * 1_000
    /// How long the Mac can say what was so before a change when it is asked for a folder's time or looks up a
    /// file: up to 10 and 31.3 seconds, as measured (issues #638 and #1245), and about 14 more to be safe.
    public static let longestCachedTime = Duration.seconds(45)
    private static let day: Int64 = 24 * 60 * 60 * 1_000
    /// Less than a week, because a part waits for the next check, and that can take a while.
    private static let daysOfARound: Int64 = 6

    /// The folders that were asked, or couldn't be.
    private var askedIDs: Set<Int64> = []
    /// Those that have to be listed because they seem to have changed. They come first.
    private var changedIDs: Set<Int64> = []
    /// The others that have to be listed.
    private var otherIDs: Set<Int64> = []
    private var timesToKeep: [Int64: Int64] = [:]
    /// When those were asked that said their stored time.
    private var unchangedAt: [Int64: Int64] = [:]
    private var hasChosenPart = false

    public init() {}

    public func hasAsked(_ folderID: Int64) -> Bool { askedIDs.contains(folderID) }
    public func seemsChanged(_ folderID: Int64) -> Bool { changedIDs.contains(folderID) }
    public func hasToList(_ folderID: Int64) -> Bool { changedIDs.contains(folderID) || otherIDs.contains(folderID) }
    public var foundChanges: Bool { !changedIDs.isEmpty }

    /// The time to store with the folder once it was listed and everything in it is decided, or nil if a
    /// later change might not be noticed with it.
    ///
    /// The folder was asked for it before it was listed, but the listing can still be from before the change
    /// that the time tells, because the Mac keeps listings longer than times. So only a time that was at least
    /// five minutes old is kept (`settlingTime`): the Mac keeps nothing for that long. A change since then gives
    /// the folder another time, so it is listed again, whether or not the listing had the change already.
    public func timeToKeep(_ folderID: Int64) -> Int64? { timesToKeep[folderID] }

    /// Whether the folder said its stored time, and chidori had saved nothing in it for a while before that,
    /// nor since. Then the photos that the catalog has in it came there at least five minutes before any
    /// folder was asked, and none of them has left it by renaming or moving (decision 0017, section 4,
    /// "Matching asks folders first").
    ///
    /// The five minutes are for the Mac's cache: it could still have the time from before the change.
    ///
    /// - Parameter savedAt: When chidori last saved a photo in it, or nil if it hasn't since chidori was opened.
    public func saysNothingCameOrLeft(_ folderID: Int64, savedAt: Int64?) -> Bool {
        guard let askedAt = unchangedAt[folderID] else { return false }
        return savedAt.map { Self.isOld($0, at: askedAt) } ?? true
    }

    /// Notes what a folder said.
    ///
    /// - Parameters:
    ///   - time: When it was asked, by the Mac's clock and not after the answer.
    ///   - isDone: Whether a part of this check has listed it before chidori was quit or lost the NAS.
    public mutating func note(_ answer: Answer, of folder: Folder, askedAt time: Int64, isDone: Bool) {
        askedIDs.insert(folder.id)
        if case .time(let found) = answer, Self.isOld(found, at: time) { timesToKeep[folder.id] = found }
        // One that couldn't be read, or came back, has to be read whatever its time says.
        guard folder.indexState == .indexed, let checkedAt = folder.lastCheckedAt else {
            otherIDs.insert(folder.id)
            return
        }
        switch answer {
        case .failed:
            otherIDs.insert(folder.id)
        case .unknown:
            if !isDone { otherIDs.insert(folder.id) }
        case .time(let found):
            if let listed = folder.listedModifiedAt {
                // Different, not newer: a clock can be set back, and some programs set a folder's time.
                if found == listed { unchangedAt[folder.id] = time } else { changedIDs.insert(folder.id) }
            } else if !Self.isOld(found, at: checkedAt) {
                changedIDs.insert(folder.id)
            } else if !isDone {
                otherIDs.insert(folder.id)
            }
        }
    }

    /// Adds the part of the unchanged folders whose turn it is, those checked longest ago first. Only the
    /// first call for a check does.
    ///
    /// How many depends on the time since the last check, so that it doesn't matter how often chidori is
    /// opened. It is a day's part at most: after a long break, a check shouldn't take hours again.
    /// What was listed since the check began counts, because it may go on after quitting or an outage.
    ///
    /// - Parameters:
    ///   - folders: All that the check may list.
    ///   - lastCheckAt: When the last check of all folders ended, or nil if none did.
    ///   - start: When the check began that this one goes on with, or a time before that, or nil if it
    ///     begins anew.
    public mutating func choosePart(of folders: [Folder], lastCheckAt: Int64?, goingOnSince start: Int64?, at now: Int64) {
        guard !hasChosenPart else { return }
        hasChosenPart = true
        // A time later than now is from a wrong clock.
        func checkTime(_ folder: Folder) -> Int64 {
            folder.lastCheckedAt.flatMap { $0 <= now ? $0 : nil } ?? .min
        }
        var elapsed = Self.day
        if let lastCheckAt, lastCheckAt <= now {
            let (age, overflows) = now.subtractingReportingOverflow(lastCheckAt)
            if !overflows { elapsed = min(age, Self.day) }
        }
        let listedCount = (start ?? lastCheckAt).map { start in folders.count { checkTime($0) > start } } ?? 0
        let round = Self.daysOfARound * Self.day
        let count = Int((Int64(folders.count) * elapsed + round - 1) / round) - listedCount
        guard count > 0 else { return }
        otherIDs.formUnion(
            folders.filter { hasAsked($0.id) && !hasToList($0.id) }
                .sorted { (checkTime($0), $0.id) < (checkTime($1), $1.id) }
                .prefix(count).map(\.id)
        )
    }

    /// Whether a file may still be written, so that it can change without a new time of its folder. Such as
    /// one that is being copied: the folder's time is from the beginning of that.
    public static func mayStillChange(fileModifiedAt time: Int64, at now: Int64) -> Bool {
        let (age, overflows) = now.subtractingReportingOverflow(time)
        // The clocks of the Mac and the NAS can differ a little. A date far in the future is from a camera.
        return !overflows && age.magnitude < settlingTime.magnitude
    }

    /// Whether `time` was long enough before `now`. One in the future wasn't.
    private static func isOld(_ time: Int64, at now: Int64) -> Bool {
        let (age, overflows) = now.subtractingReportingOverflow(time)
        // Only an ancient time can overflow here, or one in a far future.
        return overflows ? time < now : age >= settlingTime
    }
}
