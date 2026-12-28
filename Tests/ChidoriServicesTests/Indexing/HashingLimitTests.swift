// Covers the limit of a check in features/app/scheduled-rescans.feature.
import ChidoriDomain
import Testing
@testable import ChidoriServices

@Test func aReadThatCannotWaitCountsTowardsTheLimitButIsNeverStopped() {
    var check = ScheduledRescan(hashingLimit: 2)
    let reads: [FileDecision.FingerprintRead] = [.no, .required, .ifLimitAllows, .ifLimitAllows, .required]
    #expect(reads.map { check.allows($0) } == [false, true, true, false, true])
    #expect(check.hashAttempts == 3)
    #expect(check.hasReachedLimit)
}
