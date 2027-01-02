import ChidoriDomain

/// What finding the smart collections that lose photos with new folder names reads from the catalog.
public protocol CollectionLossCatalog: Sendable {
    /// Counts what each smart collection finds in the renamed folders, with their paths from and to, by the
    /// same query that finds its photos. Where one of them is inside another, its new path comes about one new
    /// name at a time (`[FolderPathChange].steps`), and each step counts for the folder whose name it gives. Only
    /// collections with a rule about the path, their own or in one that they use, can differ, and of those only
    /// ones with a text that a new name can matter to. It makes no difference whether the catalog has the old or
    /// the new names. Each collection is counted only with the names that came since it was made
    /// (`[FolderRenames].changes`). Collections that can't be read are left out. It changes nothing.
    func collectionLosses(of renames: [FolderRenames]) async throws -> CollectionLosses
}
