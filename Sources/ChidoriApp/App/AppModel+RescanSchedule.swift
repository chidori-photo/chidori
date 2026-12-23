import ChidoriDomain
import ChidoriServices

/// Checks for changes that start by themselves (decision 0017).
extension AppModel {
    /// Leaves the NAS to the first photos after launch.
    static let rescanLaunchDelay = Duration.seconds(30)
    /// How often to look whether a check is due. That is cheap, and a check that
    /// couldn't run is made soon after the NAS is back or indexing is done. It is
    /// also the pause after a check that reached the hashing limit.
    static let rescanDueInterval = Duration.seconds(5 * 60)

    /// Checks all indexed folders, or those with new photos, whenever that is due
    /// while the window is open.
    ///
    /// It looks again and again instead of working out how long to sleep. So it
    /// doesn't matter if the clock is changed, the NAS is away or something else
    /// makes a check due meanwhile.
    func runScheduledRescans() async {
        guard scheduledRescansEnabled else {
            return
        }
        var delay = Self.rescanLaunchDelay
        while true {
            do {
                try await pauseBeforeDueCheck(delay)
            } catch {
                return // The window was closed.
            }
            delay = Self.rescanDueInterval
            if let environment, let rescan = await dueRescan(using: environment) {
                if currentSnapshot?.volumeStatus?.availability == .unavailable {
                    // It may be back, which nothing else notices.
                    await loadLibrary(using: environment)
                }
                // Does nothing while an index job runs or the volume is away.
                await checkFolders(with: rescan, isAutomatic: true)
            }
        }
    }

    /// The check that is due now, or nil if none is: one of all folders, or only of
    /// those with new photos.
    private func dueRescan(using environment: AppEnvironment) async -> ScheduledRescan? {
        guard let volumeID = currentSnapshot?.rootFolder?.volumeID else {
            return nil
        }
        let lastEnd = lastRescanEnd
        let unfinished = unfinishedRescan
        let hashingLimit = rescanHashingLimit
        // `Task.detached` leaves the main actor, so that a busy catalog can't
        // block the window.
        return await Task.detached(priority: .utility) {
            let store = environment.catalogStore
            let now = environment.clock.nowMilliseconds()
            do {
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
                // A check couldn't read the catalog either. It looks again soon.
                return nil
            }
        }.value
    }
}
