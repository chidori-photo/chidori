/// A directory in the root-folder tree with its coverage state (decision 0015).
///
/// Index state changes go through `transitionIndexState(to:)`, which enforces
/// the legal transition table in `IndexState` (domain invariant D19). Volume
/// online/offline state is a separate concern.
public struct Folder: Hashable, Sendable {
    public let id: Int64
    public let volumeID: Int64
    public let parentID: Int64?
    public let path: RelativePath
    public private(set) var indexState: IndexState
    public private(set) var colorLabel: Label?

    public init(
        id: Int64,
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        indexState: IndexState,
        colorLabel: Label? = nil
    ) {
        self.id = id
        self.volumeID = volumeID
        self.parentID = parentID
        self.path = path
        self.indexState = indexState
        self.colorLabel = colorLabel
    }

    /// Applies a color label change; nil clears the label.
    public mutating func setColorLabel(_ label: Label?) {
        colorLabel = label
    }

    /// The folder name shown in the UI: the last component of its path.
    public var displayName: String {
        path.lastComponent
    }

    /// Whether this folder is the catalog's single root folder.
    public var isRoot: Bool {
        parentID == nil
    }

    /// Applies a legal index-state transition.
    /// - Throws: `CatalogError.invalidIndexTransition` when the transition is
    ///   not allowed, leaving `indexState` unchanged.
    public mutating func transitionIndexState(to next: IndexState) throws {
        guard indexState.canTransition(to: next) else {
            throw CatalogError.invalidIndexTransition(from: indexState, to: next)
        }
        indexState = next
    }
}
