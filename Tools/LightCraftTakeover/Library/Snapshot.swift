import Foundation

/// Where everything is in the clone's `catalog.snap` and its segments.
struct Snapshot: Sendable {
    /// One of the files that hold the photos, in the order of their IDs.
    struct Segment: Equatable, Sendable {
        let name: String
        /// Its photos have this ID or a higher one, but lower ones than the next segment.
        let firstID: UInt64
        let photoCount: UInt64
        let size: UInt64
        let checksum: UInt32
    }

    private static func keys(of layout: SnapshotLayout) -> Set<String> {
        let always: Set = ["format", "version", "seq", "catalog"]
        return switch layout {
        case .oneFile: always
        // `defaults` is what the photos' edits leave out, which the takeover doesn't need.
        // `photos` is only their number.
        case .segments: always.union(["defaults", "segments", "photos"])
        }
    }

    private static let catalogKeys: Set = [
        "photos", "albums", "next_photo", "next_album", "stacks", "next_stack", "label_names", "browsed",
        "keyword_list", "folder_records", "grids",
    ]
    private static let requiredCatalogKeys: Set = ["photos", "albums", "next_photo", "next_album", "next_stack"]

    private let folder: URL
    private let file: MappedFile
    /// The number of the last change that the snapshot has.
    let sequence: UInt64
    /// The parts of the catalog itself, by their names.
    private let catalog: [String: Range<Int>]
    /// `nil` if the snapshot has the photos itself.
    private let segments: [Segment]?
    let format: CatalogFormat

    init(_ clone: LibraryClone) throws {
        folder = clone.folder
        let file = try MappedFile(clone.folder, LibraryFile.snapshot)
        self.file = file
        let places = try file.read { reader in
            let places = try file.places(in: &reader)
            try reader.finish()
            return places
        }
        func value<Value>(_ key: String, _ read: (inout JSONReader) throws -> Value) throws -> Value {
            try file.read(key, of: places, read)
        }
        try requireFormat("lightcraft-catalog", value("format") { try $0.string() }, in: file.name)
        let version: UInt32 = try value("version") { try $0.integer() }
        let layout: SnapshotLayout = places["segments"] == nil ? .oneFile : .segments
        guard let format = CatalogFormat.all.first(where: { $0.version == version && $0.layout == layout }) else {
            throw LibraryRefusal.unsupportedLayout(version: version, layout)
        }
        self.format = format
        try requireKeys(places, known: Self.keys(of: layout), required: Self.keys(of: layout), in: file.name)
        sequence = try value("seq") { try $0.integer() }
        let catalog = try value("catalog") { try file.places(in: &$0) }
        try requireKeys(catalog, known: Self.catalogKeys, required: Self.requiredCatalogKeys, in: file.name)
        self.catalog = catalog

        switch layout {
        case .oneFile:
            guard !clone.hasSegmentsFolder else { throw LibraryRefusal.photosInBothPlaces }
            segments = nil
        case .segments:
            let segments = try value("segments", Self.readSegments)
            let expected: UInt64 = try value("photos") { try $0.integer() }
            let found = segments.reduce(0 as UInt64) { $0 &+ $1.photoCount }
            guard found == expected else { throw LibraryRefusal.wrongPhotoCount(expected: expected, found: found) }
            self.segments = segments
            try readPart("photos") { reader in
                try reader.members { _, _ in throw LibraryRefusal.photosInBothPlaces }
            }
        }
    }

    /// Reads a part of the catalog, such as `albums`. LightCraft leaves empty ones out, and then
    /// `body` isn't called.
    func readPart(_ name: String, _ body: (inout JSONReader) throws -> Void) throws {
        guard let place = catalog[name] else { return }
        try file.read(place, body)
    }

