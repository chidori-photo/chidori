import Synchronization

/// Counts for each item how often another photo turned out to have taken its file's place
/// (`forgetPictures` of `CatalogIndexer`), so that a picture that is under way then isn't kept.
///
/// Such a photo has the same size and time, so nothing else shows it (issue #513). The count is
/// compared twice (issue #1462):
/// - Loading a picture notes it when it starts, and the picture is only kept while that is still
///   the count. The read may wait long for its turn, and the catalog may not have saved yet which
///   item the file is.
/// - Each read notes it right before it opens the file. If it changed by the end, the read may
///   show the earlier photo, so the file is read once more.
///
/// It grows only with replaced files, which are rare.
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
