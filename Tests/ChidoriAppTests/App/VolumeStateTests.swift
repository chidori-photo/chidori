// Covers connecting and announcing the volume in features/indexing/volume-status.feature.
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

@MainActor
struct VolumeStateTests {
    @Test func aVolumeThatIsThereAtTheStartIsNoNews() {
        let state = VolumeState()
        #expect(!state.note(.available, isAnswer: false))
        #expect(state.newsSequence == 0)
        #expect(!state.note(.unavailable, isAnswer: false))
        #expect(state.newsSequence == 1)
        #expect(state.note(.available, isAnswer: false))
        #expect(!state.note(.available, isAnswer: true))
        #expect(state.newsSequence == 3)
    }

    @Test func aShareOfALibraryThatIsNoLongerShownSaysNothing() async throws {
        let state = VolumeState()
        let volume = try #require(VolumeIdentity(networkServer: "server", share: "share"))
        var looks = 0
        await state.connect(
            volume, with: FakeVolumeMounter(answer: .failed(.noAnswer)), isShown: { false },
            look: {
                looks += 1
                return .unavailable
            })
        #expect(state.connecting == .idle)
        #expect(looks == 0)
    }
}
