/// Counts something in the background whenever it may have changed, with a pause after each count.
@MainActor
final class PacedCount {
    private(set) var task: Task<Void, Never>?
}
