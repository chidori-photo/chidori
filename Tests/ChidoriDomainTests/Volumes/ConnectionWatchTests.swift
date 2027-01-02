// Covers when the connection check is repeated, in features/indexing/volume-no-answer.feature.
import Testing
import ChidoriDomain

private let minute = Duration.seconds(60)

@Suite struct ConnectionWatchTests {
    /// Fails this many checks in a row, at the same time.
    private func waits(_ watch: inout ConnectionWatch, failing count: Int, at time: Duration = .zero) -> [Duration] {
        (0..<count).map { _ in watch.failed(at: time) }
    }

    @Test func checksComeLessAndLessOftenUpToOnceAMinute() {
        var watch = ConnectionWatch()
        #expect(waits(&watch, failing: 7) == [3, 6, 12, 24, 48, 60, 60].map { Duration.seconds($0) })
        #expect(watch.nextWait() == minute)
    }

    @Test func theFirstFailedCheckIsBelieved() {
        var watch = ConnectionWatch()
        #expect(!watch.isSilent)
        #expect(!watch.isUnsettled)
        _ = watch.failed(at: .zero)
        #expect(watch.isSilent)
        #expect(watch.isUnsettled)
    }

    @Test func anAnswerEndsItAndStartsTheWaitsOver() {
        var watch = ConnectionWatch()
        _ = waits(&watch, failing: 4)
        watch.answered(at: minute)
        #expect(!watch.isSilent)
        #expect(!watch.isUnsettled)
        #expect(watch.failed(at: minute * 3) == ConnectionWatch.firstWait)
    }

    @Test func oneFailedCheckSoonAfterAnAnswerIsNotShownYet() {
        var watch = ConnectionWatch()
        _ = watch.failed(at: .zero)
        watch.answered(at: minute)

        let wait = watch.failed(at: minute + .seconds(59))
        #expect(wait == ConnectionWatch.firstWait)
        #expect(!watch.isSilent)
        #expect(watch.isUnsettled, "another check has to tell")

        _ = watch.failed(at: minute + .seconds(62))
        #expect(watch.isSilent)
    }

    @Test func aNASThatAnswersEveryOtherTimeIsNeverShownAsSilentAgain() {
        var watch = ConnectionWatch()
        _ = watch.failed(at: .zero)
        var time = Duration.seconds(10)
        watch.answered(at: time)
        for _ in 1...10 {
            time += .seconds(40)
            _ = watch.failed(at: time)
            #expect(!watch.isSilent)
            time += .seconds(3)
            watch.answered(at: time)
        }
    }

    @Test func aFailedCheckAMinuteAfterTheLastAnswerIsBelievedAtOnce() {
        var watch = ConnectionWatch()
        _ = watch.failed(at: .zero)
        watch.answered(at: minute)
        _ = watch.failed(at: minute * 2)
        #expect(watch.isSilent)
    }

    @Test func anAnswerThatEndsNoSilenceDoesNotDelayTheNextOne() {
        var watch = ConnectionWatch()
        watch.answered(at: minute)
        _ = watch.failed(at: minute + .seconds(1))
        #expect(watch.isSilent)
    }

    @Test func startingOverShortensTheWaitAndKeepsWhatIsKnown() {
        var watch = ConnectionWatch()
        _ = waits(&watch, failing: 5)
        watch.startOver()
        #expect(watch.isSilent)
        #expect(watch.failed(at: .zero) == ConnectionWatch.firstWait)
    }

    @Test func unmountingForgetsEverything() {
        var watch = ConnectionWatch()
        _ = watch.failed(at: .zero)
        watch.answered(at: minute)
        watch.unmounted()
        #expect(watch == ConnectionWatch())
    }
}
