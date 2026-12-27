// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB
import Testing
@testable import LightCraftTakeover

/// Made-up libraries that are out of sync in every way that the design of #470 names, with few
/// names, sizes and dates, so that they collide all the time.
///
/// What has to be given is decided here once more, in the simplest way: each record is compared with
/// each item. Two texts are the same name to Swift however their accents are stored, so only case
/// needs a look. Below a folder with two names, it is the other way round: every byte counts.
@Suite struct RandomTakeoverTests {
    private struct Item {
        let id: Int64
        let key: String
        let size: Int64
        let width: Int?
        let height: Int?
        let captured: Int64?
        let isMissing: Bool
        let hasSecondName: Bool
        /// A folder above it has two names.
        let isInDoubtfulFolder: Bool
        let isSupported: Bool

        var name: Substring { key.split(separator: "/").last ?? "" }
    }

    private struct KnownFolder {
        let path: String
        let isComplete: Bool
        let knowsSubfolders: Bool
        let hasSecondSpelling: Bool

        var key: String { path.lowercased() }
    }

    /// Names as they are on a NAS. Each run gets three others. U+F07C is what macOS makes of a `|` there.
    private static let realNames = [
        "caf\u{E9}", "\u{5C71}\u{5DDD}", "\u{304C}\u{304E}", " \u{3071} \u{30D6}", "\u{AC01}\u{D55C}", "\u{439}\u{451}", "\u{FF21}\u{FF42}\u{FF11}",
        "\u{1F469}\u{200D}\u{1F4BB}\u{2764}\u{FE0F}", "  a", "x\u{F07C}y", "\u{304C}\u{F07C}\u{E5}", "a",
    ]
    private struct Names {
        let folders: [String]
        let files: [String]

        init(_ random: inout SplitMix64) {
            let some = RandomTakeoverTests.realNames.shuffled(using: &random)
            folders = ["library", "library/\(some[0])", "library/\(some[0])/b", "library/\(some[1])", "library/d", "library/e", "library/e/f"]
            files = ["1.jpg", "2.jpg", "\(some[2]).jpg"]
        }
    }
    private static let times = ["2019-07-14T12:00:00", "2020-01-01T00:00:00", nil]
    private static let keywords = ["Places", "Places|Italy", "Places|Italy|Rome", "Family", "Family|Rome", "Archive", "Caf\u{E9}"]

    @Test(arguments: 1...100 as ClosedRange<UInt64>)
    func noPhotoGetsWhatItsPhotoDoesNotHaveAndNothingIsLost(_ seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        let names = Names(&random)
        let test = try TestTakeover()
        test.includesMoved = Bool.random(using: &random)
        test.mountPoints = ["/Volumes/photos", "/Volumes/photos-1"]
        // `library/d` and `library/e/f` aren't known, and some others aren't indexed, out of date or gone.
        for folder in [names.folders[1], names.folders[2], names.folders[3], "library/e"] {
            let isFirst = folder == names.folders[1]
            // chidori can have read either form.
            let folder = Bool.random(using: &random) ? folder : folder.decomposedStringWithCanonicalMapping
            switch Int.random(in: 0..<6, using: &random) {
            case 0: try test.addFolder(folder, .notIndexed, knowsSubfolders: false)
            case 1: try test.addFolder(folder, .stale)
            case 2 where !isFirst: try test.addFolder(folder, .stale, isMissing: true)
            case 3: try test.addFolder(folder, knowsSubfolders: false)
            default: try test.addFolder(folder)
            }
        }
        if Int.random(in: 0..<3, using: &random) == 0 { try giveSecondName(to: names.folders[1], in: test) }
        try addMoved(to: test, names, count: 4, &random)
        try addItems(to: test, names, count: 14, &random)
        addPhotos(to: test, names, count: 24, &random)
        try test.leaveOut(Int.random(in: 0..<3, using: &random) == 0 ? "Family" : "")
        let leavesOutFamily = try !Data(contentsOf: test.folder.appending(path: "leave-out.txt")).isEmpty

        let before = try TestTakeover.annotations(test.catalog)
        let first = try test.run()
        try check(first, of: test, leavesOutFamily: leavesOutFamily, isFirst: true)
        try test.putInPlace(first)

        // chidori goes on: the maintainer takes something away, and more folders are indexed.
        let removed = try removeSome(from: test, givenSince: before, &random)
        try test.change { try $0.execute(sql: "UPDATE folders SET index_state = 'indexed', last_checked_at = 1 WHERE is_missing = 0") }
        try addItems(to: test, names, count: 4, &random)
        addPhotos(to: test, names, count: 4, &random)
        let second = try test.run()
        try check(second, of: test, leavesOutFamily: leavesOutFamily, isFirst: false)
        let after = try second.annotations()
        for (id, lost) in removed {
            let now = try #require(after[id])
            #expect(now.keywords.isDisjoint(with: lost.keywords), "seed \(seed), item \(id)")
            #expect(lost.label == nil || now.label == nil, "seed \(seed), item \(id)")
            #expect(lost.rating == 0 || now.rating == 0, "seed \(seed), item \(id)")
        }

        // Once it is in place, nothing is left to give.
        try test.putInPlace(second)
        #expect(try test.run().annotations() == after)
    }

