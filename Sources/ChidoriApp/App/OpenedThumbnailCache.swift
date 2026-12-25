import Foundation

/// Deletes thumbnail files that the index doesn't know, in the background. Doesn't yet.
final class UncountedThumbnailCleanup: Sendable {
    /// Only tests need this.
    func waitUntilDone() async {}
}

extension AppModel {
    /// Why thumbnails aren't kept, for the settings. Always nil so far.
    var thumbnailCacheProblem: String? { nil }
}
