import Synchronization

/// Counts for each item how often another photo turned out to have taken its file's place
/// (`forgetPictures` of `CatalogIndexer`), so that a read learns that it may have read the earlier one.
///
/// Such a photo has the same size and time, so nothing else shows it (issue #513). A read notes the
/// count right before it opens the file, and its picture is only kept while that is still the count
/// (issue #1462). It grows only with replaced files, which are rare.
///
/// Reads run on threads of their own, so a `Mutex` protects the counts instead of an actor: those
/// threads can't wait for one.
final class ReplacedFiles: Sendable {
    private let counts = Mutex<[Int64: Int]>([:])

    func note(_ itemID: Int64) {
        counts.withLock { $0[itemID, default: 0] += 1 }
    }

    func count(of itemID: Int64) -> Int {
        counts.withLock { $0[itemID] ?? 0 }
    }
}