    /// The other form of its accents, or upper case if it has none. Some names have neither.
    private func giveSecondName(to folder: String, in test: TestTakeover) throws {
        let path = try RelativePath(folder)
        try test.change { db in
            let name = try #require(try String.fetchOne(db, sql: "SELECT display_name FROM folders WHERE canonical_key = ?", arguments: [path.canonicalKey]))
            let others = [name.precomposedStringWithCanonicalMapping, name.decomposedStringWithCanonicalMapping, name.uppercased()]
            guard let other = others.first(where: { !$0.unicodeScalars.elementsEqual(name.unicodeScalars) }) else { return }
            try db.execute(sql: "UPDATE folders SET other_name = ? WHERE canonical_key = ?", arguments: [other, path.canonicalKey])
        }
    }

    /// The same name with other bytes, as a Mac, a camera or another program can have written it.
    private func spelled(_ text: String, _ random: inout SplitMix64) -> String {
        let text = Bool.random(using: &random) ? text : text.uppercased()
        return Bool.random(using: &random) ? text : text.decomposedStringWithCanonicalMapping
    }

    private func knownFolders(_ test: TestTakeover) throws -> [(path: String, isMissing: Bool)] {
        try test.change { db in
            try Row.fetchAll(db, sql: "SELECT display_path, is_missing FROM folders WHERE index_state <> 'notIndexed' ORDER BY id")
                .map { ($0[0], $0[1]) }
        }
    }

    /// Photos that only fit an item elsewhere. Among those of `addItems` and `addPhotos`, nearly
    /// every one fits more than one. A third of them has another date.
    private func addMoved(to test: TestTakeover, _ names: Names, count: Int, _ random: inout SplitMix64) throws {
        let folders = try knownFolders(test)
        for number in 0..<count {
            guard let folder = folders.randomElement(using: &random) else { return }
            let name = "\u{E9}t\u{E9} \(number).jpg"
            try test.addItem(
                folder.path + "/" + spelled(name, &random), size: 2, captured: Self.times[0], isMissing: folder.isMissing)
            let old = names.folders.filter { $0 != folder.path }.randomElement(using: &random) ?? "library"
            test.add(
                spelled(old + "/" + name, &random), size: 2, captured: Self.times.randomElement(using: &random) ?? nil,
                keywords: ["Places|Italy"], label: Bool.random(using: &random) ? .red : nil,
                flag: Bool.random(using: &random) ? .reject : .none)
        }
    }

    private func addItems(to test: TestTakeover, _ names: Names, count: Int, _ random: inout SplitMix64) throws {
        let folders = try knownFolders(test)
        for _ in 0..<count {
            guard let (folder, isFolderMissing) = folders.randomElement(using: &random) else { return }
            let path = "\(folder)/\(spelled(names.files.randomElement(using: &random) ?? "", &random))"
            let key = try RelativePath(path).canonicalKey
            let isTaken = try test.change { db in
                try Bool.fetchOne(db, sql: """
                    SELECT EXISTS (SELECT 1 FROM media_items JOIN folders ON folders.id = folder_id
                        WHERE canonical_key || '/' || canonical_name = ? AND media_items.is_missing = 0)
                    """, arguments: [key]) ?? false
            }
            let hasMany = Int.random(in: 0..<4, using: &random) == 0
            try test.addItem(
                path, size: Int64.random(in: 1...3, using: &random), [40, 40, 30, nil].randomElement(using: &random) ?? nil, 30,
                captured: Self.times.randomElement(using: &random) ?? nil,
                kind: Int.random(in: 0..<8, using: &random) == 0 ? .unsupported : .photo, isMissing: isTaken || isFolderMissing,
                otherName: !isTaken && !isFolderMissing && Int.random(in: 0..<10, using: &random) == 0 ? "X" : nil,
                label: hasMany ? Label.allCases.randomElement(using: &random) : nil,
                rating: hasMany ? Int.random(in: -1...5, using: &random) : 0)
            guard hasMany else { continue }
            let last = try test.change { try Int64.fetchOne($0, sql: "SELECT max(id) FROM media_items") } ?? 0
            guard try test.open().mediaItems(ids: [last]).first?.canGetKeywords == true else { continue }
            try test.give(last, [["Mine"], ["places", "Italy"]])
        }
    }

