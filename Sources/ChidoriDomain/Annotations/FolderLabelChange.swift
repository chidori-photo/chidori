/// What setting or removing the color labels of folders really changed.
///
/// A folder is known by its ID, so it doesn't matter if it is missing or has another name or place by now.
public struct FolderLabelChange: Equatable, Sendable {
    public struct Folder: Hashable, Sendable {
        public let folderID: Int64
        public let before: Label?
        public let after: Label?

        public init(folderID: Int64, before: Label?, after: Label?) {
            self.folderID = folderID
            self.before = before
            self.after = after
        }
    }

    /// Each one once. Folders that already had the label aren't here.
    public let folders: [Folder]

    public init(folders: [Folder]) { self.folders = folders }
}
