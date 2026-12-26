/// What the photos of a view come from: a folder, or a smart collection.
///
/// Both have catalog IDs that begin at 1, so an ID alone doesn't say which one is meant.
/// Whoever asks whether something is still the same view compares this, never an ID.
public enum PhotoSource: Hashable, Sendable {
    case folder(Int64)
    /// A smart collection.
    case collection(Int64)

    public var folderID: Int64? {
        if case .folder(let id) = self { id } else { nil }
    }

    /// The ID of the smart collection.
    public var collectionID: Int64? {
        if case .collection(let id) = self { id } else { nil }
    }
}

/// A folder or a smart collection as the catalog had it when its photos were read.
public enum OpenedSource: Equatable, Sendable {
    case folder(Folder)
    case collection(CollectionReference)

    public var source: PhotoSource {
        switch self {
        case .folder(let folder): .folder(folder.id)
        case .collection(let collection): .collection(collection.id)
        }
    }

    public var folder: Folder? {
        if case .folder(let folder) = self { folder } else { nil }
    }
}