    private func addPhotos(to test: TestTakeover, _ names: Names, count: Int, _ random: inout SplitMix64) {
        for _ in 0..<count {
            let folder = names.folders.randomElement(using: &random) ?? "library"
            let volume = ["photos", "photos", "photos", "photos-1", "other"].randomElement(using: &random) ?? "photos"
            let name = names.files.randomElement(using: &random) ?? ""
            let path = "/Volumes/\(volume)/\(spelled("\(folder)/\(name)", &random))"
            let hasSomething = Int.random(in: 0..<4, using: &random) > 0
            test.add(
                path, size: UInt64.random(in: 0...3, using: &random), [40, 30, 0].randomElement(using: &random) ?? 0, 30,
                captured: Self.times.randomElement(using: &random) ?? nil,
                keywords: hasSomething ? Array(Self.keywords.shuffled(using: &random).prefix(Int.random(in: 0...3, using: &random))) : [],
                label: hasSomething ? [Label.red, .blue, nil].randomElement(using: &random) ?? nil : nil,
                flag: hasSomething ? [.none, .reject, .pick].randomElement(using: &random) ?? .none : .none,
                rating: Int.random(in: 0...5, using: &random), isDeleted: Int.random(in: 0..<9, using: &random) == 0,
                isBrowsed: Int.random(in: 0..<9, using: &random) == 0,
                copyOf: Int.random(in: 0..<6, using: &random) == 0 ? test.photos.last?.id : nil)
            test.photos[test.photos.count - 1].imported = "2025-0\(Int.random(in: 1...9, using: &random))-01T12:00:00"
        }
    }

    /// Takes something that the first run gave from every second item, and returns what.
    private func removeSome(from test: TestTakeover, givenSince before: [Int64: Annotations], _ random: inout SplitMix64) throws -> [Int64: Annotations] {
        let all = try TestTakeover.annotations(test.catalog)
        return try test.change { db in
            let paths = try TestTakeover.keywordPaths(db)
            var removed: [Int64: Annotations] = [:]
            for (id, has) in all.sorted(by: { $0.key < $1.key }) where Bool.random(using: &random) {
                var lost = Annotations()
                let had = before[id] ?? Annotations()
                if let keyword = has.keywords.subtracting(had.keywords).sorted().randomElement(using: &random) {
                    lost.keywords = [keyword]
                    let keywordID = paths.first { $0.value == keyword }?.key
                    try db.execute(
                        sql: "DELETE FROM media_item_keywords WHERE item_id = ? AND keyword_id = ?", arguments: [id, keywordID])
                }
                if has.label != had.label, Bool.random(using: &random) {
                    lost.label = has.label
                    try db.execute(sql: "UPDATE media_items SET color_label = NULL WHERE id = ?", arguments: [id])
                }
                if has.rating != had.rating, Bool.random(using: &random) {
                    lost.rating = has.rating
                    try db.execute(sql: "UPDATE media_items SET rating = 0 WHERE id = ?", arguments: [id])
                }
                removed[id] = lost
            }
            return removed
        }
    }

    private func check(_ run: TestTakeover.Run, of test: TestTakeover, leavesOutFamily: Bool, isFirst: Bool) throws {
        // In a second way, which knows nothing of this one.
        let answer = try test.check(run)
        // Without any photo that both have, it can't check anything, and says so.
        let isEmpty = answer.checks.contains { $0.title.hasSuffix("have: 0") }
        #expect(answer.passed || isEmpty && answer.checks.count { !$0.problems.isEmpty } == 1, "\(answer.text)")
        let before = try TestTakeover.annotations(test.catalog), after = try run.annotations()
        let items = try items(of: test)
        let datesBefore = try TestTakeover.datesAdded(test.catalog), datesAfter = try run.datesAdded()
        #expect(Set(after.keys) == Set(before.keys))
        #expect(try TestTakeover.keywordPaths(test.catalog).isSubset(of: run.keywords()))
        #expect(try otherData(test.catalog) == otherData(run.after))

        // Each record is counted once, and so is what they got.
        #expect(run.report.results.values.reduce(0) { $0 + $1.all } == test.photos.count)
        #expect(run.report.results.values.reduce(0) { $0 + $1.withSomething }
            == test.photos.count { !$0.keywords.isEmpty || $0.label != nil || $0.flag == .reject })
        #expect(run.report.labels.given == items.count { before[$0.id]?.label != after[$0.id]?.label })
        #expect(run.report.rejections.given == items.count { before[$0.id]?.rating != after[$0.id]?.rating })

