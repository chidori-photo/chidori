// Covers the connection check in features/indexing/nas-outages.feature.
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices

// The time limit only ends a test that would otherwise wait forever.
@Suite(.timeLimit(.minutes(1)))
struct ConnectionCheckerTests {
    enum Call: CaseIterable, Sendable {
        case mountLookup, read
    }

    /// Whichever call the NAS leaves unanswered.
    @Test(arguments: Call.allCases)
    func noAnswerWithinTheTimeLimitIsADisconnect(call: Call) async throws {
        let volume = Volume(id: 1, identity: try #require(VolumeIdentity(networkServer: "server", share: "share")))
        let connection = FakeVolumeConnection(mountResolver: FakeMountResolver(path: testMountPath))
        let mount = try #require(connection.currentMount(of: volume))
        let stall = StalledReads()
        defer { stall.open() }
        switch call {
        case .mountLookup: connection.setBeforeMountLookup { try? stall.block() }
        case .read: connection.setBeforeRead { try? stall.block() }
        }
        let limit = ManualTimeLimit()
        let checker = ConnectionChecker(store: nil, connection: connection, randomSeed: 1)
        let check = ConnectionCheck(mount: mount, knownFile: try RelativePath("Library/a.jpg"))

        let verdict = Task {
            try await checker.run(check, on: volume, using: NASReader(maxReads: 1, maxThreads: 1) { limit.schedule($0) })
        }
        try await stall.waitForBlocked(1)
        limit.pass()

        #expect(try await verdict.value == .disconnected)
    }
}
