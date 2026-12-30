// Covers features/catalog/catalog-backup.feature.
import Darwin
import Testing
import ChidoriServices
import TestSupport

/// The kernel counts this without the time that the Mac slept.
private func awake() -> Duration { .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))) }

/// A clock that counts sleep is ahead of the kernel's on every Mac that has slept since it started.
@Test func theAwakeTimeLeavesOutTheTimeTheMacSlept() {
    let before = awake()
    let time = SystemCatalogClock().awakeTime()
    let after = awake()
    let rounding = Duration.milliseconds(1)
    #expect((before - rounding...after + rounding).contains(time))
}

/// What every `CatalogClock` does. `letPass` returns once at least that much time has passed.
private func assertCatalogClockContract(_ clock: any CatalogClock, letPass: (Duration) -> Void) {
    let start = (time: clock.nowMilliseconds(), awake: clock.awakeTime())
    letPass(.milliseconds(20))
    let date = clock.now
    let end = (time: clock.nowMilliseconds(), awake: clock.awakeTime())
    // One less, because a clock may round.
    #expect(end.time - start.time >= 19, "both go on")
    #expect(end.awake - start.awake >= .milliseconds(19), "both go on")
    let milliseconds = Int64((date.timeIntervalSince1970 * 1_000).rounded())
    #expect((start.time...end.time).contains(milliseconds), "the date is the same moment")
}

@Test func theSystemClockSatisfiesTheContract() {
    assertCatalogClockContract(SystemCatalogClock()) { time in
        let end = awake() + time
        while awake() < end { usleep(1_000) }
    }
}

@Test func theFakeClockSatisfiesTheContract() {
    let clock = FakeClock()
    assertCatalogClockContract(clock) { clock.advance(by: Int64($0 / .milliseconds(1))) }
}

/// The same for waiting. The time limit is for a wait that doesn't end when it is canceled.
@Test(.timeLimit(.minutes(1)), arguments: [SystemCatalogClock(), FakeClock()] as [any CatalogClock])
func waitingTakesAtLeastThatLongAndEndsOnceCanceled(clock: any CatalogClock) async throws {
    let start = clock.awakeTime()
    try await clock.wait(for: .milliseconds(20))
    #expect(clock.awakeTime() - start >= .milliseconds(19))
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try await clock.wait(for: .seconds(3_600))
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

/// Nobody can set the clock of this Mac for a test, so this is only about the fake.
@Test func settingTheFakeClockLeavesTheAwakeTime() {
    let clock = FakeClock(1_000)
    clock.advance(bySeconds: 2)
    clock.jump(bySeconds: -60)
    #expect(clock.nowMilliseconds() == -57_000)
    clock.set(500)
    #expect(clock.nowMilliseconds() == 500)
    #expect(clock.awakeTime() == .seconds(2))
}
