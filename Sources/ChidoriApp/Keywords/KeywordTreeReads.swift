/// What the app remembers about reads of all keywords. It lives here, not in `AppModel`, so
/// that `AppModel` keeps no more stored values than before (decision 0028).
final class KeywordTreeReads {
    /// The `keywordRevision` from which `keywordTree` was read, or nil before that.
    var revision: Int?
    /// The `keywordRevision` whose one read of all keywords has begun or failed.
    var readRevision: Int?
    /// The read of all keywords for `readRevision` while it runs, which callers for the same
    /// revision join.
    var task: Task<Void, Never>?
    /// Names of keywords that were in an earlier tree, for messages that still name them. One that
    /// is back stays here too, because `keywordTree` is asked first.
    var lastKnownNames: [Int64: String] = [:]
}