        let folders = try knownFolders(of: test)
        let moved = test.photos.flatMap { photo in
            items.filter { isMoved(photo, to: $0, items, test.photos, folders) }.map { (photo.id, $0.id) }
        }
        if isFirst {
            #expect(run.report.moved.map { "\($0.photoID) to \($0.itemID)" } == moved.map { "\($0) to \($1)" })
            #expect(run.report[.moved].all == moved.count)
        }

        for item in items {
            let had = try #require(before[item.id]), has = try #require(after[item.id])
            // Nothing is lost.
            #expect(had.keywords.isSubset(of: has.keywords))
            #expect(had.label == nil || had.label == has.label)
            #expect(had.rating == 0 || had.rating == has.rating)

            // Nothing is there that a record of this photo doesn't have.
            let atPath = test.photos.filter { isFound($0, as: item, items, folders) }
            let records = atPath + (test.includesMoved ? test.photos.filter { photo in moved.contains { $0 == (photo.id, item.id) } } : [])
            let originals = records.filter { $0.copyOf == nil }
            // chidori has "places" in small letters if it was there before.
            let gained = Set(has.keywords.subtracting(had.keywords).map { $0.lowercased() })
            let known = Set(records.flatMap(\.keywords).map { $0.lowercased() })
            #expect(gained.isSubset(of: known), "item \(item)")
            if has.label != had.label { #expect(Set(originals.map(\.label)) == [has.label], "item \(item)") }
            if has.rating != had.rating {
                #expect(has.rating == -1 && !originals.isEmpty && originals.allSatisfy { $0.flag == .reject }, "item \(item)")
            }
            #expect(gained.isEmpty && has.rating == had.rating || item.isSupported)
            #expect(!leavesOutFamily || !gained.contains { $0.hasPrefix("family") })
            #expect(!item.hasSecondName || has == had)
            if isFirst {
                let visible = records.filter { !$0.isBrowsed && !$0.isDeleted }
                let imported = try (visible.isEmpty ? records.filter { !$0.isBrowsed } : visible).map { try milliseconds($0.imported) }.min()
                #expect(datesAfter[item.id] == imported ?? datesBefore[item.id], "item \(item)")
            }

            // And everything is there that one has.
            guard isFirst, !records.isEmpty else { continue }
            if item.isSupported {
                let wanted = known.filter { !leavesOutFamily || !$0.hasPrefix("family") }
                #expect(wanted.isSubset(of: Set(has.keywords.map { $0.lowercased() })), "item \(item)")
                if had.rating == 0, !originals.isEmpty, originals.allSatisfy({ $0.flag == .reject }) {
                    #expect(has.rating == -1, "item \(item)")
                }
            }
            if had.label == nil, Set(originals.map(\.label)).count == 1 {
                #expect(has.label == originals[0].label, "item \(item)")
            }
        }
    }

    // MARK: - The rules once more

    private func key(of photo: MadeUpPhoto) -> String {
        for volume in ["/Volumes/photos/", "/Volumes/photos-1/"] where photo.path.hasPrefix(volume) {
            return photo.path.dropFirst(volume.count).lowercased()
        }
        return photo.path.lowercased()
    }

    /// Whether each folder with two names on the way to the photo is called as in chidori, to the last byte.
    private func usesTheSameNames(_ photo: MadeUpPhoto, _ folders: [KnownFolder]) -> Bool {
        let own = key(of: photo), names = photo.path.split(separator: "/").dropFirst(2)
        return folders.filter { $0.hasSecondSpelling && own.hasPrefix($0.key + "/") }.allSatisfy { folder in
            let known = folder.path.split(separator: "/")
            return names.dropFirst(known.count - 1).first.map { $0.unicodeScalars.elementsEqual(known[known.count - 1].unicodeScalars) } ?? false
        }
    }

    private func isSame(_ photo: MadeUpPhoto, _ item: Item, withDate: Bool, orUnknownSize: Bool = false) -> Bool {
        guard photo.size == 0 ? orUnknownSize : Int64(photo.size) == item.size else { return false }
        if let width = item.width, let height = item.height, photo.width > 0,
           Set([width, height]) != Set([Int(photo.width), Int(photo.height)]) { return false }
        guard withDate, let captured = item.captured, let own = photo.captured else { return true }
        return (try? milliseconds(own)) == captured
    }

