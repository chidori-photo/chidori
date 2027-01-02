import ChidoriDomain

/// What finding the smart collections that lose photos with new folder names reads from the catalog.
public protocol CollectionLossCatalog: Sendable {
    /// Counts what each smart collection with a rule about the path, its own or in one that it uses, finds in
    /// the folders of `changes`, with their paths from and to, by the same query that finds its photos. It
    /// makes no difference whether the catalog has the old or the new names. Collections that can't be
    /// read are left out. It changes nothing.
    func collectionLosses(of changes: [FolderPathChange]) async throws -> CollectionLosses
}
