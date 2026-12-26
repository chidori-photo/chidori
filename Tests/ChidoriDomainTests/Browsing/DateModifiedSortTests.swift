// Covers features/browsing/sort-order.feature.
import Testing
import ChidoriDomain

@Test func dateModifiedSortsByFileModificationDateAndIgnoresCaptureDates() throws {
    let order = try #require(FolderSortOrder(rawValue: "dateModified"))
    let stored = try #require(order.stored)
    func item(
        id: Int64, name: String, kind: MediaKind = .photo,
        captureDate: Int64? = nil, modifiedAt: Int64
    ) throws -> MediaItem {
        let metadata: TechnicalMetadata = switch kind {
        case .photo: .photo(try PhotoMetadata(captureDate: captureDate))
        case .video: .video(try VideoMetadata(
            captureDate: captureDate, durationMilliseconds: 1_000, codec: "hvc1"))
        case .unsupported: .unsupported
        }
        return try MediaItem(
            id: id, volumeID: 1, folderID: 1, kind: kind,
            path: try RelativePath("Library/\(name)"), metadata: metadata,
            fileSize: 100, modifiedAt: modifiedAt, dateAdded: 1,
            contentFingerprint: nil
        )
    }
    let items = [
        try item(id: 1, name: "old-with-capture.jpg", captureDate: 9_000, modifiedAt: 100),
        try item(id: 2, name: "new-without-capture.jpg", modifiedAt: 500),
        try item(id: 3, name: "middle-with-capture.jpg", captureDate: 100, modifiedAt: 300),
        try item(id: 4, name: "clip.mkv", kind: .video, captureDate: 8_000, modifiedAt: 400),
        try item(id: 5, name: "other.raw", kind: .unsupported, modifiedAt: 600),
    ]
    #expect(FolderSort.sorted(items, by: stored).map(\.id) == [5, 2, 4, 3, 1])
}
