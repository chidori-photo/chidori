import ChidoriDomain
import Foundation

/// A change in the log, as far as the takeover needs it. Each has the whole new value, never a
/// difference to the old one.
enum Change {
    case addPhoto(LightCraftPhoto)
    case removePhoto(UInt64)
    /// Without an edit, it is one that the takeover doesn't need, such as another exposure.
    case editPhoto(UInt64, PhotoEdit?)
    case addAlbum(LightCraftAlbum)
    case removeAlbum(UInt64)
    case editAlbum(UInt64, AlbumEdit)
    case nameLabel(Label, String?)
    case listKeyword(String, KeywordInfo?)
    case labelFolder(String, Label?)
    /// Several that belong together, in order.
    case batch([Change])
    /// Of stacks, or when a folder was browsed.
    case unneeded
}

enum PhotoEdit {
    case path(String?)
    case content(width: UInt32, height: UInt32, fileSize: UInt64)
    case captured(String?)
    /// As they are stored.
    case keywords([String])
    case rating(UInt8)
    case label(Label?)
    case flag(LightCraftPhoto.Flag)
    case isDeleted(Bool)
    case isBrowsed(Bool)
}

enum AlbumEdit {
    case name(String)
    case parent(UInt64?)
    case order(isByHand: Bool)
    case photos(count: Int)
    case cover(isChosen: Bool)
    case rules(Data)
}

extension LightCraftPhoto {
    mutating func apply(_ edit: PhotoEdit) {
        switch edit {
        case .path(let path): self.path = path
        case .content(let width, let height, let fileSize):
            (self.width, self.height, self.fileSize) = (width, height, fileSize)
        case .captured(let captured): self.captured = captured
        case .keywords(let stored): (keywords, storedKeywords) = (keywordsByLevels(stored), stored)
        case .rating(let rating): self.rating = rating
        case .label(let label): self.label = label
        case .flag(let flag): self.flag = flag
        case .isDeleted(let isDeleted): self.isDeleted = isDeleted
        case .isBrowsed(let isBrowsed): self.isBrowsed = isBrowsed
        }
    }
}

/// Reads a change such as `{"op":"setLabel","id":7,"label":"red"}`. One that isn't known, or that has
/// other members than it should, is refused.
func readChange(_ reader: inout JSONReader) throws -> Change {
    var ahead = reader
    var kind: String?
    try ahead.members { ahead, key in
        if case "op" = key { kind = try ahead.string() } else { try ahead.skipValue() }
    }
    guard let kind else { throw LibraryRefusal.missingKey(file: reader.file, "op") }
    guard let names = MemberNames.changes[kind] else { throw LibraryRefusal.unknownValue(field: "op", kind) }

    var id: UInt64 = 0
    var width: UInt32 = 0, height: UInt32 = 0, fileSize: UInt64 = 0
    /// Set by the member that says what kind of change it is.
    var change: Change?
    var photoEdit: PhotoEdit?
    var albumEdit: AlbumEdit?
    var label: Label?
    var text: String?
    var keywordInfo: KeywordInfo?
    try reader.members(names) { reader, key in
        switch (kind, key) {
        case (_, "op"): try reader.skipValue()
        case (_, "id"): id = try reader.integer()

        case ("addPhoto", _): change = .addPhoto(try readPhoto(&reader))
        case ("setRating", _): photoEdit = .rating(try reader.integer())
        case ("setFlag", _): photoEdit = .flag(try knownValue(reader.string(), of: "flag"))
        case ("setLabel", _): photoEdit = .label(try reader.null() ? nil : knownValue(reader.string(), of: "label"))
        case ("setMeta", _): photoEdit = .keywords(try readKeywords(&reader))
        case ("setDeleted", _): photoEdit = .isDeleted(try reader.bool())
        case ("setLocal", _): photoEdit = .isBrowsed(try reader.bool())
        case ("setCaptured", _): photoEdit = .captured(try reader.null() ? nil : reader.string())
        case ("setFile", "source"), ("relink", "source"): photoEdit = .path(try readPath(&reader))
        case ("setContent", "width"): width = try reader.integer()
        case ("setContent", "height"): height = try reader.integer()
        case ("setContent", "file_size"): fileSize = try reader.integer()

        case ("addAlbum", _): change = .addAlbum(try readAlbum(&reader))
        case ("renameAlbum", _): albumEdit = .name(try reader.string())
        case ("moveAlbum", _): albumEdit = .parent(try reader.null() ? nil : reader.integer())
        case ("setAlbumOrder", _):
            albumEdit = .order(isByHand: try (reader.null() ? nil : reader.integer() as UInt32) != nil)
        case ("setAlbumPhotos", _): albumEdit = .photos(count: try countIDs(&reader))
        case ("setAlbumCover", _):
            albumEdit = .cover(isChosen: try (reader.null() ? nil : reader.integer() as UInt64) != nil)
        case ("setAlbumRules", _): albumEdit = .rules(try readRules(&reader))

        case ("setLabelName", "label"): label = try knownValue(reader.string(), of: "label")
        case ("setLabelName", _), ("setKeyword", "path"): text = try reader.null() ? nil : reader.string()
        case ("setKeyword", _): keywordInfo = try reader.null() ? nil : readKeywordInfo(&reader)
        case ("setFolderRecord", "folder"): text = try reader.string()
        case ("setFolderRecord", _): label = try reader.null() ? nil : readFolderLabel(&reader)
        case ("batch", _):
            var changes: [Change] = []
            try reader.elements { reader in changes.append(try readChange(&reader)) }
            change = .batch(changes)
        default: try reader.skipValue()
        }
    }
    if let change { return change }
    if let albumEdit { return .editAlbum(id, albumEdit) }
    switch kind {
    case "removePhoto": return .removePhoto(id)
    case "setContent": return .editPhoto(id, .content(width: width, height: height, fileSize: fileSize))
    case "removeAlbum": return .removeAlbum(id)
    case "addStack", "removeStack", "setStack", "setBrowsed": return .unneeded
    case "setLabelName":
        guard let label else { throw reader.unreadable }
        return .nameLabel(label, text)
    case "setKeyword":
        guard let text else { throw reader.unreadable }
        return .listKeyword(text, keywordInfo)
    case "setFolderRecord":
        guard let text else { throw reader.unreadable }
        return .labelFolder(text, label)
    // All others are for a photo.
    default: return .editPhoto(id, photoEdit)
    }
}
