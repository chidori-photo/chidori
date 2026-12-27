import ChidoriDomain

/// A folder that LightCraft has a color label for. It needn't have photos.
public struct LightCraftFolder: Equatable, Sendable {
    /// From the start of the Mac's disk, like a photo's path.
    public let path: String
    public let label: Label
}
