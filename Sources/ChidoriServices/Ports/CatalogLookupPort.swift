import ChidoriDomain

/// Reads the catalog's places by ID: its single root folder, a volume or a folder.
///
/// For services that don't need any other catalog reads, such as volume status,
/// large photos and thumbnail requests. `CatalogStore` includes this port.
public protocol CatalogLookup: Sendable {
    /// Returns the catalog's single root folder, or nil before one is added.
    func rootFolder() throws -> RootFolder?
    /// Returns the volume with this catalog ID, if present.
    func volume(id: Int64) throws -> Volume?
    /// Returns the folder with this catalog ID, if present.
    func folder(id: Int64) throws -> Folder?
}
