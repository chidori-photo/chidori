import ChidoriDomain

/// Use case that sets or clears a folder's color label.
public struct SetFolderColorLabel: Sendable {
    private let writer: any CatalogWriter

    public init(writer: any CatalogWriter) {
        self.writer = writer
    }

    public func execute(folderID: Int64, label: Label?) throws -> Folder {
        try writer.setFolderColorLabel(folderID: folderID, label: label)
    }
}

/// Use case that sets or clears the color labels of a batch of media items.
public struct SetMediaItemColorLabels: Sendable {
    private let writer: any CatalogWriter

    public init(writer: any CatalogWriter) {
        self.writer = writer
    }

    public func execute(ids: [Int64], label: Label?) throws -> [MediaItem] {
        try writer.setMediaItemColorLabels(ids: ids, label: label)
    }
}
