import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// The sheet that asks for the name of a collection folder. It stays until that is saved, so that
/// no text is lost if the catalog refuses it.
///
/// `Identifiable` lets a sheet show it.
@MainActor
@Observable
final class CollectionNaming: Identifiable {
    /// Where the new one goes, or nil for the top level. That is also where it goes once a save was
    /// refused because the collection folder is gone. Otherwise the text could never be saved.
    private(set) var folderID: Int64?
    /// Whether the user has chosen Save, and that isn't over yet.
    fileprivate(set) var isSaving = false
    /// Why this text couldn't be saved.
    private var refusal: (text: String, reason: String)?

    init(folderID: Int64?) { self.folderID = folderID }

    /// What is in the field at first.
    var nameBefore: String { "" }

    /// Why Save is off for this text, or nil if it isn't.
    func problem(with text: String, in tree: CollectionTree?) -> String? {
        CollectionText.problem(withName: text, inFolder: folderID, in: tree)
    }

    /// Why this text couldn't be saved the last time. It can be tried again.
    func failure(of text: String) -> String? {
        refusal?.text == text ? refusal?.reason : nil
    }

    fileprivate func refuse(_ text: String, because error: any Error) {
        if case CatalogError.collectionFolderNotFound = error { folderID = nil }
        refusal = (text, CollectionText.whyNotNamed(error))
        isSaving = false
    }
}

/// Making and deleting folders for smart collections (decision 0023, section 7).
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
    func askToRename(_ entry: CollectionEntry) {}

    /// Saves the name for which the sheet asked, and closes it. If that is refused, the sheet stays.
    func saveName(_ typed: String, for naming: CollectionNaming) {
        // Pressing Return twice saves once.
        guard !naming.isSaving, let service = environment?.smartCollections, let name = try? CollectionName(typed) else {
            return
        }
        naming.isSaving = true
        // Quitting waits for it here too.
        afterEarlierChanges(mayChangePhotos: false) { model in
            // The user can cancel while it waits for the changes before.
            guard model.collections.naming === naming else {
                return
            }
            let parentID = naming.folderID
            do {
                let folder = try await Task.detached(priority: .userInitiated) {
                    try service.createFolder(named: name, inFolder: parentID)
                }.value
                await model.readCollections()
                if model.collections.naming === naming {
                    model.collections.naming = nil
                }
                model.expandsCollections = true
                model.collections.show(.folder(folder.id))
                model.say(CollectionText.folderCreated(name.text))
            } catch {
                model.quitting?.hasOtherFailure = true
                await model.readCollections()
                naming.refuse(typed, because: error)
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
        guard let service = environment?.smartCollections else {
            return
        }
        let (id, name) = (deletion.folder.id, CollectionText.name(deletion.folder.name))
        afterEarlierChanges(mayChangePhotos: false) { model in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try service.deleteFolder(id, expecting: deletion.contents)
                }.value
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
                    model.fail(.folderNotDeleted(name: name))
                } else {
                    model.collections.folderToDelete = CollectionFolderDeletion(
                        folder: deletion.folder, contents: contents, isAskedAgain: true)
                }
            } catch {
                model.fail(.folderNotDeleted(name: name))
            }
        }
    }
}

extension CollectionText {
    /// Why the catalog refused the name of a collection folder.
    fileprivate static func whyNotNamed(_ error: any Error) -> String {
        switch error {
        case CatalogError.collectionNameTaken(let other): nameTaken(by: other)
        // The sheet stays, and then says that too.
        case CatalogError.collectionFolderNotFound: "\(placeGone) Now it will be at the top level."
        default: folderNotCreated
        }
    }
}
