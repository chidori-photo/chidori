import ChidoriDomain
import ChidoriServices

/// The smart collections in the sidebar (decision 0023): making one of the filter, and deleting
/// one.
extension AppModel {
    /// Reads them again. The list from before stays until then, and also if that fails.
    func readCollections() async {
        guard let service = environment?.smartCollections else {
            return
        }
        collections.lastRead += 1
        let number = collections.lastRead
        let read = try? await Task.detached(priority: .userInitiated) { try service.tree() }.value
        // A read that began later knows more.
        guard number == collections.lastRead else {
            return
        }
        collections.couldNotRead = read == nil
        if let read {
            collections.tree = read
        }
    }

    // MARK: - Opening one

    /// Opens a smart collection. Not yet.
    func openCollection(_ id: Int64) async {}

    /// What the window's title names.
    var openName: String? { openFolder?.displayName }

    // MARK: - Saving the filter

    var canSaveFilter: Bool { openContents != nil && !filtering.chosen.isEmpty }

    /// Asks for a name. The smart collection gets the folder and the filter that the window has
    /// now.
    func askToSaveFilter() {
        guard canSaveFilter, let contents = openContents else {
            return
        }
        collections.error = nil
        let population = contents.allItems.population
        do {
            collections.filterToSave = FilterToSave(
                rules: try RuleTree(filtering.chosen, in: population),
                text: CollectionText.madeOf(
                    folder: contents.folder.displayName, includesSubfolders: population.includesSubfolders,
                    filter: FilterText.summary(filtering.chosen, in: filtering.keywords)))
        } catch {
            fail(.tooManyRules)
        }
    }

    func saveFilter(_ filter: FilterToSave, as typed: String) {
        collections.filterToSave = nil
        guard let service = environment?.smartCollections, let name = try? CollectionName(typed) else {
            return
        }
        // Quitting waits for it here too.
        afterEarlierChanges { model in
            do {
                let saved = try await Task.detached(priority: .userInitiated) {
                    try service.save(filter.rules, as: name)
                }.value
                await model.readCollections()
                model.expandsCollections = true
                model.collections.highlighted = .collection(saved.id)
                model.say(CollectionText.saved(name.text))
            } catch CatalogError.keywordNotFound, CatalogError.folderNotFound {
                model.fail(.notSaved(name: name.text, isSomethingGone: true))
            } catch CatalogError.collectionNameTaken(let other) {
                model.fail(.nameTaken(by: other))
            } catch {
                model.fail(.notSaved(name: name.text, isSomethingGone: false))
            }
        }
    }

    // MARK: - Deleting

    func askToDelete(_ collection: CollectionReference) {
        collections.error = nil
        collections.toDelete = collection
    }

    /// Deletes the smart collection that the user was asked about.
    func delete(_ collection: CollectionReference) {
        guard let service = environment?.smartCollections else {
            return
        }
        let name = CollectionText.name(collection.name)
        afterEarlierChanges { model in
            do {
                try await Task.detached(priority: .userInitiated) { try service.delete(collection.id) }.value
                await model.readCollections()
                model.say(CollectionText.deleted(name))
            } catch CatalogError.smartCollectionInUse(let users) {
                model.fail(.inUse(name: name, by: users.map { CollectionText.name($0.name) }))
            } catch {
                model.fail(.notDeleted(name: name))
            }
        }
    }

    /// The menu that a right-click in the list opens. Folders have none yet.
    func collectionMenu(for rows: [CollectionRowID]) -> [OutlineMenuItem] {
        guard case .collection(let id)? = rows.first, let collection = collections.collection(id) else {
            return []
        }
        return [OutlineMenuItem(title: "Delete…", isEnabled: true) { [weak self] in self?.askToDelete(collection) }]
    }

    private func fail(_ error: CollectionActionError) {
        collections.error = error
        // Otherwise nobody would read it.
        quitting?.hasOtherFailure = true
        say(MessageKind.problem.spoken(error.userMessage))
    }
}
