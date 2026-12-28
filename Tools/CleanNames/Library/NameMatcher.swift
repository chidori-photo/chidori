import ChidoriDomain
import Foundation

/// Finds what chidori calls the files and folders of the NAS.
///
/// The names are often the same, but not where the share makes one up. Then size and time decide, and the contents if
/// several files have the same. Whatever isn't one to one stays `unsure`, and nothing is guessed.
final class NameMatcher {
    enum Match<Known> {
        case known(Known)
        /// chidori doesn't know it, such as in a folder that wasn't indexed. So a new name changes nothing in the catalog.
        /// That is only sure if everything that it knows there was found by its name, as `check.py` has it too.
        case unknown
        /// It may be one that chidori knows, but nobody can say which.
        case unsure
        /// chidori knows this name with another size, time or contents.
        case changed
    }

    /// chidori compares times by the second, because not every file system stores more.
    private struct Stamp: Hashable {
        let size: Int64
        let second: Int64

        init(_ entry: Listing.Entry) { (size, second) = (entry.size, KnownFile.second(of: entry.milliseconds)) }
        init(_ item: CatalogTree.Item) { (size, second) = (item.size, KnownFile.second(of: item.modifiedAt)) }
    }

    private let listing: Listing
    private let tree: CatalogTree
    private var folders: [RealName: Match<CatalogTree.Folder>]
    private var files: [RealName: [RealName: Match<CatalogTree.Item>]] = [:]
    /// What the share shows for a character that it can't have in a name, as seen in names that were found.
    private var shownAs: [Unicode.Scalar: Set<Unicode.Scalar>] = [:]

    init(_ listing: Listing, _ tree: CatalogTree) {
        self.listing = listing
        self.tree = tree
        folders = [RealName(bytes: []): .known(tree.root)]
    }

    // MARK: - Folders

    func folder(_ path: RealName) throws -> Match<CatalogTree.Folder> {
        if let known = folders[path] { return known }
        guard let (parent, _) = path.parentAndName else { return .unsure }
        switch try folder(parent) {
        case .known(let known): try matchSubfolders(of: known, at: parent)
        case .unknown: folders[path] = .unknown
        case .unsure, .changed: folders[path] = .unsure
        }
        return folders[path] ?? .unsure
    }

    private func matchSubfolders(of parent: CatalogTree.Folder, at path: RealName) throws {
        let all = tree.subfolders(of: parent)
        var real = (listing.entries(in: path) ?? []).filter { $0.kind == .folder }, known = all.filter { !$0.isMissing }
        for (one, other) in pairs(real, known, { $0.name.text.map(ShareNames.key) }, { ShareNames.key($0.name) }) {
            folders[path.appending(one.name)] = .known(other)
            learn(one.name, other.name)
            real.removeAll { $0.name == one.name }
            known.removeAll { $0.id == other.id }
        }
        let isAllKnown = known.isEmpty
        // By what is in them. Those that the share shows as they are aren't listed, and can't be one of these.
        let fitting = try real.map { one in
            try known.filter { try fits($0, listing.entries(in: path.appending(one.name)) ?? []) }
        }
        for (one, folders) in zip(real, fitting) {
            guard let folder = folders.first, folders.count == 1,
                  fitting.count(where: { $0.contains { $0.id == folder.id } }) == 1 else { continue }
            self.folders[path.appending(one.name)] = .known(folder)
        }
        let missing = Set(all.filter(\.isMissing).map { ShareNames.key($0.name) })
        for one in real where folders[path.appending(one.name)] == nil {
            let isBack = one.name.text.map { missing.contains(ShareNames.key($0)) } ?? false
            folders[path.appending(one.name)] = isAllKnown && !isBack ? .unknown : .unsure
        }
    }

    /// Whether everything that chidori knows in this folder is in that one. There has to be something.
    private func fits(_ folder: CatalogTree.Folder, _ entries: [Listing.Entry]) throws -> Bool {
        let items = try tree.items(in: folder).filter { !$0.isMissing }
        let names = tree.subfolders(of: folder).filter { !$0.isMissing && !ShareNames.isMadeUp($0.name) }.map { ShareNames.key($0.name) }
        guard !items.isEmpty || !names.isEmpty else { return false }
        var left = Dictionary(entries.filter { $0.kind == .file }.map { (Stamp($0), 1) }, uniquingKeysWith: +)
        for item in items {
            guard let count = left[Stamp(item)], count > 0 else { return false }
            left[Stamp(item)] = count - 1
        }
        return Set(names).isSubset(of: entries.compactMap { $0.kind == .folder ? $0.name.text.map(ShareNames.key) : nil })
    }

