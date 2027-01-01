import ChidoriDomain
import ChidoriServices

/// Changing the labels and keywords of photos, the labels of folders, and smart collections, so that it can be
/// undone (decision 0021, section 4).
extension AppModel {
    /// Runs one change after the other, in the order in which the user asked for them.
    /// Undo and redo wait here too, so ⌘Z takes back a change that is still running.
    ///
    /// Read what the change is for before calling this: the user may select other photos
    /// while it waits.
    ///
    /// - Parameter mayChangePhotos: Whether an open smart collection may find other photos
    ///   afterwards. If so, it compares all of its photos.
    @discardableResult
    func afterEarlierChanges(
        mayChangePhotos: Bool = true, _ change: @escaping @MainActor (AppModel) async -> Void
    ) -> Task<Void, Never> {
        let earlier = newestChange
        if runningChangeCount == 0 {
            // Some failures are told at once, without a change that runs.
            toldFailureCount = failedChangeCount
        }
        runningChangeCount += 1
        let task = Task {
            await earlier?.value
            await change(self)
            runningChangeCount -= 1
            toldFailureCount = failedChangeCount
            if mayChangePhotos {
                collectionMayHaveChanged(byUser: true)
            }
            searchAgainAfterEarlierChanges()
        }
        newestChange = task
        return task
    }

    /// Makes one change to the labels or keywords of photos, to the labels of folders, or to smart
    /// collections (`changeCollections`). All of them go through here, inside `afterEarlierChanges`, because
    /// only these can be undone.
    ///
    /// `isolated` runs the closure in the actor: away from the main thread, and nothing
    /// else changes any of them meanwhile.
    ///
    /// - Parameter isNew: False for undo and redo.
    func makeChange<Result: Sendable>(
        using environment: AppEnvironment,
        isNew: Bool = true,
        _ change: @Sendable (isolated UndoableChanges) throws -> Result
    ) async throws -> Result {
        // Before the change, or they would stand beside the message that this one failed.
        undoReport = nil
        keywordNotice = nil
        do {
            let result = try await environment.undoableChanges.make(in: folderContents?.source, change)
            undoState = await environment.undoableChanges.state
            collections.counts.annotationsChanged(await environment.undoableChanges.takeChanged())
            if isNew, undoState.isAfterEmptyChange {
                emptyChangeCount += 1
            }
            return result
        } catch {
            failedChangeCount += 1
            await noteDamage(in: error)
            throw error
        }
    }

    var undoMenu: UndoMenu {
        guard runningChangeCount == 0 else {
            // Only once it is done is it known what the next ⌘Z takes back.
            return UndoMenu(undo: "", redo: "")
        }
        return UndoMenu(
            undo: undoState.undo.map { UndoText.name($0, labels: labelText) },
            redo: undoState.redo.map { UndoText.name($0, labels: labelText) })
    }

    /// Undoes the newest change, or does the one again that was undone last.
    ///
    /// While a change is running, the user means that one. If it fails or changes nothing,
    /// there is nothing to undo of it, and an older change that the user didn't mean stays.
    /// That is so for each change that wasn't done when the user asked, not only the last:
    /// several quick ⌘Z are for several of them.
    @discardableResult
    func takeBack(_ direction: UndoDirection) -> Task<Void, Never> {
        let (failures, emptyChanges) = (failedChangeCount, emptyChangeCount)
        return afterEarlierChanges {
            if $0.failedChangeCount != failures {
                $0.quitting?.hasOtherFailure = true
                $0.report(UndoReport(text: UndoText.nothingDone(direction), isShown: true, kind: .problem))
            } else if $0.emptyChangeCount != emptyChanges {
                $0.report(UndoReport(text: UndoText.nothingToTakeBack(direction), isShown: true, kind: .note))
            } else {
                await $0.takeBackNow(direction)
            }
        }
    }

    /// Undoes what a message is about, as ⌘Z does, but only as long as nothing else was changed since
    /// then. Another change can be waiting or running when the user presses the button.
    ///
    /// - Parameter step: The number of that change (`UndoHistory.newestStep`).
    func undo(only step: Int) {
        // At the press, because the change is as good as undone, and a second press has nothing to do.
        keywordNotice = nil
        afterEarlierChanges { await $0.takeBackNow(.undo, only: step) }
    }

