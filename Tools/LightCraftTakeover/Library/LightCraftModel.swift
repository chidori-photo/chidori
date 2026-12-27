import ChidoriDomain
import Foundation

/// One record of LightCraft. Several can be of the same file.
public struct LightCraftPhoto: Equatable, Sendable {
    public enum Flag: String, Sendable {
        case none, pick, reject
    }

    public let id: UInt64
    /// From the start of the Mac's disk, with the mount point of the volume. LightCraft's own
    /// demo pictures have none.
    public let path: String?
    /// 0 if LightCraft doesn't know it.
    public let fileSize: UInt64
    public let width: UInt32
    public let height: UInt32
    /// As LightCraft wrote it down, such as `2019-07-14T15:21:07`.
    public let captured: String?
    /// Each with those that it is in, from the top.
    public let keywords: [[String]]
    /// Stars, from 0 for none to 5. They aren't taken over, only counted.
    public let rating: UInt8
    public let label: Label?
    public let flag: Flag
    /// In "Recently Deleted".
    public let isDeleted: Bool
    /// LightCraft only showed it while browsing a folder. It was never added to the library.
    public let isBrowsed: Bool
    /// The photo that this one is a virtual copy of.
    public let copyOf: UInt64?
}

public struct LightCraftKeyword: Equatable, Sendable {
    /// The names from the top down to this one, as LightCraft shows them.
    public let path: [String]
    /// The position of the one that it is in, among all keywords of the library.
    public let parent: Int?
    public let synonymCount: Int
    /// It isn't exported like other keywords. chidori has no place for that.
    public let hasExportOptions: Bool
    /// It is the name of a person. chidori has no place for that either.
    public let isPerson: Bool
}

/// LightCraft calls collections albums.
public struct LightCraftAlbum: Equatable, Sendable {
    public let id: UInt64
    public let name: String
    /// The folder that it is in.
    public let parentID: UInt64?
    public let isFolder: Bool
    /// Photos that were put in by hand.
    public let photoCount: Int
    /// The rules of a smart album, as the JSON that LightCraft stores. Their fields and labels
    /// are known, but nobody has looked yet whether chidori has something like them.
    public let rules: Data?
    public let hasCover: Bool
    /// Its place in the list, or that of its photos, was chosen by hand.
    public let isOrderedByHand: Bool
}
