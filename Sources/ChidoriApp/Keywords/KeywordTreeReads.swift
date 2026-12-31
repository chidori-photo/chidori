/// What the app remembers about reads of all keywords. It lives here, not in `AppModel`, so
/// that `AppModel` keeps no more stored values than before (decision 0028).
final class KeywordTreeReads {
    /// The `keywordRevision` from which `keywordTree` was read, or nil before that.
    var revision: Int?
    /// The `keywordRevision` whose one read of all keywords has begun or failed.
    var readRevision: Int?
    /// Distinguishes reads of all keywords; only the newest may show its tree.
    var readID = 0
    /// The read of all keywords in flight, which callers for the same revision join.
    var task: Task<Void, Never>?
    /// Names of keywords that were in the last tree but are gone now, for messages that still
    /// name them.
    var lastKnownNames: [Int64: String] = [:]
}