    private func takeBackNow(_ direction: UndoDirection, only step: Int? = nil) async {
        guard let environment else {
            return
        }
        // Changes run one after the other, so none can come in between from here on.
        if let step {
            let newest = await environment.undoableChanges.newestStep ?? 0
            if newest != step {
                // The numbers only grow. If the newest is older, ⌘Z was faster and has said what it did.
                if newest > step {
                    report(UndoReport(text: UndoText.changedSince, isShown: true, kind: .note))
                }
                return
            }
        }
        // The user may mean the change that did nothing, so has to be told which one it was.
        let isAfterEmptyChange = undoState.isAfterEmptyChange
        do {
            let result = try await makeChange(using: environment, isNew: false) { changes in
                switch direction {
                case .undo: try changes.undo()
                case .redo: try changes.redo()
                }
            }
            // Nil if a change before this one left nothing to take back.
            guard let result else {
                return
            }
            let change = result.undone.change
            let itemIDs = change.itemIDs
            if case .keywords(let keywords) = change, result.action == .deleteKeyword {
                // Redo deletes them again.
                forgetDeletedKeywords(keywords)
            }
            await showChange(change, of: itemIDs, using: environment)
            let hasLeftOut = result.undone.leftOutCount > 0 || result.undone.takenName != nil
                || !result.undone.newNames.isEmpty || !result.undone.notMoved.isEmpty || result.undone.refusal != nil
            var folderName: String?
            var foldersHadTheLabels = false
            if case .folderLabels(let labels) = change {
                folderName = labels.folders.first.flatMap { folderList.known([$0.folderID]).first?.displayName }
                foldersHadTheLabels = labels.folders.isEmpty && !hasLeftOut
            }
            report(UndoReport(
                text: UndoText.report(result, direction, folderName: folderName, labels: labelText),
                isShown: hasLeftOut || isAfterEmptyChange || visibleItemIDs.isDisjoint(with: itemIDs),
                kind: hasLeftOut ? .problem : foldersHadTheLabels ? .note : .done
            ))
        } catch {
            let action = direction == .undo ? undoState.undo : undoState.redo
            report(UndoReport(text: UndoText.failure(action, direction, error, labels: labelText), isShown: true, kind: .problem))
        }
    }

    /// Shows what the photos, the folders or the smart collections have now. Photos can be anywhere in
    /// the library, so this only reads those that the open folder has details of. The others are read
    /// when a cell shows them.
    private func showChange(
        _ change: UndoableChange, of itemIDs: [Int64], using environment: AppEnvironment
    ) async {
        switch change {
        case .keywords, .rename:
            // The panel reads them again.
            keywordRevision += 1
            if case .keywords(let keywords) = change {
                await showKeywordBadges(of: keywords, using: environment)
            }
            await filterAfterChange(.keywords)
        case .ratings(let ratings):
            for photo in ratings.photos {
                ratingsSetDuringLoad[photo.itemID] = photo.after
            }
            await showAgain(itemIDs, using: environment)
            await filterAfterChange(.ratings)
        case .colorLabels(let labels):
            for photo in labels.photos {
                labelsSetDuringLoad.updateValue(photo.after, forKey: photo.itemID)
            }
            await showAgain(itemIDs, using: environment)
            // Also without any of them: they may fit the filter that hides them.
            await filterAfterChange(.labels)
        case .folderLabels(let labels):
            await showFolderLabels(labels)
        case .collections(let change):
            await showUndone(change)
        }
    }

    /// Shows which of these photos have keywords after a change. The change says which ones they got
    /// or lost, but not whether they have others.
    func showKeywordBadges(of change: KeywordChange, using environment: AppEnvironment) async {
        keywordsChangedDuringLoad.note(
            change, isLoading: loadGeneration != endedLoadGeneration || runningPageReads > 0)
        await showAgain(change.photos.map(\.itemID), using: environment)
    }

    /// Shows photos as a change returned them, if the open folder has details of them. A read that is
    /// still running has what they were before. It doesn't replace what is shown here.
    ///
    /// The folder can have been refreshed before the window heard of the change, and those details can
    /// be newer: once a photo has its first label, chidori may find another one in its place
    /// (`showFoundPhotos`). Then the catalog says what is true now.
    ///
    /// - Parameter generation: `itemLoadGeneration` from before the change.
    func showChanged(_ items: [MediaItem], since generation: Int, using environment: AppEnvironment) async {
        guard generation == itemLoadGeneration else {
            await showAgain(items.map(\.id), using: environment)
            return
        }
        showReadItems(items.filter { isLoadedOrLoading($0.id) })
    }

    /// Reads those of these photos again that the open folder has details of.
    private func showAgain(_ itemIDs: [Int64], using environment: AppEnvironment) async {
        let shown = itemIDs.filter(isLoadedOrLoading)
        guard !shown.isEmpty else {
            return
        }
        let generation = itemLoadGeneration
        let service = environment.getMediaItems
        let read = try? await Task.detached(priority: .userInitiated) {
            try service.execute(ids: shown)
        }.value
        // Another folder can be open by now.
        showItems((read ?? []).filter { isLoadedOrLoading($0.id) }, readSince: generation)
    }

    /// Whether the window has details of an item, or a read is running that may have
    /// started before a change.
    func isLoadedOrLoading(_ itemID: Int64) -> Bool {
        folderContents?.loadedItems[itemID] != nil || pendingItemLoads.contains(itemID)
    }

    /// Says that the last change did nothing, so that the user knows that undo is about the one
    /// before. Shown where the messages about undo are.
    ///
    /// - Parameters:
    ///   - reason: Without the period at the end.
    ///   - problem: What it is about if it also says that some files were left out.
    func reportEmptyChange(_ reason: String, problem: ProblemTopic? = nil) {
        undoReport = UndoReport(text: "\(reason).", isShown: true, kind: problem == nil ? .note : .problem)
        if let problem {
            sayProblem(reason, about: problem)
        } else {
            say(MessageKind.note.spoken(reason))
        }
    }

    private func report(_ report: UndoReport) {
        undoReport = report
        undoReportSequence += 1
    }
}
