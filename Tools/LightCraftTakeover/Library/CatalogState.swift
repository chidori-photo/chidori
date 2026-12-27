import ChidoriDomain
import Foundation

/// What the snapshot has, with the changes in the log made. The photos in the segments aren't in
/// here, only what the log does to them.
struct CatalogState {
    private(set) var albums: [UInt64: LightCraftAlbum]
    private(set) var labelNames: [Label: String]
    /// By the path as LightCraft compares it.
    private(set) var listedKeywords: [ExactText: ListedKeyword]
    /// By the path as LightCraft compares it.
    private(set) var folderLabels: [ExactText: Label]
    private(set) var photos = LoggedPhotos()

    init(_ snapshot: Snapshot) throws {
        albums = try readAlbums(snapshot)
        labelNames = try readLabelNames(snapshot)
        listedKeywords = try readKeywordList(snapshot)
        folderLabels = try readFolderLabels(snapshot)
        try checkStacks(snapshot)
    }

    /// Makes a change as `Catalog::apply` does it. LightCraft only writes down what worked, so one
    /// that doesn't work here means that something is missing.
    mutating func apply(_ change: Change, line: Int) throws {
        let impossible = LibraryRefusal.impossibleChange(line: line)
        switch change {
        case .addPhoto(let photo): try photos.add(photo, line: line)
        case .removePhoto(let id): try photos.remove(id, line: line)
        case .editPhoto(let id, let edit): try photos.edit(id, edit, line: line)
        case .addAlbum(let album):
            guard albums.updateValue(album, forKey: album.id) == nil else { throw impossible }
            try requireWayToTheTop(from: album.id, in: albums)
        case .removeAlbum(let id):
            guard albums.removeValue(forKey: id) != nil, !albums.values.contains(where: { $0.parentID == id }) else {
                throw impossible
            }
        case .editAlbum(let id, let edit):
            guard var album = albums[id] else { throw impossible }
            switch edit {
            case .name(let name): album.name = name
            case .parent(let parentID):
                // Its place was among the others in the old folder.
                if album.parentID != parentID { album.isOrderedByHand = false }
                album.parentID = parentID
            case .order(let isByHand): album.isOrderedByHand = isByHand
            case .photos(let count): album.photoCount = count
            case .cover(let isChosen): album.hasCover = isChosen
            case .rules(let rules):
                guard album.rules != nil else { throw impossible }
                album.rules = rules
            }
            albums[id] = album
            if case .parent = edit { try requireWayToTheTop(from: id, in: albums) }
        case .nameLabel(let label, let name): labelNames[label] = name.flatMap(trimmedAsInLightCraft)
        case .listKeyword(let path, let info):
            let levels = keywordLevels(path)
            guard !levels.isEmpty else { throw impossible }
            listedKeywords[comparedPath(levels)] = info.map { ListedKeyword(levels: levels, info: $0) }
        case .labelFolder(let path, let label): folderLabels[ExactText(text: folderKey(path))] = label
        case .batch(let changes): for change in changes { try apply(change, line: line) }
        case .unneeded: break
        }
    }
}

/// What the log does to photos. Nobody knows which photos the segments have before they are read, so
/// `forEach` finds out whether the changes were possible.
struct LoggedPhotos: Sendable {
    private enum State: Sendable {
        /// It is in a segment, and gets these.
        case edited([PhotoEdit])
        case added(LightCraftPhoto)
        case removed
    }

    private struct Entry: Sendable {
        /// Of its first change.
        let line: Int
        /// Whether that change needs it to be in a segment, or not to be there.
        let isInSegment: Bool
        var state: State
    }

    private var entries: [UInt64: Entry] = [:]

    fileprivate mutating func add(_ photo: LightCraftPhoto, line: Int) throws {
        if let entry = entries[photo.id] {
            // After it was removed, such as by Undo.
            guard case .removed = entry.state else { throw LibraryRefusal.impossibleChange(line: line) }
        }
        entries[photo.id, default: Entry(line: line, isInSegment: false, state: .removed)].state = .added(photo)
    }

    fileprivate mutating func remove(_ id: UInt64, line: Int) throws {
        if case .removed = entries[id]?.state { throw LibraryRefusal.impossibleChange(line: line) }
        entries[id, default: Entry(line: line, isInSegment: true, state: .removed)].state = .removed
    }

    fileprivate mutating func edit(_ id: UInt64, _ edit: PhotoEdit?, line: Int) throws {
        switch entries[id, default: Entry(line: line, isInSegment: true, state: .edited([]))].state {
        case .edited(let edits):
            entries[id, default: Entry(line: line, isInSegment: true, state: .edited([]))].state
                = .edited(edits + [edit].compactMap(\.self))
        case .added(var photo):
            if let edit { photo.apply(edit) }
            entries[id]?.state = .added(photo)
        case .removed: throw LibraryRefusal.impossibleChange(line: line)
        }
    }

    /// Calls `body` for each photo of the library by ascending ID: those of the segments with their
    /// changes, and those that are only in the log.
    func forEach(in snapshot: Snapshot, _ body: (LightCraftPhoto) throws -> Void) throws {
        var added = entries.values.compactMap { if case .added(let photo) = $0.state { photo } else { nil } }
            .sorted { $0.id > $1.id }
        var expected = entries.filter(\.value.isInSegment).mapValues(\.line)
        try snapshot.forEachPhoto { reader, id in
            while let photo = added.last, photo.id < id {
                added.removeLast()
                try body(photo)
            }
            var photo = try readPhoto(&reader)
            guard photo.id == id else { throw LibraryRefusal.wrongID(.photo, id) }
            guard let entry = entries[id] else { return try body(photo) }
            guard entry.isInSegment else { throw LibraryRefusal.impossibleChange(line: entry.line) }
            expected[id] = nil
            guard case .edited(let edits) = entry.state else { return }
            for edit in edits { photo.apply(edit) }
            try body(photo)
        }
        if let line = expected.values.min() { throw LibraryRefusal.impossibleChange(line: line) }
        for photo in added.reversed() { try body(photo) }
    }
}