    /// Of the items at the photo's path that have its size, the present one is the only one that it can be.
    private func isFound(_ photo: MadeUpPhoto, as item: Item, _ items: [Item], _ folders: [KnownFolder]) -> Bool {
        key(of: photo) == item.key && isSame(photo, item, withDate: false) && !items.contains { other in
            other.key == item.key && (other.hasSecondName || other.isInDoubtfulFolder && !usesTheSameNames(photo, folders) || other.id != item.id && other.size == item.size
                && (!other.isMissing || item.isMissing && isSame(photo, other, withDate: false)))
        }
    }

    private func isMoved(
        _ photo: MadeUpPhoto, to item: Item, _ items: [Item], _ photos: [MadeUpPhoto], _ folders: [KnownFolder]
    ) -> Bool {
        let own = key(of: photo), name = own.split(separator: "/").last
        return item.name == name && !item.hasSecondName && !item.isInDoubtfulFolder && isSame(photo, item, withDate: true)
            && isGone(photo, items, folders)
            && !items.contains { $0.id != item.id && $0.name == name && isSame(photo, $0, withDate: true) }
            && !photos.contains { key(of: $0) == item.key }
            && !photos.contains {
                key(of: $0) != own && key(of: $0).split(separator: "/").last == name
                    && isSame($0, item, withDate: true, orUnknownSize: true)
            }
    }

    /// Whether chidori knows everything that is at the photo's path, and the photo isn't.
    private func isGone(_ photo: MadeUpPhoto, _ items: [Item], _ folders: [KnownFolder]) -> Bool {
        let own = key(of: photo), above = folders.filter { own.hasPrefix($0.key + "/") }
        guard photo.size > 0, let nearest = above.max(by: { $0.key.count < $1.key.count }) else { return false }
        let isInIt = !own.dropFirst(nearest.key.count + 1).contains("/")
        guard usesTheSameNames(photo, folders) else { return false }
        return nearest.isComplete && (isInIt || nearest.knowsSubfolders)
            && !items.contains { $0.key == own && ($0.hasSecondName || $0.size == Int64(photo.size)) }
    }

    private func knownFolders(of test: TestTakeover) throws -> [KnownFolder] {
        try test.change { db in
            // Nothing is in a missing folder anymore.
            try Row.fetchAll(db, sql: """
                SELECT display_path, is_missing OR index_state = 'indexed', is_missing OR subfolders_known, other_name IS NOT NULL
                FROM folders
                """).map {
                KnownFolder(path: $0[0], isComplete: $0[1], knowsSubfolders: $0[2], hasSecondSpelling: $0[3])
            }
        }
    }

    private func items(of test: TestTakeover) throws -> [Item] {
        try test.change { db in
            try Row.fetchAll(db, sql: """
                SELECT items.id, display_path || '/' || items.display_name, file_size, width, height, capture_date, items.is_missing,
                    items.other_name IS NOT NULL, EXISTS (SELECT 1 FROM folders AS above WHERE above.other_name IS NOT NULL
                        AND folders.canonical_key || '/' LIKE above.canonical_key || '/%'), kind <> 'unsupported'
                FROM media_items AS items JOIN folders ON folders.id = folder_id
                """).map {
                Item(id: $0[0], key: ($0[1] as String).lowercased(), size: $0[2], width: $0[3], height: $0[4], captured: $0[5], isMissing: $0[6],
                     hasSecondName: $0[7], isInDoubtfulFolder: $0[8], isSupported: $0[9])
            }
        }
    }

    /// Everything in a catalog but what the takeover may add.
    private func otherData(_ catalog: URL) throws -> [String] {
        let queue = try DatabaseQueue(path: catalog.path)
        defer { try? queue.close() }
        return try queue.read { db in
            let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_schema WHERE type = 'table' ORDER BY name")
                .filter { !["media_item_keywords", "keywords", "sqlite_sequence", "label_names"].contains($0) }
            return try tables.flatMap { table in
                let columns = try db.columns(in: table).map(\.name).filter { table != "media_items" || !["color_label", "rating", "date_added"].contains($0) }
                return try Row.fetchAll(db, sql: "SELECT \(columns.joined(separator: ", ")) FROM \(table) ORDER BY 1").map { "\(table) \($0)" }
            }
        }
    }
}