    /// Calls `body` for each photo, which it has to read or skip.
    ///
    /// Every segment is compared with what the snapshot says about it, each time it is read.
    func forEachPhoto(_ body: (inout JSONReader, _ id: UInt64) throws -> Void) throws {
        var last: UInt64?
        func inOrder(_ id: UInt64) throws {
            // LightCraft writes them like this. So no ID can be there twice, without remembering all.
            if let last, id <= last { throw LibraryRefusal.unorderedID(.photo, id) }
            last = id
        }
        guard let segments else {
            return try readPart("photos") { reader in
                try reader.members { reader, key in
                    let id = try key.id()
                    try inOrder(id)
                    try body(&reader, id)
                }
            }
        }
        for (position, segment) in segments.enumerated() {
            let next = position + 1 < segments.count ? segments[position + 1].firstID : nil
            var count: UInt64 = 0
            try read(segment) { reader in
                try reader.members { reader, key in
                    let id = try key.id()
                    try inOrder(id)
                    guard id >= segment.firstID, next.map({ id < $0 }) ?? true else {
                        throw LibraryRefusal.damagedSegment(segment.name, .idRange)
                    }
                    count += 1
                    try body(&reader, id)
                }
            }
            guard count == segment.photoCount else { throw LibraryRefusal.damagedSegment(segment.name, .photoCount) }
        }
    }

    /// Checks a segment's file, and hands out a reader that is at its photos.
    private func read(_ segment: Segment, _ body: (inout JSONReader) throws -> Void) throws {
        let file: MappedFile
        do {
            file = try MappedFile(folder, segment.name)
        } catch LibraryRefusal.failed(_, errno: ENOENT) {
            throw LibraryRefusal.damagedSegment(segment.name, .missing)
        }
        guard UInt64(file.data.count) == segment.size else {
            throw LibraryRefusal.damagedSegment(segment.name, .size)
        }
        guard file.data.withUnsafeBytes(crc32) == segment.checksum else {
            throw LibraryRefusal.damagedSegment(segment.name, .checksum)
        }
        let places = try file.read { reader in
            let places = try file.places(in: &reader)
            try reader.finish()
            return places
        }
        let keys: Set = ["format", "version", "photos"]
        try requireKeys(places, known: keys, required: keys, in: file.name)
        try requireFormat("lightcraft-catalog-segment", file.read("format", of: places) { try $0.string() }, in: file.name)
        let version: UInt32 = try file.read("version", of: places) { try $0.integer() }
        guard version == format.version else { throw LibraryRefusal.unsupportedLayout(version: version, .segments) }
        try file.read("photos", of: places, body)
    }

    private static func readSegments(_ reader: inout JSONReader) throws -> [Segment] {
        var segments: [Segment] = []
        var names: Set<String> = []
        try reader.elements { reader in
            var name = ""
            var firstID: UInt64 = 0
            var photoCount: UInt64 = 0
            var size: UInt64 = 0
            var checksum: UInt32 = 0
            try reader.members(.segment) { reader, key in
                switch key {
                case "name": name = try reader.string()
                case "first": firstID = try reader.integer()
                case "photos": photoCount = try reader.integer()
                case "bytes": size = try reader.integer()
                default: checksum = try reader.integer()
                }
            }
            // Such as `segments/7-3.json`. Nothing else, or a name could lead out of the clone.
            guard name.wholeMatch(of: /segments\/[0-9-]{1,64}\.json/) != nil, names.insert(name).inserted,
                  segments.last.map({ $0.firstID < firstID }) ?? true else {
                throw LibraryRefusal.invalidSegmentList(name)
            }
            segments.append(Segment(name: name, firstID: firstID, photoCount: photoCount, size: size, checksum: checksum))
        }
        return segments
    }
}

private func requireFormat(_ known: String, _ format: String, in file: String) throws {
    guard format == known else { throw LibraryRefusal.unknownFormat(file: file, format) }
}

private func requireKeys(
    _ places: [String: Range<Int>], known: Set<String>, required: Set<String>, in file: String
) throws {
    // Sorted, so that the same file always gets the same answer.
    if let key = Set(places.keys).subtracting(known).min() { throw LibraryRefusal.unknownKey(file: file, key) }
    if let key = required.subtracting(places.keys).min() { throw LibraryRefusal.missingKey(file: file, key) }
}
