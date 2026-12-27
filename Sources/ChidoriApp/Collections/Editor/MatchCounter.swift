import Foundation
import Observation
import ChidoriDomain

/// Counts what the rules in the editor find, in the background.
///
/// With millions of photos, a search takes up to two seconds. So it begins only once the user has
/// changed nothing for a moment, and a change stops it. There is never more than one at a time.
@MainActor
@Observable
final class MatchCounter {
    enum Answer: Equatable, Sendable {
        case count(RuleMatchCount)
        /// Why nobody knows the number.
        case failed(String)
    }

    /// So long the user changes nothing before a search begins.
    static let pause = Duration.milliseconds(500)

    /// The newest answer. A number stays while `isCounting` says that there will be another one.
    /// Nil if nobody knows any yet.
    private(set) var answer: Answer?
    /// Whether the rules or the catalog have changed since `answer`.
    private(set) var isCounting = false
    /// Goes up with each answer to a change by the user, for VoiceOver.
    private(set) var newsCount = 0

    /// Nil while a value is missing.
    @ObservationIgnored private var rules: RuleTree?
    @ObservationIgnored private var search: ((RuleTree) async -> Answer)?
    /// Waits, or searches. Nil once there is an answer.
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isSearching = false
    /// Whether the catalog changed during the search.
    @ObservationIgnored private var hasToRepeat = false
    @ObservationIgnored private var isNews = false
    @ObservationIgnored private var pace = ComparisonPace()
    /// Waits before a search. A variable, so that a test doesn't have to.
    @ObservationIgnored var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// Before this, and after `stop`, nothing is counted.
    ///
    /// - Parameter search: Canceling its task has to end it early.
    func start(with rules: RuleTree?, _ search: @escaping (RuleTree) async -> Answer) {
        self.search = search
        change(to: rules, isNews: false)
    }

    /// The sheet is closed.
    func stop() {
        search = nil
        forget()
    }

    /// - Parameter new: Nil while a value is missing. No number stays then, because it would be
    ///   about rules that are no longer there.
    func rulesChanged(to new: RuleTree?) { change(to: new, isNews: true) }

    private func change(to new: RuleTree?, isNews: Bool) {
        guard search != nil, new != rules else { return }
        // A rule that moved within its group changes nothing about the number.
        if let new, rules?.hasSameRules(as: new) == true { return }
        guard let new else {
            forget()
            return
        }
        rules = new
        self.isNews = isNews
        // It was about the rules from before, and doesn't say how many photos there are.
        if case .failed = answer { answer = nil }
        begin(after: Self.pause)
    }

    /// Labels, keywords or photos changed behind the sheet. Indexing does that for hours, so this
    /// neither stops a search nor makes one wait longer, and the pauses between them are long.
    func catalogChanged() {
        guard rules != nil else { return }
        if isSearching {
            hasToRepeat = true
        } else if task == nil {
            begin(after: pace.pause(at: .now))
        }
    }

    private func forget() {
        rules = nil
        // It stays in `task`, because the next one waits until this one has ended.
        task?.cancel()
        isSearching = false
        isCounting = false
        answer = nil
    }

    private func begin(after pause: Duration) {
        let earlier = task
        earlier?.cancel()
        isSearching = false
        hasToRepeat = false
        isCounting = true
        task = Task(priority: .utility) { [weak self, wait] in
            try? await wait(pause)
            // Each search takes one of the few connections that can read the catalog at a time, and
            // others, such as for opening a folder, need them too.
            await earlier?.value
            if !Task.isCancelled { await self?.count() }
        }
    }

    private func count() async {
        guard let rules, let search else { return }
        isSearching = true
        let start = ContinuousClock.now
        let answer = await search(rules)
        // Whoever canceled it has taken care of the rest.
        guard !Task.isCancelled else { return }
        task = nil
        isSearching = false
        isCounting = false
        pace.note(from: start, to: .now)
        self.answer = answer
        if isNews {
            isNews = false
            newsCount += 1
        }
        if hasToRepeat { begin(after: pace.pause(at: .now)) }
    }
}
