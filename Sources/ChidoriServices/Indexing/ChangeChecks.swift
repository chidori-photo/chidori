import ChidoriDomain

/// Knows how the last check for changes ended, and which one is due (decision 0017).
///
/// The rules about this are here, in an actor, and not in the app model. So nobody
/// else has to remember how a check ended, reading the catalog never blocks the
/// window, and tests can check the rules without one.
///
/// It lives as long as chidori is open. What it remembers isn't saved, because the
/// catalog has the time of the last scheduled rescan. After a restart, a check that
/// was cut short or given up is due again if that time says so.
///
/// `AppModel` still runs the checks, and tells how each one ended (#490).
public actor ChangeChecks {
    /// How a check ended.
    public enum End: Sendable {
        /// It checked all of its folders, or reached the hashing limit.
        case gotThrough(ScheduledRescan)
        /// The NAS went away before that.
        case lostVolume(ScheduledRescan)
        /// The user stopped it, or it failed in a way that trying again soon
        /// wouldn't help.
        case givenUp
    }

    private let store: any CatalogStore
    private let clock: any CatalogClock
    private let hashingLimit: Int

    /// How the last check of all folders ended. One for new photos counts only if it
    /// was given up.
    private var lastEnd = RescanSchedule.LastEnd.finished
    /// The last check that got through or lost the volume, if it left something to do.
    /// The next one goes on from there, unless everything is tried again anyway.
    private var unfinished: ScheduledRescan?

    /// `hashingLimit` is how many files one check may hash.
    public init(
        store: any CatalogStore,
        clock: any CatalogClock,
        hashingLimit: Int = ScheduledRescan.defaultHashingLimit
    ) {
        self.store = store
        self.clock = clock
        self.hashingLimit = hashingLimit
    }

    /// Remembers what the catalog doesn't know about the end of a check.
    public func recordEnd(_ end: End) {
        switch end {
        case .gotThrough(let rescan):
            recordEnd(of: rescan, isCutShort: rescan.hasReachedLimit)
        case .lostVolume(let rescan):
            recordEnd(of: rescan, isCutShort: true)
        case .givenUp:
            lastEnd = .givenUp(at: clock.nowMilliseconds())
        }
    }

    /// A check for new photos says nothing about when all folders are due.
    private func recordEnd(of rescan: ScheduledRescan, isCutShort: Bool) {
        unfinished = isCutShort ? rescan : nil
        if !rescan.isOnlyForNewPhotos {
            lastEnd = isCutShort ? .cutShort : .finished
        }
    }

    /// The check that is due now, or nil if none is: one of all folders, or only of
    /// those with new photos.
    public func dueCheck() -> ScheduledRescan? {
        let now = clock.nowMilliseconds()
        do {
            guard let volumeID = try store.rootFolder()?.volumeID else {
                return nil
            }
            let schedule = RescanSchedule(
                lastRescanAt: try store.lastScheduledRescanAt(volumeID: volumeID),
                lastEnd: lastEnd
            )
            switch schedule.dueCheck(at: now) {
            case .none:
                return nil
            case .allFolders:
                // After a day, everything is tried again.
                return ScheduledRescan(
                    continuing: lastEnd == .cutShort ? unfinished : nil, hashingLimit: hashingLimit
                )
            case .newPhotos(let last):
                let folderIDs = try store.foldersWithNewPhotos(since: last, upTo: now)
                // An unfinished one may only have matching left to do.
                guard !folderIDs.isEmpty || unfinished != nil else {
                    return nil
                }
                return ScheduledRescan(
                    newPhotosIn: folderIDs, since: last,
                    continuing: unfinished, hashingLimit: hashingLimit
                )
            }
        } catch {
            // A check couldn't read the catalog either. The caller asks again soon.
            return nil
        }
    }
}
