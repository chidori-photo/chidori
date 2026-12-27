import ChidoriDomain

/// What two files with the same content have in common, and what a listing and the details of a
/// photo already say. Files without dimensions, for example those that can't be read, are compared
/// only with each other, although one of them can have the content of a file with dimensions.
public struct FileShape: Hashable, Sendable {
    public let fileSize: Int64
    public let width: Int?
    public let height: Int?

    public init(fileSize: Int64, width: Int?, height: Int?) {
        self.fileSize = fileSize
        self.width = width
        self.height = height
    }

    init(_ item: MediaItem) {
        let (width, height): (Int?, Int?) = switch item.metadata {
        case .photo(let photo): (photo.width, photo.height)
        case .video(let video): (video.width, video.height)
        case .unsupported: (nil, nil)
        }
        self.init(fileSize: item.fileSize, width: width, height: height)
    }
}

/// A place in the list of all items, sorted by their size and then by their ID.
public struct SizePosition: Equatable, Sendable {
    public let fileSize: Int64
    public let itemID: Int64

    /// After the empty files, which have no content that could be copied.
    public static let beforeAll = SizePosition(fileSize: 0, itemID: .max)

    /// Before the first item of this size.
    static func beforeAll(ofSize fileSize: Int64) -> SizePosition {
        SizePosition(fileSize: fileSize - 1, itemID: .max)
    }

    public init(fileSize: Int64, itemID: Int64) {
        self.fileSize = fileSize
        self.itemID = itemID
    }
}

/// An item that isn't the only one of its size.
public struct ItemOfSharedSize: Equatable, Sendable {
    public let id: Int64
    public let shape: FileShape
    public let hasFingerprint: Bool

    public init(id: Int64, shape: FileShape, hasFingerprint: Bool) {
        self.id = id
        self.shape = shape
        self.hasFingerprint = hasFingerprint
    }
}

/// What `CatalogStore.itemsOfSharedSizes` found in one step.
public struct SharedSizesStep: Equatable, Sendable {
    public let items: [ItemOfSharedSize]
    /// Where the next step goes on, or nil if this was the last one.
    public let last: SizePosition?

    public init(items: [ItemOfSharedSize], last: SizePosition?) {
        self.items = items
        self.last = last
    }
}
