import ChidoriDomain
import ChidoriServices

/// The smart collections in the sidebar (decision 0023): opening one, making one of the filter,
/// duplicating and deleting one.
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
            collections.renamed.countAgain()
            collections.editor?.show(read)
            // The title has its name.
            if case .collection(let old)? = folderContents?.opened, let new = collections.collection(old.id), new != old {
                folderContents = folderContents?.with(new)
            }
        }
    }

    // MARK: - Opening one

    /// Opens a smart collection, as `selectFolder` does a folder: the list shows it at once,
    /// the photos from before stay until its own are there, and the newest click counts.
    ///
    /// Its photos then stay as they are, also those that no longer fit its rules, until
    /// something opens again, or the user updates, sorts or shuffles them.
    func openCollection(_ id: Int64) async {
        guard let environment else {
            return
        }
        beginOpening()
        switch folderContents?.source ?? selectedSource {
        case .folder(let folderID): collections.folderBefore = folderID
        case .collection: break
        // A refresh couldn't read the open folder, or no folder was found yet.
        case nil: collections.folderBefore = browserError == .loadFailed ? tryAgain.folderID : nil
        }
        selectedSource = .collection(id)
        collections.highlighted = .collection(id)
        var choice = requestedChoice
        if pendingOrder?.turnsOnSubfolders == true {
            // A shuffle needed that in the folder, but not here.
            choice.showsSubfolders = showsSubfolders
        }
        if await showOrder(of: .collection(id), choice) {
            await finishOpening(using: environment)
        }
    }

    /// What the user did to a row: went to it, clicked it or pressed Return on it.
    ///
    /// A collection folder only gets the highlight. A click on the open collection changes
    /// nothing, because the photos would move.
    func chooseCollectionRow(_ row: CollectionRowID) {
        collections.highlighted = row
        if case .collection(let id) = row, selectedSource != .collection(id) {
            // AppKit says that a row is selected and right after that that it was clicked. A `Task`
            // would only begin after both. This one runs up to its first `await` at once, and then
            // the collection counts as chosen.
            Task.immediate { await openCollection(id) }
        }
    }

    /// What Return on a row does. It opens a smart collection, and edits the rules of the one that
    /// is open.
    func enterCollectionRow(_ row: CollectionRowID) {
        if case .collection(let id) = row, selectedSource == .collection(id), let collection = collections.collection(id) {
            Task.immediate { await editRules(of: collection) }
        } else {
            chooseCollectionRow(row)
        }
    }

    /// What a double-click does. Its first click has opened the smart collection.
    func editCollectionRow(_ row: CollectionRowID) {
        if case .collection(let id) = row, let collection = collections.collection(id) {
            Task.immediate { await editRules(of: collection) }
        }
    }

    /// What the window's title names.
    var openName: String? { namedSource?.name }

    /// Says why a smart collection couldn't be opened or sorted, and marks it in the list.
    func show(
        _ problem: CollectionProblem, as error: (String, CollectionProblem) -> CollectionActionError,
        ofCollection id: Int64
    ) {
        collections.unopenable.insert(id)
        showCollectionError(error(collections.name(of: id), problem))
    }

    func showCollectionError(_ error: CollectionActionError) {
        collections.error = error
        sayProblem(error.userMessage, about: .collections)
    }

    // MARK: - Saving the filter

    var canSaveFilter: Bool { canFilter && !filtering.chosen.isEmpty && !collections.isAsking }

    /// Asks for a name. The smart collection gets the folder and the filter that the window has
    /// now, and goes where the highlight is, like everything new.
    func askToSaveFilter() {
        guard canSaveFilter, let contents = openContents, let folder = contents.folder else {
            return
        }
        collections.error = nil
        let population = contents.allItems.population
        do {
            collections.filterToSave = FilterToSave(
                rules: try RuleTree(filtering.chosen, in: population),
                text: CollectionText.madeOf(
                    folder: folder.displayName, includesSubfolders: population.includesSubfolders,
                    filter: FilterText.summary(filtering.chosen, in: keywordTree, labels: labelText)),
                folderID: collections.folderForNew(at: collections.highlighted))
        } catch {
            fail(.tooManyRules)
        }
    }

    func saveFilter(_ filter: FilterToSave, as typed: String) {
        collections.filterToSave = nil
        guard let environment, let service = environment.smartCollections, let name = try? CollectionName(typed) else {
            return
        }
        // Quitting waits for it here too.
        afterEarlierChanges(mayChangePhotos: false) { model in
            do {
                let saved = try await model.changeCollections(.create, using: environment) {
                    try service.save(filter.rules, as: name, inFolder: filter.folderID)
                }
                await model.readCollections()
                model.expandsCollections = true
                model.collections.showNew(.collection(saved.id))
                model.say(CollectionText.saved(name.text, inFolder: saved.entry.folderID, in: model.collections.tree))
            } catch CatalogError.keywordNotFound, CatalogError.folderNotFound {
                model.fail(.filterTargetGone(name: name.text))
            } catch CatalogError.collectionFolderNotFound {
                await model.readCollections()
                model.fail(.placeGone(name: name.text))
            } catch CatalogError.collectionNameTaken(let other) {
                model.fail(.nameTaken(by: other))
            } catch {
                model.fail(.notSaved(name: name.text, why: await model.whyNotChanged(error)))
            }
        }
    }

    // MARK: - Duplicating

    /// Saves a copy beside it and shows its row. What is open stays open, as after saving a new one.
    func duplicate(_ collection: CollectionReference) {
        guard !collections.isAsking, let environment, let service = environment.smartCollections else {
            return
        }
        collections.error = nil
        let name = CollectionText.name(collection.name)
        afterEarlierChanges(mayChangePhotos: false) { model in
            do {
                let copy = try await model.changeCollections(.duplicate, using: environment) {
                    try service.duplicate(collection.id)
                }
                await model.readCollections()
                model.expandsCollections = true
                model.collections.showNew(.collection(copy.id))
                model.say(CollectionText.duplicated(
                    name, as: CollectionText.name(copy.entry.name), inFolder: copy.entry.folderID, in: model.collections.tree))
            } catch {
                await model.readCollections()
                if let problem = CollectionProblem(error, of: collection.id) {
                    model.fail(.notDuplicated(name: name, problem))
                } else {
                    model.fail(.couldNotDuplicate(name: name, why: await model.whyNotChanged(error)))
                }
            }
        }
    }

    // MARK: - Deleting

    func askToDelete(_ collection: CollectionReference) {
        guard !collections.isAsking else {
            return
        }
        collections.error = nil
        collections.toDelete = collection
    }

    /// Deletes the smart collection that the user was asked about.
    func delete(_ collection: CollectionReference) {
        guard let environment, let service = environment.smartCollections else {
            return
        }
        let name = CollectionText.name(collection.name)
        afterEarlierChanges(mayChangePhotos: false) { model in
            do {
                try await model.changeCollections(.delete, using: environment) { try service.delete(collection.id) }
                await model.readCollections()
                model.say(CollectionText.deleted(name))
                model.leaveDeletedCollection(collection.id)
            } catch CatalogError.smartCollectionInUse(let users) {
                model.fail(.inUse(name: name, by: users.map(model.collections.path)))
            } catch {
                model.fail(.notDeleted(name: name, why: await model.whyNotChanged(error)))
            }
        }
    }

    /// If this smart collection is open or opening, opens the folder from before.
    func leaveDeletedCollection(_ id: Int64) {
        guard selectedSource == .collection(id), let folderID = collections.folderBefore
                ?? currentSnapshot?.rootFolder?.id else {
            return
        }
        // Not awaited by the change, because quitting waits for that.
        Task { await selectFolder(folderID) }
    }

    /// The menu that a right-click in the list opens.
    func collectionMenu(for rows: [CollectionRowID]) -> [OutlineMenuItem] {
        guard let row = rows.first, let entry = collections.entry(row) else {
            return []
        }
        // `Task.immediate` starts at once, so that a second click finds the sheet.
        let isFree = !collections.isAsking
        var items = [
            OutlineMenuItem(title: CollectionText.new, isEnabled: canEditCollections) { [weak self] in
                Task.immediate { await self?.newSmartCollection(at: row) }
            },
            OutlineMenuItem(title: CollectionText.newFolder, isEnabled: canEditCollections) { [weak self] in
                self?.newCollectionFolder(at: row)
            },
        ]
        if case .collection(let collection) = entry {
            items.append(OutlineMenuItem(
                title: CollectionText.editRules, isEnabled: canEditCollections, startsGroup: true
            ) { [weak self] in
                Task.immediate { await self?.editRules(of: collection) }
            })
        }
        items.append(OutlineMenuItem(
            title: CollectionText.rename, isEnabled: isFree, startsGroup: entry.isFolder
        ) { [weak self] in
            self?.askToRename(entry)
        })
        if case .collection(let collection) = entry {
            items.append(OutlineMenuItem(title: CollectionText.newLikeThis, isEnabled: canEditCollections) { [weak self] in
                Task.immediate { await self?.newSmartCollection(like: collection) }
            })
            items.append(OutlineMenuItem(title: CollectionText.duplicate, isEnabled: isFree) { [weak self] in
                self?.duplicate(collection)
            })
        }
        items.append(moveMenuItem(for: entry))
        items.append(OutlineMenuItem(title: "Delete…", isEnabled: isFree, startsGroup: true) { [weak self] in
            self?.askToDelete(entry)
        })
        return items
    }

    /// Asks before a smart collection or a collection folder is deleted.
    func askToDelete(_ entry: CollectionEntry) {
        switch entry {
        case .folder(let folder): askToDelete(folder)
        case .collection(let collection): askToDelete(collection)
        }
    }

    /// Says why a change couldn't be made.
    func fail(_ error: CollectionActionError) {
        // Otherwise nobody would read it.
        quitting?.hasOtherFailure = true
        showCollectionError(error)
    }
}
