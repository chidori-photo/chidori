import Foundation
import ChidoriDomain
import ChidoriServices

extension LocalThumbnailFileStore {
    /// Calls `body` with the keys of the thumbnails that were saved before `date`. Finds none
    /// yet.
    public func forEachFolderOfKeys(
        savedBefore date: Date,
        _ body: ([ThumbnailKey]) throws -> Void
    ) throws {}
}
