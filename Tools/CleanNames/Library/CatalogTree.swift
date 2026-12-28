import ChidoriDomain
import Foundation
import GRDB

/// The catalog's folders, and the items of those that somebody asks about.
final class CatalogTree {
    struct Folder {
        let id: Int64
        let parentID: Int64?
        let name: String
        let canonicalKey: String
        let isMissing: Bool
        let hasTwoSpellings: Bool
    }

    struct Item {
        let id: Int64
        let name: String
        let canonicalName: String
        let size: Int64
        /// Milliseconds.
        let modifiedAt: Int64
        let hash: String?
        let isMissing: Bool
        let hasTwoSpellings: Bool
    }

    let root: Folder
    private let children: [Int64: [Folder]]
    /// With those of missing folders, because no two folders share one.
    let folderKeys: Set<String>
    private let db: Database
    private var items: [Int64: [Item]] = [:]

    init(_ db: Database) throws {
        self.db = db
        let folders = try Row.fetchAll(db, sql: """
            SELECT id, parent_id, display_name, canonical_key, is_missing, other_name IS NOT NULL FROM folders ORDER BY id
            """).map { Folder(id: $0[0], parentID: $0[1], name: $0[2], canonicalKey: $0[3], isMissing: $0[4], hasTwoSpellings: $0[5]) }
        guard let root = folders.first(where: { $0.parentID == nil }) else { throw NamesRefusal.noRootFolder }
        self.root = root
        children = Dictionary(grouping: folders.filter { $0.parentID != nil }) { $0.parentID ?? 0 }
        folderKeys = Set(folders.map(\.canonicalKey))
    }

    func subfolders(of folder: Folder) -> [Folder] { children[folder.id] ?? [] }

    func items(in folder: Folder) throws -> [Item] {
        if let known = items[folder.id] { return known }
        let found = try Row.fetchAll(db, sql: """
            SELECT id, display_name, canonical_name, file_size, modified_at, lower(hex(quick_hash)), is_missing, other_name IS NOT NULL,
                quick_hash IS NULL
            FROM media_items WHERE folder_id = ? ORDER BY id
            """, arguments: [folder.id]).map {
                Item(
                    id: $0[0], name: $0[1], canonicalName: $0[2], size: $0[3], modifiedAt: $0[4], hash: $0[8] ? nil : $0[5],
                    isMissing: $0[6], hasTwoSpellings: $0[7])
            }
        items[folder.id] = found
        return found
    }
}