    // MARK: - Files

    func file(_ name: RealName, in path: RealName) throws -> Match<CatalogTree.Item> {
        switch try folder(path) {
        case .unknown: return .unknown
        case .unsure, .changed: return .unsure
        case .known(let folder):
            if files[path] == nil { files[path] = try matchFiles(in: folder, at: path) }
            return files[path]?[name] ?? .unsure
        }
    }

    private func matchFiles(in folder: CatalogTree.Folder, at path: RealName) throws -> [RealName: Match<CatalogTree.Item>] {
        let all = try tree.items(in: folder)
        var result: [RealName: Match<CatalogTree.Item>] = [:]
        var real = (listing.entries(in: path) ?? []).filter { $0.kind == .file }, known = all.filter { !$0.isMissing }
        func take(_ found: [(Listing.Entry, CatalogTree.Item)], _ match: (Listing.Entry, CatalogTree.Item) -> Match<CatalogTree.Item>) {
            let names = Set(found.map(\.0.name)), ids = Set(found.map(\.1.id))
            for (one, other) in found { result[one.name] = match(one, other) }
            real.removeAll { names.contains($0.name) }
            known.removeAll { ids.contains($0.id) }
        }

        // The share has shown this name, so chidori means this file, or what was there before it.
        take(pairs(real, known, { $0.name.text.map(ShareNames.key) }, { ShareNames.key($0.name) })) { one, other in
            guard Stamp(one) == Stamp(other), canBeSame(one, other) else { return .changed }
            learn(one.name, other.name)
            return .known(other)
        }
        let isAllKnown = known.isEmpty
        // To the millisecond, if that tells apart all that have the same size and second.
        let items = Dictionary(grouping: known, by: Stamp.init)
        for (stamp, group) in Dictionary(grouping: real, by: Stamp.init) {
            guard let others = items[stamp], group.count == others.count else { continue }
            let found = pairs(group, others, \.milliseconds, \.modifiedAt)
            if found.count == group.count, found.allSatisfy(canBeSame) { take(found) { .known($1) } }
        }
        take(pairs(real, known, { one in one.hash.map { [$0, "\(Stamp(one))"] } }, { one in one.hash.map { [$0, "\(Stamp(one))"] } })) { .known($1) }
        take(pairs(real, known, Stamp.init, Stamp.init).filter(canBeSame)) { .known($1) }

        let missing = Set(all.filter(\.isMissing).map { ShareNames.key($0.name) })
        for one in real {
            let isBack = one.name.text.map { missing.contains(ShareNames.key($0)) } ?? false
            result[one.name] = isAllKnown && !isBack ? .unknown : .unsure
        }
        return result
    }

    private func canBeSame(_ one: Listing.Entry, _ other: CatalogTree.Item) -> Bool {
        guard let hash = one.hash, let known = other.hash else { return true }
        return hash == known
    }

    /// Those that have the same key, if nothing else on either side has it. One without a key is with none.
    private func pairs<One, Other, Key: Hashable>(
        _ ones: [One], _ others: [Other], _ key: (One) -> Key?, _ otherKey: (Other) -> Key?
    ) -> [(One, Other)] {
        let groups = Dictionary(grouping: ones, by: key), otherGroups = Dictionary(grouping: others, by: otherKey)
        return groups.compactMap { key, group in
            guard let key, group.count == 1, let other = otherGroups[key], other.count == 1 else { return nil }
            return (group[0], other[0])
        }
    }

    // MARK: - New names

    private func learn(_ name: RealName, _ shown: String) {
        guard let name = name.text else { return }
        for (character, shown) in zip(ShareNames.specials(in: name), ShareNames.specials(in: shown)) { shownAs[character, default: []].insert(shown) }
    }

    /// What the share will show for a new name. Nil if nobody has seen how it shows one of the characters.
    func shown(_ name: String) -> String? {
        guard name.unicodeScalars.contains(where: ShareNames.isSpecial) else { return name }
        var result = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            guard ShareNames.isSpecial(scalar) else {
                result.append(scalar)
                continue
            }
            guard let shown = shownAs[scalar], shown.count == 1, let only = shown.first else { return nil }
            result.append(only)
        }
        return String(result)
    }
}
