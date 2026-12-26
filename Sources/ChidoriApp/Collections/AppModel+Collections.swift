import ChidoriDomain

/// The smart collections in the sidebar. Not done yet: nothing happens.
extension AppModel {
    var canSaveFilter: Bool { false }
    func readCollections() async {}
    func askToSaveFilter() {}
    func saveFilter(_ filter: FilterToSave, as typed: String) {}
    func askToDelete(_ collection: CollectionReference) {}
    func delete(_ collection: CollectionReference) {}
    func collectionMenu(for rows: [CollectionRowID]) -> [OutlineMenuItem] { [] }
}
