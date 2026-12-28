import Foundation
import Synchronization
import ChidoriServices

/// A clock that stands still until the test moves it.
///
/// A class, so that the code under test sees the time that the test sets later. `Mutex` lets only
/// one thread at a time at the value inside it, so the compiler accepts the clock on any thread.
public final class FakeClock: CatalogClock {
    private struct Time {
        var milliseconds: Int64
        var awake = Duration.zero
    }

    private let time: Mutex<Time>

    /// `milliseconds` count since the Unix epoch, as in the catalog.
    public init(_ milliseconds: Int64 = 5_000) {
        time = Mutex(Time(milliseconds: milliseconds))
    }

    public func nowMilliseconds() -> Int64 { time.withLock { $0.milliseconds } }
    public func awakeTime() -> Duration { time.withLock { $0.awake } }

    /// Time passes.
    public func advance(by milliseconds: Int64) {
        time.withLock {
            $0.milliseconds += milliseconds
            $0.awake += .milliseconds(milliseconds)
        }
    }

    /// Time passes. In seconds, like the times of backups.
    public func advance(bySeconds seconds: TimeInterval) {
        advance(by: Int64((seconds * 1_000).rounded()))
    }

    /// The user or macOS sets the clock, which doesn't change how long the Mac was awake.
    public func set(_ milliseconds: Int64) {
        time.withLock { $0.milliseconds = milliseconds }
    }

    /// The clock is set, or the Mac sleeps.
    public func jump(bySeconds seconds: TimeInterval) {
        time.withLock { $0.milliseconds += Int64((seconds * 1_000).rounded()) }
    }
}
