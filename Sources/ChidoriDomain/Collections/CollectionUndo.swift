/// Whether a change to smart collections and their folders can be undone by now (decision 0023,
/// section 5). As everything about names and places, `CollectionTree` decides that, and the catalog
/// asks it in the transaction that writes.
public extension CollectionTree {
    /// Checks that everything is still as the change left it, and that what was there before fits.
    ///
    /// Comparing all of it is what protects the user's work: undo never deletes or replaces what
    /// something else has changed since.
    ///
    /// A keyword or folder that the rules from before name may be gone, as for any saved smart
    /// collection (section 4). If undo also brings the keyword back later, they work again.
    ///
    /// - Parameters:
    ///   - current: What the change is about, as far as it is there now.
    ///   - uses: Those of all smart collections.
    /// - Throws: A `CatalogError` that says why it can't be undone: `collectionEntryChanged`,
    ///   `smartCollectionInUse`, `collectionFolderChanged`, `collectionNameTaken`,
    ///   `collectionFolderInsideItself`, `smartCollectionLoop`, and `smartCollectionNotFound` or
    ///   `collectionFolderNotFound` for what is gone.
    func checkUndo(of change: CollectionChange, current: [CollectionRecord], uses: CollectionUses) throws {
        switch change {
        case .added(let record, let inside):
            let added = [record] + inside
            try checkUnchanged(added, current)
            let collectionIDs = Self.collectionIDs(of: added)
            let users = uses.users(of: collectionIDs)
            guard users.isEmpty else {
                throw CatalogError.smartCollectionInUse(by: collections.filter { users.contains($0.id) })
            }
            guard record.entry.isFolder else { return }
            let contents = try contents(of: record.entry.id)
            let folderIDs = Set(added.filter(\.entry.isFolder).map(\.entry.id))
            guard contents == CollectionFolderContents(folderIDs: folderIDs, collectionIDs: collectionIDs) else {
                throw CatalogError.collectionFolderChanged(contents)
            }
        case .changed(let before, let after):
            try checkUnchanged([after], current)
            try checkPlace(of: after.entry, inFolder: before.entry.folderID)
            try checkName(of: before, for: after.entry)
            try checkUsed([before])
            if let loop = uses.loop(from: before.entry.id, using: before.usedIDs) {
                throw CatalogError.smartCollectionLoop(try loop.map(collection))
            }
        case .deleted(let record, let inside):
            // IDs are never used again, so only something else can have put it back.
            if let back = current.first { throw CatalogError.collectionEntryChanged(back.entry) }
            if let folderID = record.entry.folderID { _ = try folder(id: folderID) }
            // What was inside only shares its folder with what comes back too.
            try checkName(of: record, for: nil)
            try checkUsed([record] + inside)
        }
    }

    private func checkUnchanged(_ records: [CollectionRecord], _ current: [CollectionRecord]) throws {
        for record in records where !current.contains(record) {
            // Says so if it is gone.
            switch record.entry {
            case .folder(let folder): _ = try self.folder(id: folder.id)
            case .collection(let collection): _ = try self.collection(id: collection.id)
            }
            throw CatalogError.collectionEntryChanged(record.entry)
        }
    }

    private func checkName(of record: CollectionRecord, for current: CollectionEntry?) throws {
        if let name = record.comparedName { try checkFree(name, inFolder: record.entry.folderID, for: current) }
    }

    /// All that their rules name has to be there, or come back with them.
    private func checkUsed(_ records: [CollectionRecord]) throws {
        let back = Self.collectionIDs(of: records)
        for id in records.flatMap(\.usedIDs).sorted() where !back.contains(id) { _ = try collection(id: id) }
    }

    private static func collectionIDs(of records: [CollectionRecord]) -> Set<Int64> {
        Set(records.filter { !$0.entry.isFolder }.map(\.entry.id))
    }
}
