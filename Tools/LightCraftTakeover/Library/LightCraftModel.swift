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
    public internal(set) var path: String?
    /// 0 if LightCraft doesn't know it.
    public internal(set) var fileSize: UInt64
    public internal(set) var width: UInt32
    public internal(set) var height: UInt32
    /// As LightCraft wrote it down, such as `2019-07-14T15:21:07`.
    public internal(set) var captured: String?
    /// Each with those that it is in, from the top.
    public internal(set) var keywords: [[String]]
    /// The same as LightCraft stores them, which is what its rules look at.
    public internal(set) var storedKeywords: [String]
    /// Stars, from 0 for none to 5. They aren't taken over, only counted.
    public internal(set) var rating: UInt8
    public internal(set) var label: Label?
    public internal(set) var flag: Flag
    /// In "Recently Deleted".
    public internal(set) var isDeleted: Bool
    /// LightCraft only showed it while browsing a folder. It was never added to the library.
    public internal(set) var isBrowsed: Bool
    /// The photo that this one is a virtual copy of.
    public internal(set) var copyOf: UInt64?
    /// When LightCraft first knew the photo, in seconds since 1970. A virtual copy has it from its
    /// original. `nil` if LightCraft wrote down something that is no time.
    public internal(set) var imported: Int64?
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
    public internal(set) var name: String
    /// The folder that it is in.
    public internal(set) var parentID: UInt64?
    public internal(set) var isFolder: Bool
    /// Photos that were put in by hand.
    public internal(set) var photoCount: Int
    /// The rules of a smart album, as the JSON that LightCraft stores. Their fields and labels
    /// are known, but nobody has looked yet whether chidori has something like them.
    public internal(set) var rules: Data?
    public internal(set) var hasCover: Bool
    /// Its place in the list was chosen by hand.
    public internal(set) var isOrderedByHand: Bool
}
