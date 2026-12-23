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

    /// Checks all indexed folders whenever that is due, while the window is open.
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
            if let environment, await isRescanDue(using: environment) {
                if currentSnapshot?.volumeStatus?.availability == .unavailable {
                    // It may be back, which nothing else notices.
                    await loadLibrary(using: environment)
                }
                // Does nothing while an index job runs or the volume is away.
                await rescanIndexedFolders()
            }
        }
    }

    private func isRescanDue(using environment: AppEnvironment) async -> Bool {
        guard let volumeID = currentSnapshot?.rootFolder?.volumeID else {
            return false
        }
        let lastEnd = lastRescanEnd
        // `Task.detached` leaves the main actor, so that a busy catalog can't
        // block the window.
        return await Task.detached(priority: .utility) {
            let store = environment.catalogStore
            let now = environment.clock.nowMilliseconds()
            do {
                let last = try store.lastScheduledRescanAt(volumeID: volumeID)
                let hasNewPhotos = try last.map {
                    try store.hasUnhashedItems(inFoldersCheckedAfter: $0, upTo: now)
                } ?? false
                return RescanSchedule(
                    lastRescanAt: last, hasNewPhotos: hasNewPhotos, lastEnd: lastEnd
                ).isDue(at: now)
            } catch {
                // A check couldn't read the catalog either. It looks again soon.
                return false
            }
        }.value
    }
}
