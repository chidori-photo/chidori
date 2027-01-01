import Foundation
import ChidoriDomain
import ChidoriServices

/// Making and editing smart collections (decision 0023, "The editor").
extension AppModel {
    /// Whether a smart collection can be made or edited now.
    var canEditCollections: Bool {
        environment?.smartCollections != nil && hasLibrary && !collections.isAsking
    }

    /// - Parameter row: The one that it goes into or beside. Without one, the highlighted row.
    func newSmartCollection(at row: CollectionRowID? = nil) async {
        await openEditor(of: nil, inFolder: collections.folderForNew(at: row ?? collections.highlighted)) { _ in nil }
    }

    /// Opens the sheet with the name of a folder and a rule for its photos. The new one goes where the
    /// highlight in the list of collections is, like everything new.
    func newSmartCollection(for folder: Folder) async {
        await openEditor(
            of: nil, inFolder: collections.folderForNew(at: collections.highlighted),
            startingWith: CollectionStart(for: folder)) { _ in nil }
    }

    /// Opens the sheet for a new smart collection with the rules of this one, which stays as it is.
    func newSmartCollection(like other: CollectionReference) async {
        await openEditor(of: nil, like: other) { try $0.collection(other.id).rules }
    }

    /// The one that a new smart collection can be made for, among the folders of a menu.
    func folderForCollection(among folderIDs: [Int64]) -> Folder? {
        let folders = folderList.known(folderIDs)
        return folders.count == 1 ? folders.first : nil
    }

    /// The tooltip of that item, or nil if it needs none.
    func whyNoCollection(for folderIDs: [Int64]) -> String? {
        folderList.known(folderIDs).count > 1 ? CollectionText.onlyOneFolder : nil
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

    /// - Parameters:
    ///   - collection: The one to edit, or nil for a new one.
    ///   - other: The one whose rules a new one gets. It then goes into the same collection folder.
    ///   - start: What a new one for a folder begins with.
    private func openEditor(
        of collection: CollectionReference?, like other: CollectionReference? = nil, inFolder folderID: Int64? = nil,
        startingWith start: CollectionStart? = nil,
        reading readRules: @escaping @Sendable (SmartCollections) throws -> RuleTree?
    ) async {
        guard canEditCollections, let environment, let service = environment.smartCollections else {
            return
        }
        collections.error = nil
        let (keywords, store) = (environment.photoKeywords, environment.catalogStore)
        do {
            let (rules, named) = try await Task.detached(priority: .userInitiated) {
                let rules = try readRules(service)
                let folderIDs = (rules?.targets ?? []).compactMap { target in
                    if case .folder(let id) = target { id } else { nil }
                }
                return (rules, try NamedNow(folderIDs: folderIDs, keywords, store, service))
            }.value
            // During the `await`, the user may have opened another sheet.
            guard !collections.isAsking else {
                return
            }
            let context = RuleContext(
                keywords: named.keywords, folders: named.folders, collections: collections.tree, uses: named.uses,
                editedID: collection?.id)
            // Either can have moved by now.
            let current = collection.map { collections.collection($0.id) ?? $0 }
            let otherNow = other.map { collections.collection($0.id) ?? $0 }
            let editor = CollectionEditor(
                current, inFolder: (current ?? otherNow).map(\.folderID) ?? folderID,
                startingWith: other == nil ? start : rules.map(CollectionStart.init(like:)), rules: rules,
                context: context, today: today)
            let id = editor.collection?.id
            editor.startCounting { [weak self] rules in
                do {
                    return .count(try await service.matchCount(of: rules, editing: id))
                } catch {
                    return .failed(EditorText.notCounted(error, editing: id, in: self?.collections.tree))
                }
            }
            collections.editor = editor
        } catch CatalogError.unreadableSmartCollection(let reference) where reference.name != nil && other == nil {
            if !collections.isAsking {
                collections.toReplaceRules = reference
            }
        } catch {
            let problem = (other ?? collection).flatMap { CollectionProblem(error, of: $0.id) }
            if let other {
                showCollectionError(.nothingLike(name: CollectionText.name(other.name), problem))
            } else {
                showCollectionError(.notEditable(name: collection.map { collections.name(of: $0.id) }, problem))
            }
            if problem == nil {
                // `weak`, or the model and this closure in it would keep each other in memory.
                collections.openEditorAgain = { [weak self] in
                    await self?.openEditor(
                        of: collection, like: other, inFolder: folderID, startingWith: start, reading: readRules)
                }
            }
        }
    }

    /// Looks again at what the rules name, so that a row with something that is gone, missing or
    /// renamed says so. What can't be read stays as it is.
    func updateRuleContext(of editor: CollectionEditor) async {
        guard let environment, let service = environment.smartCollections else {
            return
        }
        editor.lastLookUp += 1
        let number = editor.lastLookUp
        let (folderIDs, keywords, store) = (editor.draft.folderIDs, environment.photoKeywords, environment.catalogStore)
        let read = try? await Task.detached(priority: .userInitiated) {
            try NamedNow(folderIDs: folderIDs, keywords, store, service)
        }.value
        // A look-up that began later knows more, such as why the rules were just refused.
        guard let read, number == editor.lastLookUp else {
            return
        }
        var context = RuleContext(
            keywords: read.keywords, folders: read.folders, collections: collections.tree,
            uses: read.uses ?? editor.context.uses, editedID: editor.collection?.id)
        // Those that the user chose during the `await`.
        for (id, folder) in editor.context.folders where !folderIDs.contains(id) { context.add(folder) }
        editor.show(context)
    }

    /// Below the rules: how many photos fit, or why that isn't known.
    ///
    /// - Parameter below: What stands beside Save, so that the same isn't there twice.
    func matchText(for editor: CollectionEditor, above below: String?) -> String {
        if let problem = editor.ruleProblem.map({ EditorText.problem($0.reason) }) {
            return problem == below ? EditorText.notCountedYet : "\(EditorText.notCountedYet) \(problem)"
        }
        return EditorText.matches(
            editor.matches.answer, isCounting: editor.matches.isCounting, missesFolders: hasPartialCoverage)
    }

    /// What VoiceOver says once a new number is there.
    func spokenMatches(of editor: CollectionEditor) -> String {
        EditorText.matches(editor.matches.answer, isCounting: false, missesFolders: hasPartialCoverage)
    }

    private var hasPartialCoverage: Bool {
        if case .ready(let snapshot) = libraryState { snapshot.coverage?.isPartial == true } else { false }
    }

    /// The day that the user's calendar shows, in the form of capture dates.
    private var today: CaptureDay {
        .today(at: environment?.clock.nowMilliseconds() ?? 0, in: .current)
    }

    // MARK: - Closing the sheet

    /// What Cancel and Escape do. A save that still waits for earlier changes is taken back first.
    /// One that is being written goes on, and closes the sheet itself.
    ///
    /// While the user drags a rule, Escape only ends that.
    func cancelEditing(_ editor: CollectionEditor) {
        guard editor.drag.row == nil else {
            editor.drag.end()
            return
        }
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
        collections.editor?.drag.end()
        if let editor = collections.editor, !editor.hasChanges, !editor.isSaving {
            closeEditor(editor)
        }
    }

    // MARK: - Saving

    /// Saves the name, the place and the rules in one step and closes the sheet. If that fails, the sheet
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
        let (edited, folderID, destination) = (editor.collection, editor.folderID, editor.destination)
        // Quitting waits for it here too.
        afterEarlierChanges { model in
            guard editor.beginWriting(number) else {
                return
            }
            do {
                let saved = try await model.changeCollections(edited == nil ? .create : .edit, using: environment) {
                    if let edited {
                        try service.change(edited.id, to: name, movingTo: destination, rules: rules)
                    } else {
                        try service.save(rules, as: name, inFolder: folderID)
                    }
                }
                model.collections.counts.rulesChanged(of: saved.id)
                await model.readCollections()
                model.closeEditor(editor)
                model.collections.unopenable.remove(saved.id)
                model.expandsCollections = true
                if edited == nil {
                    model.collections.showNew(.collection(saved.id))
                    model.say(CollectionText.saved(name.text, inFolder: saved.entry.folderID, in: model.collections.tree))
                } else {
                    model.collections.show(.collection(saved.id))
                    model.say(CollectionText.saved(name.text))
                }
                if model.openContents?.source == .collection(saved.id) {
                    // Not awaited by the change, because quitting waits for that.
                    Task { await model.showNewRules() }
                }
            } catch {
                await model.showSavingError(error, in: editor)
            }
        }
    }

