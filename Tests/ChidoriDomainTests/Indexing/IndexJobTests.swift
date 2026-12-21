import Testing
@testable import ChidoriDomain

@Test func jobStatusesUseStableNames() {
    #expect(IndexJobStatus.allCases == [.queued, .running, .interrupted, .completed])
    #expect(IndexJobStatus.allCases.map(\.rawValue) == ["queued", "running", "interrupted", "completed"])
}

@Test func legalJobTransitions() {
    #expect(IndexJobStatus.queued.canTransition(to: .running))
    #expect(IndexJobStatus.running.canTransition(to: .interrupted))
    #expect(IndexJobStatus.running.canTransition(to: .completed))
    #expect(IndexJobStatus.interrupted.canTransition(to: .running))
}

@Test func illegalJobTransitionsAreRefused() {
    #expect(!IndexJobStatus.queued.canTransition(to: .queued))
    #expect(!IndexJobStatus.queued.canTransition(to: .interrupted))
    #expect(!IndexJobStatus.queued.canTransition(to: .completed))
    #expect(!IndexJobStatus.running.canTransition(to: .queued))
    #expect(!IndexJobStatus.running.canTransition(to: .running))
    #expect(!IndexJobStatus.interrupted.canTransition(to: .queued))
    #expect(!IndexJobStatus.interrupted.canTransition(to: .interrupted))
    #expect(!IndexJobStatus.interrupted.canTransition(to: .completed))
    #expect(!IndexJobStatus.completed.canTransition(to: .queued))
    #expect(!IndexJobStatus.completed.canTransition(to: .running))
    #expect(!IndexJobStatus.completed.canTransition(to: .interrupted))
    #expect(!IndexJobStatus.completed.canTransition(to: .completed))
}

@Test func jobTransitionAppliesOnlyLegalChanges() throws {
    var job = IndexJob(id: 1, rootID: 1, scope: .everything, status: .queued)
    #expect(throws: CatalogError.invalidIndexJobTransition(from: .queued, to: .completed)) {
        try job.transitionStatus(to: .completed)
    }
    #expect(job.status == .queued)

    try job.transitionStatus(to: .running)
    #expect(job.status == .running)
    try job.transitionStatus(to: .interrupted)
    #expect(job.status == .interrupted)
    try job.transitionStatus(to: .running)
    #expect(job.status == .running)
    try job.transitionStatus(to: .completed)
    #expect(job.status == .completed)
}

@Test func jobTransitionMutationHelperMatchesCanTransition() {
    var status = IndexJobStatus.queued
    #expect(status.transition(to: .completed) == false)
    #expect(status == .queued)
    #expect(status.transition(to: .running) == true)
    #expect(status == .running)
}
