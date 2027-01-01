import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// The sheet that asks for the name of a new collection folder, or for another name of something in
/// the list. It stays until that is saved, so that no text is lost if the catalog refuses it.
///
/// `Identifiable` lets a sheet show it.
@MainActor
@Observable
final class CollectionNaming: Identifiable {
    /// What gets another name, or nil for a new collection folder.
    let renamed: CollectionEntry?
    /// Where it is or will be, or nil for the top level. That is also where a new one goes once a save
    /// was refused because the collection folder is gone. Otherwise the text could never be saved.
    private(set) var folderID: Int64?
    /// Whether the user has chosen Save, and that isn't over yet.
    fileprivate(set) var isSaving = false
    /// Why this text couldn't be saved.
    private var refusal: (text: String, reason: String)?

    /// For a new collection folder.
    init(folderID: Int64?) {
        renamed = nil
        self.folderID = folderID
    }

    init(renaming entry: CollectionEntry) {
        renamed = entry
        folderID = entry.folderID
    }

    /// What is in the field at first. Nothing if the name can't be read.
    var nameBefore: String { renamed?.name?.text ?? "" }

    /// Why Save is off for this text, or nil if it isn't.
    func problem(with text: String, in tree: CollectionTree?) -> String? {
        // An earlier change can move it while the sheet is open.
        let entry = renamed.map { tree?.current($0) ?? $0 }
        return CollectionText.problem(
            withName: text, of: entry, inFolder: entry.map(\.folderID) ?? folderID, in: tree)
    }

    /// Why this text couldn't be saved the last time. It can be tried again.
    func failure(of text: String) -> String? {
        refusal?.text == text ? refusal?.reason : nil
    }

    /// - Parameter why: From `AppModel.whyNotChanged(_:)`.
    fileprivate func refuse(_ text: String, because error: any Error, why: String) {
        if renamed == nil, case CatalogError.collectionFolderNotFound = error { folderID = nil }
        refusal = (text, CollectionText.whyNotNamed(error, isNew: renamed == nil, why: why))
        isSaving = false
    }
}

/// Making and deleting folders for smart collections, and names in the list (decision 0023,
/// section 7).
extension AppModel {
    /// Asks for the name of a new collection folder.
    ///
    /// - Parameter row: The one that it goes into or beside. Without one, the highlighted row.
    func newCollectionFolder(at row: CollectionRowID? = nil) {
        guard canEditCollections else {
            return
        }
        collections.error = nil
        collections.naming = CollectionNaming(folderID: collections.folderForNew(at: row ?? collections.highlighted))
    }

    /// Asks for another name of a smart collection or a collection folder.
    func askToRename(_ entry: CollectionEntry) {
        guard !collections.isAsking else {
            return
        }
        collections.error = nil
        collections.naming = CollectionNaming(renaming: entry)
    }

    /// Saves the name for which the sheet asked, and closes it. If that is refused, the sheet stays.
    func saveName(_ typed: String, for naming: CollectionNaming) {
        // Pressing Return twice saves once.
        guard !naming.isSaving, let environment, let service = environment.smartCollections,
              let name = try? CollectionName(typed) else {
            return
        }
        guard name.text != naming.nameBefore else {
            collections.naming = nil
            return
        }
        naming.isSaving = true
        // Quitting waits for it here too.
        afterEarlierChanges(mayChangePhotos: false) { model in
            // The user can cancel while it waits for the changes before.
            guard model.collections.naming === naming else {
                return
            }
            let (renamed, parentID) = (naming.renamed, naming.folderID)
            do {
                let row = try await model.changeCollections(renamed == nil ? .create : .rename, using: environment) {
                    if let renamed {
                        try service.rename(renamed, to: name)
                    } else {
                        try service.createFolder(named: name, inFolder: parentID)
                    }
                }.entry.row
                await model.readCollections()
                if model.collections.naming === naming {
                    model.collections.naming = nil
                }
                model.expandsCollections = true
                if renamed == nil { model.collections.showNew(row) } else { model.collections.show(row) }
                if case .collection(let id) = row {
                    // It couldn't be opened while its name couldn't be read.
                    model.collections.unopenable.remove(id)
                }
                model.say(renamed.map { CollectionText.renamed(CollectionText.name($0.name), to: name.text) }
                    ?? CollectionText.folderCreated(name.text, inFolder: parentID, in: model.collections.tree))
            } catch {
                model.quitting?.hasOtherFailure = true
                await model.readCollections()
                naming.refuse(typed, because: error, why: await model.whyNotChanged(error))
            }
        }
    }

    /// macOS closes the sheet when chidori is asked to quit, before chidori knows about that. While a
    /// name is being saved, the sheet stays until that is done, or says why it was refused. Otherwise it
    /// goes, because a name alone is quickly typed again.
    func nameSheetWasDismissed() {
        if collections.naming?.isSaving == false {
            collections.naming = nil
        }
    }

    // MARK: - Deleting

    /// Asks before a collection folder is deleted, and says how much is in it.
    func askToDelete(_ folder: CollectionFolder) {
        guard !collections.isAsking, let contents = try? collections.tree?.contents(of: folder.id) else {
            return
        }
        collections.error = nil
        collections.folderToDelete = CollectionFolderDeletion(folder: folder, contents: contents)
    }

    /// Deletes the collection folder that the user was asked about, or asks again if anything else is
    /// in it by now.
    func delete(_ deletion: CollectionFolderDeletion) {
        guard let environment, let service = environment.smartCollections else {
            return
        }
        let (id, name) = (deletion.folder.id, CollectionText.name(deletion.folder.name))
        afterEarlierChanges(mayChangePhotos: false) { model in
            do {
                try await model.changeCollections(.delete, using: environment) {
                    try service.deleteFolder(id, expecting: deletion.contents)
                }
                await model.readCollections()
                model.say(CollectionText.folderDeleted(name))
                if case .collection(let openID) = model.selectedSource, deletion.contents.collectionIDs.contains(openID) {
                    model.leaveDeletedCollection(openID)
                }
            } catch CatalogError.smartCollectionInUse(let users) {
                await model.readCollections()
                model.fail(.folderInUse(name: name, by: users.map(model.collections.path)))
            } catch CatalogError.collectionFolderChanged(let contents) {
                await model.readCollections()
                // Otherwise nobody would read the question.
                model.quitting?.hasOtherFailure = true
                if model.collections.isAsking {
                    model.fail(.folderNotDeleted(name: name, why: CatalogText.tryAgain))
                } else {
                    model.collections.folderToDelete = CollectionFolderDeletion(
                        folder: deletion.folder, contents: contents, isAskedAgain: true)
                }
            } catch {
                model.fail(.folderNotDeleted(name: name, why: await model.whyNotChanged(error)))
            }
        }
    }
}

extension CollectionText {
    /// Why the catalog refused the name.
    fileprivate static func whyNotNamed(_ error: any Error, isNew: Bool, why: String) -> String {
        switch error {
        case CatalogError.collectionNameTaken(let other): nameTaken(by: other)
        case CatalogError.collectionFolderNotFound, CatalogError.smartCollectionNotFound:
            // The sheet stays, and a new one then goes there.
            isNew ? "\(placeGone) Now it will be at the top level." : gone
        default: "\(isNew ? folderNotCreated : notRenamed) \(why)"
        }
    }
}
