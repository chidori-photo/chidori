import Foundation
import Observation
import ChidoriDomain

/// Counts what the rules in the editor find, in the background. Only a stub so far.
@MainActor
@Observable
final class MatchCounter {
    enum Answer: Equatable, Sendable {
        case count(RuleMatchCount)
        /// Why nobody knows the number.
        case failed(String)
    }

    private(set) var answer: Answer?
    private(set) var isCounting = false
    /// Waits before a search. A variable, so that a test doesn't have to.
    @ObservationIgnored var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    func catalogChanged() {}
}
