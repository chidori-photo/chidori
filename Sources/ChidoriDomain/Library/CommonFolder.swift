/// The folder that all of some photos are in, or in folders below it.
///
/// It only tells the user where a change was. Nothing is found or changed by it.
public struct CommonFolder: Equatable, Sendable {
    /// Nil if none of the photos is directly in it, because only photos say what the ID of a folder is.
    public let id: Int64?
    public let path: RelativePath

    public init(id: Int64?, path: RelativePath) {
        self.id = id
        self.path = path
    }

    /// Nil without photos, or if they have no folder in common.
    ///
    /// There can be 100,000 photos, one after the other in another folder. So a path is only taken
    /// apart when the photos before had less in common than it seemed.
    public init?(of items: some Sequence<MediaItem>) {
        var common: CommonFolder?
        var lastFolderID: Int64?
        for item in items where item.folderID != lastFolderID {
            lastFolderID = item.folderID
            if let found = common, item.path.isInside(found.path),
               found.id != nil || item.path.canonicalFolder != found.path.canonicalKey {
                continue
            }
            guard let folder = CommonFolder(of: item) else { return nil }
            guard let before = common else {
                common = folder
                continue
            }
            common = before.shared(with: folder)
            if common == nil { return nil }
        }
        guard let common else { return nil }
        self = common
    }

    private init?(of item: MediaItem) {
        let folders = RelativePath.components(of: item.path.displayPath).dropLast()
        guard let path = try? RelativePath(folders.joined(separator: "/")) else { return nil }
        self.init(id: item.folderID, path: path)
    }

    /// The nearest folder that both are in, or are themselves.
    public func shared(with other: CommonFolder) -> CommonFolder? {
        if path.canonicalKey == other.path.canonicalKey {
            return CommonFolder(id: id ?? other.id, path: path)
        }
        if other.path.isInside(path) { return self }
        if path.isInside(other.path) { return other }
        let count = zip(
            RelativePath.components(of: path.canonicalKey), RelativePath.components(of: other.path.canonicalKey)
        ).prefix { $0 == $1 }.count
        let names = RelativePath.components(of: path.displayPath).prefix(count)
        // Without a name in common, there is no path, and this is nil.
        return (try? RelativePath(names.joined(separator: "/"))).map { CommonFolder(id: nil, path: $0) }
    }
}