    private func showSavingError(_ error: any Error, in editor: CollectionEditor) async {
        quitting?.hasOtherFailure = true
        switch error {
        case CatalogError.collectionNameTaken(let other):
            await readCollections()
            editor.nameProblem = CollectionText.nameTaken(by: other)
        case CatalogError.keywordNotFound:
            // The row then shows that it is gone, here and below.
            await updateRuleContext(of: editor)
            editor.failure = EditorText.notSaved(because: "a keyword was deleted")
        case CatalogError.folderNotFound:
            await updateRuleContext(of: editor)
            editor.failure = EditorText.notSaved(because: "a folder is no longer in the catalog")
        case CatalogError.collectionFolderNotFound:
            await readCollections()
            editor.folderID = nil
            editor.failure = EditorText.notSaved(because: "the collection folder that it should go into was deleted")
        case CatalogError.smartCollectionNotFound(let id) where id == editor.collection?.id:
            editor.failure = EditorText.notSaved(because: "it was deleted")
        case CatalogError.smartCollectionLoop(let loop):
            await readCollections()
            await updateRuleContext(of: editor)
            editor.failure = EditorText.loop(loop, in: collections.tree)
        case CatalogError.smartCollectionNotFound:
            await readCollections()
            await updateRuleContext(of: editor)
            editor.failure = EditorText.notSaved(because: "another smart collection was deleted")
        default:
            editor.failure = EditorText.couldNotSave(await whyNotChanged(error))
        }
        editor.savingFailed()
    }
}

/// What rules can name, as the catalog has it now. Reading it isn't for the main thread.
private struct NamedNow: Sendable {
    let keywords: KeywordTree
    /// Those of the folders asked for that the catalog still has, also missing ones.
    let folders: [Folder]
    /// Nil if they couldn't be read. The rules can still be edited, because the catalog looks for
    /// loops again when it saves them.
    let uses: CollectionUses?

    init(
        folderIDs: some Sequence<Int64>, _ keywords: PhotoKeywords, _ store: any CatalogStore, _ service: SmartCollections
    ) throws {
        self.keywords = try keywords.all()
        folders = try folderIDs.compactMap { try store.folder(id: $0) }
        uses = try? service.uses()
    }
}
