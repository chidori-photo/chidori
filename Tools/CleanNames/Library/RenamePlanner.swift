import ChidoriDomain
import Foundation

/// Why a file or folder keeps its name.
enum KeptName: String, CaseIterable, Codable {
    case folderIsGone, isGone, isAnotherKind, invalidName, hiddenName, twice, sameNewName, taken, takenInCatalog, unsure, changed, twoSpellings, unknownCharacter

    var text: String {
        switch self {
        case .folderIsGone: "The folder that it is in isn't there"
        case .isGone: "It isn't there anymore"
        case .isAnotherKind: "It is a link, or a folder instead of a file or the other way round"
        case .invalidName: "The new name is the old one, or the share couldn't show it as it is"
        case .hiddenName: "chidori never shows anything with the new name, such as .name or @eaDir, and would take it for missing"
        case .twice: "The plan has two new names for it"
        case .sameNewName: "Another one in this folder would get the same name, apart from case and accents"
        case .taken: "Something in this folder has the new name already, apart from case and accents"
        case .takenInCatalog: "chidori still knows something else by the new name. Let it check this folder first"
        case .unsure: "Nobody can say for sure what chidori calls it, or that it doesn't know it. Let chidori check the folder first. If that doesn't help, it has no fingerprint of a file there, or never shows this one"
        case .changed: "It was changed since chidori has seen it. Let chidori check this folder first"
        case .twoSpellings: "chidori knows two files or folders whose names differ only by case or accents as this one"
        case .unknownCharacter: "The new name has a character that the share shows as another one, and no other name says as which"
        }
    }
}

/// What changes in the catalog once something has its new name.
struct CatalogChange: Codable, Equatable {
    enum Target: Codable, Equatable { case item(Int64), folder(Int64) }

    /// The number of the rename.
    let n: Int
    let target: Target
    /// As the catalog has them.
    let old: String
    let new: String
}

/// Decides for everything in the plan whether it can have its new name, before anything is renamed.
struct RenamePlan {
    struct Kept {
        let wanted: Listing.Wanted
        let reason: KeptName
    }

    private(set) var renames: [Rename] = []
    private(set) var changes: [CatalogChange] = []
    private(set) var kept: [Kept] = []

    init(_ listing: Listing, _ tree: CatalogTree) throws {
        let matcher = NameMatcher(listing, tree)
        var names: [RealName: FolderNames] = [:]
        for path in Set(listing.wanted.map(\.in)) {
            guard let entries = listing.entries(in: path) else { continue }
            names[path] = FolderNames(entries, listing.wanted.filter { $0.in == path })
        }
        // First all of them, because each can show how the share shows a character.
        var found: [(Listing.Wanted, Listing.Entry, CatalogTree.Folder?, Known?)] = []
        for wanted in listing.wanted {
            guard let folder = names[wanted.in] else {
                kept.append(Kept(wanted: wanted, reason: .folderIsGone))
                continue
            }
            switch folder.look(wanted) {
            case .failure(let refusal): kept.append(Kept(wanted: wanted, reason: refusal.reason))
            case .success(let entry):
                switch try Known.find(wanted, matcher) {
                case .failure(let refusal): kept.append(Kept(wanted: wanted, reason: refusal.reason))
                case .success(let known):
                    var parent: CatalogTree.Folder?
                    if case .known(let folder) = try matcher.folder(wanted.in) { parent = folder }
                    found.append((wanted, entry, parent, known))
                }
            }
        }
        for (wanted, entry, parent, known) in found {
            guard let new = wanted.new.text, let shown = matcher.shown(new) else {
                kept.append(Kept(wanted: wanted, reason: .unknownCharacter))
                continue
            }
            if let parent, try Self.isTaken(shown, by: known, wanted.folder, in: parent, tree) {
                kept.append(Kept(wanted: wanted, reason: .takenInCatalog))
                continue
            }
            let n = renames.count + 1
            renames.append(Rename(
                n: n, folder: wanted.folder, in: wanted.in, old: wanted.old, new: wanted.new, size: entry.size, time: entry.time, inode: entry.inode))
            switch known {
            case .item(let item)?: changes.append(CatalogChange(n: n, target: .item(item.id), old: item.name, new: shown))
            case .folder(let folder)?: changes.append(CatalogChange(n: n, target: .folder(folder.id), old: folder.name, new: shown))
            case nil: break
            }
        }
    }

