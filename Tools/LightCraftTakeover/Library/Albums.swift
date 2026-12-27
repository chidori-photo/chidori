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
func readAlbums(_ snapshot: Snapshot) throws -> [LightCraftAlbum] {
    var albums: [LightCraftAlbum] = []
    try snapshot.readPart("albums") { reader in
        try reader.members { reader, key in
            let id = try key.id()
            if let last = albums.last, id <= last.id { throw LibraryRefusal.unorderedID(.album, id) }
            albums.append(try readAlbum(&reader, id: id, snapshot.format))
        }
    }
    try requireNextID(snapshot, "next_album", .album, after: albums.last?.id ?? 0)

    let byID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
    for album in albums {
        if let parentID = album.parentID, byID[parentID]?.isFolder != true {
            throw LibraryRefusal.invalidParent(album: album.id)
        }
    }
    /// Those from which following the parents ends at the top.
    var reachTheTop: Set<UInt64> = []
    for album in albums {
        var way: Set<UInt64> = []
        var next: LightCraftAlbum? = album
        while let current = next, !reachTheTop.contains(current.id) {
            guard way.insert(current.id).inserted else { throw LibraryRefusal.albumInsideItself(current.id) }
            next = current.parentID.flatMap { byID[$0] }
        }
        reachTheTop.formUnion(way)
    }
    return albums
}

private func readAlbum(_ reader: inout JSONReader, id: UInt64, _ format: CatalogFormat) throws -> LightCraftAlbum {
    var ownID: UInt64 = 0
    var name = ""
    var parentID: UInt64?
    var isFolder = false
    var photoCount = 0
    var rules: Data?
    var hasCover = false
    var isOrderedByHand = false
    try reader.members(format.album) { reader, key in
        switch key {
        case "id": ownID = try reader.integer()
        case "name": name = try reader.string()
        case "parent": parentID = try reader.null() ? nil : reader.integer()
        case "folder": isFolder = try reader.bool()
        case "photos":
            try reader.elements { reader in
                _ = try reader.integer() as UInt64
                photoCount += 1
            }
        case "smart":
            guard try !reader.null() else { return }
            var again = reader
            try checkFilter(&again, format)
            rules = try reader.data()
        case "cover":
            guard try !reader.null() else { return }
            _ = try reader.integer() as UInt64
            hasCover = true
        case "order":
            guard try !reader.null() else { return }
            _ = try reader.integer() as UInt32
            isOrderedByHand = true
        case "photo_order":
            try reader.elements { reader in
                _ = try reader.integer() as UInt64
                isOrderedByHand = true
            }
        default: try reader.skipValue()
        }
    }
    guard ownID == id else { throw LibraryRefusal.wrongID(.album, id) }
    return LightCraftAlbum(
        id: id, name: name, parentID: parentID, isFolder: isFolder, photoCount: photoCount, rules: rules,
        hasCover: hasCover, isOrderedByHand: isOrderedByHand)
}

/// chidori has no stacks. A wrong ID still means that something damaged the library.
func checkStacks(_ snapshot: Snapshot) throws {
    try snapshot.readPart("stacks") { reader in
        try reader.members { reader, key in
            let id = try key.id()
            var ownID: UInt64?
            try reader.members { reader, key in
                guard case "id" = key else { return try reader.skipValue() }
                ownID = try reader.integer()
            }
            guard ownID == id else { throw LibraryRefusal.wrongID(.stack, id) }
        }
    }
}

func requireNextID(_ snapshot: Snapshot, _ part: String, _ record: LibraryRecord, after last: UInt64) throws {
    try snapshot.readPart(part) { reader in
        let next: UInt64 = try reader.integer()
        guard next > last else { throw LibraryRefusal.usedNextID(record) }
    }
}
