import ChidoriDomain

/// What finding the smart collections that lose photos with new folder names reads from the catalog.
public protocol CollectionLossCatalog: Sendable {
    /// Counts what each smart collection finds in the folders of `changes`, with their paths from and to, by the
    /// same query that finds its photos. Only collections with a rule about the path, their own or in one that
    /// they use, can differ, and of those only ones with a text that one of the names can matter to. It
    /// makes no difference whether the catalog has the old or the new names. Collections that can't be
    /// read are left out. It changes nothing.
    func collectionLosses(of changes: [FolderPathChange]) async throws -> CollectionLosses
}
