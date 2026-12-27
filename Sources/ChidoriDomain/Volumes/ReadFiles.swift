/// The files that an index job or rescan has read lately, for its connection checks
/// (decision 0016).
///
/// Two are enough: the newest one, and the newest one from another folder. When a file fails,
/// the last one that could be read is often right next to it, and nothing in that folder may
/// show whether the NAS answers.
public struct ReadFiles: Equatable, Sendable {
    private var newest: RelativePath?
    private var elsewhere: RelativePath?

    public init() {}

    public mutating func add(_ file: RelativePath) {
        if let newest, newest.canonicalFolder != file.canonicalFolder {
            elsewhere = newest
        }
        newest = file
    }

    /// The newest file that isn't in doubt, or nil if there is none.
    public func file(unless isInDoubt: (RelativePath) -> Bool) -> RelativePath? {
        [newest, elsewhere].compactMap { $0 }.first { !isInDoubt($0) }
    }
}
