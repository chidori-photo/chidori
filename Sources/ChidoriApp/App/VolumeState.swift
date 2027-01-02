import Observation
import ChidoriDomain
import ChidoriServices

/// Whether the library's volume is there, as last heard, and how connecting it goes
/// (decision 0028).
@MainActor
@Observable
final class VolumeState {
    private(set) var connecting = VolumeConnecting.idle
    /// Goes up whenever VoiceOver should say `availability`.
    private(set) var newsSequence = 0
    /// Whether the volume was there when that was last known, or nil before that. Unlike
    /// the library's snapshot, it outlasts a failed read, so the next one repeats nothing.
    ///
    /// Observed, unlike the snapshot: the Library menu reads it for Connect, and is made
    /// anew only when something that it read has changed.
    private(set) var availability: VolumeAvailability?
    /// What the connection checks that repeat have found.
    var watch = ConnectionWatch()
    /// Tells when macOS mounted or unmounted a volume. Works for as long as this holds it.
    @ObservationIgnored var observer: (any Sendable)?
    /// How the volume was mounted when that was last asked, while it is there.
    @ObservationIgnored var mount: VolumeMount?
    /// What the last look found, until the library shows it.
    @ObservationIgnored var found: VolumeAvailability?

    /// Remembers whether the volume is there, and counts up `newsSequence` if that is news
    /// or the answer to a check.
    ///
    /// - Returns: Whether the volume being there is news.
    func note(_ availability: VolumeAvailability, isAnswer: Bool) -> Bool {
        // When chidori opens, a volume that is there isn't news.
        let isNews = availability != self.availability
            && !(self.availability == nil && availability == .available)
        self.availability = availability
        // Why connecting didn't work no longer matters once the volume is there.
        if availability == .available, case .failed = connecting {
            connecting = .idle
        }
        if isNews || isAnswer {
            newsSequence += 1
        }
        return isNews && availability == .available
    }

    /// Lets macOS connect the share of a volume.
    ///
    /// Whatever macOS answers, only the volume check says whether the library is there
    /// (`VolumeMountResolver`). A share with another name isn't taken for it.
    ///
    /// - Parameters:
    ///   - isShown: Whether the library on this volume is still the one shown.
    ///   - look: Looks whether the volume is there.
    func connect(
        _ volume: VolumeIdentity, with mounter: any VolumeMounter,
        isShown: () -> Bool, look: () async -> VolumeAvailability?
    ) async {
        guard connecting != .connecting else {
            return
        }
        connecting = .connecting
        let outcome = await mounter.mount(volume)
        // The answer can take minutes. Nothing is said about another library.
        guard isShown() else {
            connecting = .idle
            return
        }
        switch outcome {
        case .canceled:
            connecting = .idle
            _ = await look()
        case .failed(let failure):
            // Not if the volume is back by itself. Set before the look, which can wait for the NAS.
            connecting = availability == .available ? .idle : .failed(.mount(failure))
            _ = await look()
        case .mounted:
            // Before the look, which can wait for the NAS. Only the look says whether the
            // library is there.
            connecting = .idle
            if await look() == .unavailable, connecting == .idle, availability != .available {
                connecting = .failed(.libraryNotFound)
            }
        }
    }
}
