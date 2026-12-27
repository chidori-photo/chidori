import Foundation
import ChidoriDomain
import ChidoriServices

/// Making and editing smart collections (decision 0023, "The editor").
extension AppModel {
    /// Whether a smart collection can be made or edited now.
    var canEditCollections: Bool {
        environment?.smartCollections != nil && hasLibrary && !collections.isAsking
    }

    func newSmartCollection() async {
        await openEditor(of: nil) { _ in nil }
    }

    /// Reads the rules and opens the sheet. If this version can't read them, asks first whether
    /// they can be replaced.
    func editRules(of collection: CollectionReference) async {
        await openEditor(of: collection) { try $0.collection(collection.id).rules }
    }

    /// Opens the sheet with new rules, after the user agreed to replace those that can't be read.
    func replaceRules(of collection: CollectionReference) async {
        // SwiftUI takes the question away only after its button has done its work.
        collections.toReplaceRules = nil
        await openEditor(of: collection) { _ in nil }
    }

    private func openEditor(
        of collection: CollectionReference?, reading readRules: @escaping @Sendable (SmartCollections) throws -> RuleTree?
    ) async {
        guard canEditCollections, let environment, let service = environment.smartCollections else {
            return
        }
        collections.error = nil
        let (keywords, store) = (environment.photoKeywords, environment.catalogStore)
        do {
            let (rules, tree, folders) = try await Task.detached(priority: .userInitiated) {
                let rules = try readRules(service)
                let folders = try rules?.targets.compactMap { target in
                    if case .folder(let id) = target { try store.folder(id: id) } else { nil }
                }
                return (rules, try keywords.all(), folders ?? [])
            }.value
            // During the `await`, the user may have opened another sheet.
            guard !collections.isAsking else {
                return
            }
            collections.editor = CollectionEditor(
                collection, rules: rules, context: ruleContext(keywords: tree, namedFolders: folders), today: today)
        } catch CatalogError.unreadableSmartCollection(let reference) where reference.name != nil {
            if !collections.isAsking {
                collections.toReplaceRules = reference
            }
        } catch {
            showCollectionError(.notEditable(
                name: collection.map { collections.name(of: $0.id) },
                collection.flatMap { CollectionProblem(error, of: $0.id) }))
        }
    }

    private func ruleContext(keywords: KeywordTree, namedFolders: [Folder]) -> RuleContext {
        RuleContext(
            keywords: keywords, folders: folderList, collections: collections.tree,
            namedFolders: Dictionary(namedFolders.map { ($0.id, $0) }) { first, _ in first })
    }

    /// The day that the user's calendar shows, in the form of capture dates.
    private var today: CaptureDay {
        .today(at: environment?.clock.nowMilliseconds() ?? 0, in: .current)
    }

    // MARK: - Closing the sheet

    /// What Cancel and Escape do. A save that still waits for earlier changes is taken back first.
    /// One that is being written goes on, and closes the sheet itself.
    func cancelEditing(_ editor: CollectionEditor) {
        guard editor.takeBackSaving() else {
            return
        }
        if editor.hasChanges {
            editor.isAskingToDiscard = true
        } else {
            closeEditor(editor)
        }
    }

    /// Closes the sheet of this editor and no other.
    func closeEditor(_ editor: CollectionEditor) {
        if collections.editor === editor {
            collections.editor = nil
        }
        editor.isAskingToDiscard = false
    }

    /// macOS closes the sheet when chidori is asked to quit, before chidori knows about that. If
    /// something could be lost, the sheet stays, and `canQuit` asks the user.
    func editorWasDismissed() {
        if let editor = collections.editor, !editor.hasChanges, !editor.isSaving {
            closeEditor(editor)
        }
    }

    // MARK: - Saving

    /// Saves the name and the rules in one step and closes the sheet. If that fails, the sheet
    /// stays with everything in it and says why.
    func saveEditedCollection() {
        guard let editor = collections.editor, !editor.isSaving, editor.whyNotSaved(in: collections.tree) == nil,
              let environment, let service = environment.smartCollections,
              let name = try? CollectionName(editor.name), let rules = try? editor.draft.rules(in: editor.context) else {
            return
        }
        guard editor.collection == nil || editor.replacesRules || editor.hasChanges else {
            closeEditor(editor)
            return
        }
        let number = editor.beginSaving(hasToWait: runningChangeCount > 0)
        let edited = editor.collection
        // Quitting waits for it here too.
        afterEarlierChanges { model in
            guard editor.beginWriting(number) else {
                return
            }
            do {
                let saved = try await Task.detached(priority: .userInitiated) {
                    if let edited {
                        try service.change(edited.id, to: name, rules: rules)
                    } else {
                        try service.save(rules, as: name)
                    }
                }.value
                await model.readCollections()
                model.closeEditor(editor)
                model.collections.unopenable.remove(saved.id)
                model.expandsCollections = true
                model.collections.highlighted = .collection(saved.id)
                model.say(CollectionText.saved(name.text))
                if model.openContents?.source == .collection(saved.id) {
                    // Not awaited by the change, because quitting waits for that.
                    Task { await model.showNewRules() }
                }
            } catch {
                await model.showSavingError(error, in: editor, using: environment)
            }
        }
    }

    private func showSavingError(
        _ error: any Error, in editor: CollectionEditor, using environment: AppEnvironment
    ) async {
        quitting?.hasOtherFailure = true
        switch error {
        case CatalogError.collectionNameTaken(let other):
            await readCollections()
            editor.nameProblem = CollectionText.nameTaken(by: other)
        case CatalogError.keywordNotFound:
            // The row then shows that it is gone.
            let keywords = environment.photoKeywords
            if let tree = try? await Task.detached(priority: .userInitiated, operation: { try keywords.all() }).value {
                editor.show(ruleContext(keywords: tree, namedFolders: Array(editor.context.namedFolders.values)))
            }
            editor.failure = EditorText.notSaved(because: "a keyword was deleted")
        case CatalogError.folderNotFound:
            editor.failure = EditorText.notSaved(because: "a folder is no longer in the catalog")
        case CatalogError.smartCollectionNotFound(let id) where id == editor.collection?.id:
            editor.failure = EditorText.notSaved(because: "it was deleted")
        case CatalogError.smartCollectionNotFound:
            editor.failure = EditorText.notSaved(because: "another smart collection was deleted")
        default:
            editor.failure = EditorText.couldNotSave
        }
        editor.savingFailed()
    }
}
