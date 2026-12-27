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

    private let folder: URL
    private let file: MappedFile
    /// The number of the last change that the snapshot has.
    let sequence: UInt64
    /// The parts of the catalog itself, by their names.
    private let catalog: [String: Range<Int>]
    private let segments: [Segment]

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
        // First, because every build has other names.
        let version: UInt32 = try value("version") { try $0.integer() }
        guard version == CatalogFormat.version else { throw LibraryRefusal.unsupportedVersion(file: file.name, version) }
        try MemberNames.snapshot.check(places.keys, file: file.name)
        sequence = try value("seq") { try $0.integer() }
        catalog = try value("catalog") { try file.places(in: &$0) }
        try MemberNames.catalog.check(catalog.keys, file: file.name)

        segments = try value("segments", Self.readSegments)
        let expected: UInt64 = try value("photos") { try $0.integer() }
        let found = segments.reduce(0 as UInt64) { $0 &+ $1.photoCount }
        guard found == expected else { throw LibraryRefusal.wrongPhotoCount(expected: expected, found: found) }
        try readPart("photos") { reader in
            try reader.members { _, _ in throw LibraryRefusal.photosInBothPlaces }
        }
    }

    /// Reads a part of the catalog, such as `albums`. LightCraft leaves empty ones out, and then
    /// `body` isn't called.
    func readPart(_ name: String, _ body: (inout JSONReader) throws -> Void) throws {
        guard let place = catalog[name] else { return }
        try file.read(place, body)
    }

    /// Calls `body` for each photo in the segments, which it has to read or skip. The changes in the
    /// log aren't made yet.
    ///
    /// Every segment is compared with what the snapshot says about it, each time it is read.
    func forEachPhoto(_ body: (inout JSONReader, _ id: UInt64) throws -> Void) throws {
        var last: UInt64?
        func inOrder(_ id: UInt64) throws {
            // LightCraft writes them like this. So no ID can be there twice, without remembering all.
            if let last, id <= last { throw LibraryRefusal.unorderedID(.photo, id) }
            last = id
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
        try requireNextID(self, "next_photo", .photo, after: last ?? 0)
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
        try MemberNames.segmentFile.check(places.keys, file: file.name)
        try requireFormat("lightcraft-catalog-segment", file.read("format", of: places) { try $0.string() }, in: file.name)
        let version: UInt32 = try file.read("version", of: places) { try $0.integer() }
        guard CatalogFormat.segmentVersions.contains(version) else {
            throw LibraryRefusal.unsupportedVersion(file: file.name, version)
        }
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