    /// chidori would take the file for what it knows by this name.
    private static func isTaken(
        _ name: String, by known: Known?, _ isFolder: Bool, in parent: CatalogTree.Folder, _ tree: CatalogTree
    ) throws -> Bool {
        let canonicalName = CanonicalText.folded(name)
        if isFolder {
            let key = parent.canonicalKey + "/" + canonicalName
            if case .folder(let own)? = known, own.canonicalKey == key { return false }
            return tree.folderKeys.contains(key)
        }
        return try tree.items(in: parent).contains { item in
            if case .item(let own)? = known, own.id == item.id { return false }
            // A missing one can share the name with a file that chidori knows. But it could be back in a file that it doesn't.
            return item.canonicalName == canonicalName && (!item.isMissing || known == nil)
        }
    }

    private struct Refusal: Error { let reason: KeptName }

    private enum Known {
        case item(CatalogTree.Item), folder(CatalogTree.Folder)

        /// Nil if chidori doesn't know it.
        static func find(_ wanted: Listing.Wanted, _ matcher: NameMatcher) throws -> Result<Known?, Refusal> {
            if wanted.folder {
                switch try matcher.folder(wanted.in.appending(wanted.old)) {
                case .known(let folder): folder.hasTwoSpellings ? .failure(.init(reason: .twoSpellings)) : .success(.folder(folder))
                case .unknown: .success(nil)
                case .unsure, .changed: .failure(.init(reason: .unsure))
                }
            } else {
                switch try matcher.file(wanted.old, in: wanted.in) {
                case .known(let item): item.hasTwoSpellings ? .failure(.init(reason: .twoSpellings)) : .success(.item(item))
                case .unknown: .success(nil)
                case .unsure: .failure(.init(reason: .unsure))
                case .changed: .failure(.init(reason: .changed))
                }
            }
        }
    }

    /// The names in one folder of the NAS, before and after.
    private struct FolderNames {
        private let entries: [RealName: Listing.Entry]
        /// How often each name is there, as the share compares them.
        private let there: [String: Int]
        private let new: [String: Int]
        private let old: [RealName: Int]

        init(_ entries: [Listing.Entry], _ wanted: [Listing.Wanted]) {
            self.entries = Dictionary(entries.map { ($0.name, $0) }) { first, _ in first }
            there = Self.count(entries.map { Self.compared($0.name) })
            new = Self.count(wanted.map { Self.compared($0.new) })
            old = Self.count(wanted.map(\.old))
        }

        private static func count<Value: Hashable>(_ values: [Value]) -> [Value: Int] { Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +) }

        private static func compared(_ name: RealName) -> String { CanonicalText.folded(String(decoding: name.bytes, as: UTF8.self)) }

        func look(_ wanted: Listing.Wanted) -> Result<Listing.Entry, Refusal> {
            guard let entry = entries[wanted.old] else { return .failure(.init(reason: .isGone)) }
            guard entry.kind == (wanted.folder ? .folder : .file) else { return .failure(.init(reason: .isAnotherKind)) }
            guard wanted.new != wanted.old, isClean(wanted.new) else { return .failure(.init(reason: .invalidName)) }
            // What is hidden already isn't in chidori, and can stay so.
            guard !isHidden(wanted.new) || isHidden(wanted.old) else { return .failure(.init(reason: .hiddenName)) }
            guard old[wanted.old] == 1 else { return .failure(.init(reason: .twice)) }
            let name = Self.compared(wanted.new)
            guard new[name] == 1 else { return .failure(.init(reason: .sameNewName)) }
            guard there[name, default: 0] == (Self.compared(wanted.old) == name ? 1 : 0) else { return .failure(.init(reason: .taken)) }
            return .success(entry)
        }

        private func isHidden(_ name: RealName) -> Bool { EntryClassifier.isJunk(name: String(decoding: name.bytes, as: UTF8.self)) }

        /// Whether it is a name, and one that the share shows as it is. For characters that it replaces, `NameMatcher.shown` decides.
        private func isClean(_ name: RealName) -> Bool {
            let space = UInt8(ascii: " "), dot = UInt8(ascii: "."), slash = UInt8(ascii: "/")
            guard name.text != nil, let first = name.bytes.first, let last = name.bytes.last, name.bytes.count <= 255 else { return false }
            return first != space && last != space && last != dot && !name.bytes.contains(slash) && !name.bytes.contains(0)
        }
    }
}
