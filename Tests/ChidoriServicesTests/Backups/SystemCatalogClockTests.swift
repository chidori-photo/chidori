// Covers features/catalog/catalog-backup.feature.
import Darwin
import Testing
import ChidoriServices

/// The kernel counts this without the time that the Mac slept. A clock that counts sleep is ahead
/// of it on every Mac that has slept since it started.
@Test func theAwakeTimeLeavesOutTheTimeTheMacSlept() {
    func awake() -> Duration { .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))) }
    let before = awake()
    let time = SystemCatalogClock().awakeTime()
    let after = awake()
    let rounding = Duration.milliseconds(1)
    #expect((before - rounding...after + rounding).contains(time))
}
