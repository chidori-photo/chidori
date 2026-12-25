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
            guard let environment, let changeChecks else {
                continue
            }
            // A task of its own, because work the user waits for comes first.
            let look = Task.detached(priority: .utility) { await changeChecks.dueCheck() }
            if let rescan = await look.value {
                if currentSnapshot?.volumeStatus?.availability == .unavailable {
                    // It may be back, which nothing else notices.
                    await loadLibrary(using: environment)
                }
                // Does nothing while an index job runs or the volume is away.
                await checkFolders(with: rescan, isAutomatic: true)
            }
        }
    }
}
