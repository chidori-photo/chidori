import ChidoriDomain
import Foundation

func readLabelNames(_ snapshot: Snapshot) throws -> [Label: String] {
    var names: [Label: String] = [:]
    try snapshot.readPart("label_names") { reader in
        try reader.members { reader, key in
            let label: Label = try knownValue(key.text(), of: "label_names")
            guard names.updateValue(try reader.string(), forKey: label) == nil else {
                throw LibraryRefusal.repeatedKey(file: reader.file, key.source)
            }
        }
    }
    return names
}

/// Reads albums, smart albums and their folders, and refuses what LightCraft would repair.
func readAlbums(_ snapshot: Snapshot) throws -> [UInt64: LightCraftAlbum] {
    var albums: [UInt64: LightCraftAlbum] = [:]
    var last: UInt64?
    try snapshot.readPart("albums") { reader in
        try reader.members { reader, key in
            let id = try key.id()
            if let last, id <= last { throw LibraryRefusal.unorderedID(.album, id) }
            last = id
            let album = try readAlbum(&reader)
            guard album.id == id else { throw LibraryRefusal.wrongID(.album, id) }
            albums[id] = album
        }
    }
    try requireNextID(snapshot, "next_album", .album, after: last ?? 0)
    for id in albums.keys.sorted() { try requireWayToTheTop(from: id, in: albums) }
    return albums
}

/// Refuses an album if following its parents doesn't end at the top, or leads through something
/// that isn't a folder.
func requireWayToTheTop(from id: UInt64, in albums: [UInt64: LightCraftAlbum]) throws {
    var way: Set<UInt64> = []
    var next = albums[id]
    while let current = next {
        guard way.insert(current.id).inserted else { throw LibraryRefusal.albumInsideItself(current.id) }
        next = current.parentID.flatMap { albums[$0] }
        guard current.parentID == nil || next?.isFolder == true else {
            throw LibraryRefusal.invalidParent(album: current.id)
        }
    }
}

func readAlbum(_ reader: inout JSONReader) throws -> LightCraftAlbum {
    var id: UInt64 = 0
    var name = ""
    var parentID: UInt64?
    var isFolder = false
    var photoCount = 0
    var rules: Data?
    var hasCover = false
    var isOrderedByHand = false
    try reader.members(.album) { reader, key in
        switch key {
        case "id": id = try reader.integer()
        case "name": name = try reader.string()
        case "parent": parentID = try reader.null() ? nil : reader.integer()
        case "folder": isFolder = try reader.bool()
        case "photos": photoCount = try countIDs(&reader)
        case "smart": rules = try reader.null() ? nil : readRules(&reader)
        case "cover": hasCover = try (reader.null() ? nil : reader.integer() as UInt64) != nil
        case "order": isOrderedByHand = try (reader.null() ? nil : reader.integer() as UInt32) != nil
        default: _ = try reader.bool()
        }
    }
    return LightCraftAlbum(
        id: id, name: name, parentID: parentID, isFolder: isFolder, photoCount: photoCount, rules: rules,
        hasCover: hasCover, isOrderedByHand: isOrderedByHand)
}

func countIDs(_ reader: inout JSONReader) throws -> Int {
    var count = 0
    try reader.elements { reader in
        _ = try reader.integer() as UInt64
        count += 1
    }
    return count
}

/// The filter of a smart album as it is in the file, after a look at everything in it.
func readRules(_ reader: inout JSONReader) throws -> Data {
    var again = reader
    try checkFilter(&again)
    return try reader.data()
}

/// chidori has no stacks. A wrong ID still means that something damaged the library.
func checkStacks(_ snapshot: Snapshot) throws {
    try snapshot.readPart("stacks") { reader in
        try reader.members { reader, key in
            let id = try key.id()
            guard try readStackID(&reader) == id else { throw LibraryRefusal.wrongID(.stack, id) }
        }
    }
}

func readStackID(_ reader: inout JSONReader) throws -> UInt64 {
    var id: UInt64 = 0
    try reader.members(.stack) { reader, key in
        guard case "id" = key else { return try reader.skipValue() }
        id = try reader.integer()
    }
    return id
}

func requireNextID(_ snapshot: Snapshot, _ part: String, _ record: LibraryRecord, after last: UInt64) throws {
    try snapshot.readPart(part) { reader in
        let next: UInt64 = try reader.integer()
        guard next > last else { throw LibraryRefusal.usedNextID(record) }
    }
}
