import ChidoriDomain
import ChidoriServices

/// What the user does in the Keyword List. The keyboard stays in its field, as in the
/// field for adding keywords.
extension AppModel {
    /// Shows what the photos have that the panel is about now, or no marks until that is
    /// read. Only called when one of the two or the tree changes, because comparing a large
    /// selection for each row would take long.
    func updateKeywordMarks() {
        let photoCount = itemsForKeywords.count
        var marks: KeywordMarks?
        // Of more photos, the keywords aren't read.
        if photoCount > 0, photoCount <= Self.labelLimit, let shown = shownKeywords, let entries = shown.entries {
            marks = KeywordMarks(
                photoCount: shown.total,
                canAdd: shown.canAdd,
                counts: Dictionary(uniqueKeysWithValues: entries.filter { $0.count > 0 }.map { ($0.id, $0.count) }),
                tree: keywordTree)
        }
        if marks != keywordList.marks {
            keywordList.marks = marks
        }
    }

    /// Not there yet: a press is about what is selected when it ends.
    func startPress(on keywordID: Int64) -> () -> Void {
        { [self] in toggleKeyword(keywordID) }
    }

    /// What a click on the mark and Return do: take the keyword away if the mark says that all
    /// photos have it, and else give it to all of them.
    ///
    /// That is decided now and not when the change runs. The mark can be out of date until
    /// the panel has read the keywords again. A click then changes nothing, but never does
    /// the opposite of what the user saw.
    func toggleKeyword(_ keywordID: Int64) {
        let count = itemsForKeywords.count
        guard count > 0 else {
            // Not below the field for adding keywords, which can be out of view.
            setKeywordError(.nothingSelected)
            return
        }
        guard count <= Self.labelLimit else {
            setKeywordError(.tooManyItems(count))
            return
        }
        guard let marks = keywordList.marks else {
            setKeywordError(shownKeywords == nil ? .marksNotRead : .failed)
            return
        }
        changeSelectedKeyword(marks.mark(of: keywordID) == .onAll ? .remove(keywordID) : .add([.existing(keywordID)]))
    }

    /// Whether the mark of a keyword and its entry in the menu are enabled.
    func enablesKeywordMark(_ keywordID: Int64) -> Bool {
        keywordList.marks?.canChange(keywordID) == true && enablesPhotoChanges
    }

    /// Why that is off, or nil if it isn't. Apart from it, because this reads the selection: all
    /// marks in view would be drawn again for each photo that is selected.
    func whyKeywordMarkIsOff(_ keywordID: Int64) -> String? {
        guard !enablesKeywordMark(keywordID) else {
            return nil
        }
        if hasLeftFolder {
            return whatIsOpening
        }
        if itemsForKeywords.isEmpty {
            return KeywordText.selectFirst
        }
        if itemsForKeywords.count > Self.labelLimit {
            return KeywordText.tooMany
        }
        guard let marks = keywordList.marks else {
            return shownKeywords == nil ? KeywordText.stillReading : KeywordText.notRead
        }
        return marks.canChange(keywordID) ? KeywordText.stillChanging : KeywordText.cantGetKeywords
    }

    /// Shows only the photos with this keyword, or no longer. As in Lightroom Classic, it
    /// takes the place of the keywords that were chosen before. Chosen labels stay.
    func filterByKeyword(_ keywordID: Int64) {
        filterByKeyword(keywordID, isRemoving: filtering.chosen.keywordIDs == [keywordID])
    }

    /// The same for a menu item, which says which of the two it does. If the filter has changed
    /// since, other keywords stay in it when this one is removed.
    func filterByKeyword(_ keywordID: Int64, isRemoving: Bool) {
        var filter = filtering.chosen
        filter.keywordIDs = isRemoving ? filter.keywordIDs.subtracting([keywordID]) : [keywordID]
        // The bar names it. What it read before can lack a new keyword.
        filtering.keywords = keywordTree
        setFilter(filter)
    }

    /// Goes to the next or the previous row. Before the first one is none.
    ///
    /// - Returns: Whether there are any.
    func moveInKeywordList(forward: Bool) -> Bool {
        let rows = keywordList.rows
        guard !rows.isEmpty else {
            return false
        }
        let current = keywordList.highlighted.flatMap { id in rows.firstIndex { $0.keywordID == id } } ?? -1
        let index = min(current + (forward ? 1 : -1), rows.count - 1)
        guard index >= 0 else {
            keywordList.highlighted = nil
            return true
        }
        goToRow(rows[index])
        return true
    }

    /// The right arrow opens a keyword and then goes into it, the left one closes it or goes
    /// to the one it is in, as in the folder tree.
    ///
    /// - Returns: Whether the key was for the list. While there is a text, it moves in that.
    func stepInKeywordList(into: Bool) -> Bool {
        guard keywordList.text.isEmpty, let row = keywordList.highlightedRow else {
            return false
        }
        if let isOpen = row.isOpen, isOpen != into {
            keywordList.setOpen(into, row.keywordID)
            announceRow(row.keywordID)
        } else if into, row.isOpen == true {
            _ = moveInKeywordList(forward: true)
        } else if !into, let parentID = keywordTree?.keyword(id: row.keywordID)?.parentID,
                  let parent = keywordList.rows.first(where: { $0.keywordID == parentID }) {
            goToRow(parent)
        }
        return true
    }

    private func goToRow(_ row: KeywordListRow) {
        keywordList.highlighted = row.keywordID
        keywordList.highlightRequest += 1
        announceRow(row.keywordID)
    }

    /// Highlights a keyword as the arrow keys do, and gives the keyboard to the field above
    /// the list. The list doesn't scroll, or the second click of a double-click could be on
    /// the mark of another keyword.
    func clickOnKeyword(_ keywordID: Int64) {
        // A moment later, because the list takes the keyboard itself at the end of a click.
        Task {
            if keywordList.renamedID == keywordID {
                // Beside the field with its name. Otherwise Return would no longer be about that.
                keywordList.nameField.takeKeyboard()
            } else if keywordList.field.takeKeyboard(rowsBelow: keywordList.rows.count, inListOf: keywordList.nameField) {
                // By now, its row can be gone, for example because its parent was closed. Then
                // Return must not be about it.
                let hasRow = keywordList.rows.contains { $0.keywordID == keywordID }
                keywordList.highlighted = hasRow ? keywordID : nil
                announceRow(keywordID)
            }
        }
    }

    /// The keyboard stays in the field, so VoiceOver doesn't notice.
    private func announceRow(_ keywordID: Int64) {
        announceKeywords(spokenRow(keywordID))
    }

    /// What VoiceOver says about a row, or nil if the keyword has none.
    private func spokenRow(_ keywordID: Int64) -> String? {
        let rows = keywordList.rows
        guard let index = rows.firstIndex(where: { $0.keywordID == keywordID }) else {
            return nil
        }
        let parts = [rows[index].path, keywordList.spokenState(of: rows[index]), "\(index + 1) of \(rows.count)"]
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Highlights a keyword if it is in the list. Only for while the field above the list has
    /// the keyboard: without that, no key would be about it.
    ///
    /// - Returns: What VoiceOver says about it, or nil if it isn't highlighted. It belongs in
    ///   the message about the change before, because the window says only the last of several.
    func highlightKeyword(_ keywordID: Int64?) -> String? {
        guard let keywordID, let spoken = spokenRow(keywordID) else {
            return nil
        }
        keywordList.highlighted = keywordID
        keywordList.highlightRequest += 1
        return spoken
    }

    /// Escape goes back one step: from the narrowed list to the whole one, and from there
    /// to the photos.
    func leaveKeywordList() {
        if keywordList.text.isEmpty {
            panels?.focusPhotos()
        } else {
            keywordList.text = ""
        }
    }

    /// Gives the keyboard to the field above the list, and shows it if it is hidden.
    func goToKeywordList() {
        if !showsRightPanel {
            toggleRightPanel()
        }
        expandsKeywordList = true
        if keywordList.field.hasKeyboard, keywordList.highlightedRow != nil {
            // Already there. The field can be far above the keyword that the keys are about.
            keywordList.highlightRequest += 1
            return
        }
        keywordList.fieldRequest += 1
        keywordList.field.takeKeyboard()
    }

    // MARK: - Renaming

    /// Puts a field with its name in place of a keyword in the list, and shows that place: the
    /// panel can be hidden, or the keyword in one that is closed.
    func startRenamingKeyword(_ keywordID: Int64) {
        guard let keyword = keywordTree?.keyword(id: keywordID) else {
            return
        }
        keywordList.renamesFromField = keywordList.field.hasKeyboard
        keywordList.newName = keyword.name.text
        keywordList.renameProblem = nil
        keywordList.renamedID = keywordID
        // The menu can be that of a keyword in the filter's popover, which is a window of its own.
        filtering.isChoosingKeywords = false
        if !showsRightPanel {
            toggleRightPanel()
        }
        expandsKeywordList = true
        keywordList.showRow(of: keywordID)
        keywordList.nameField.takeKeyboard { [nameField = keywordList.nameField] in
            // The list scrolled to a row that it hadn't measured yet, and can be a little off.
            if let field = nameField.field {
                field.scrollToVisible(field.bounds)
            }
        }
    }

    /// Gives the keyword the name that the user typed. If it can't have that name, the text
    /// stays, and the reason stands below it.
    func renameKeyword() {
        guard let keywordID = keywordList.renamedID, let environment else {
            return
        }
        let typed = keywordList.newName
        afterEarlierChanges { model in
            do {
                let rename = try await model.changePhotos(using: environment) {
                    try $0.renameKeyword(keywordID, to: typed)
                }
                model.keywordRevision += 1
                // The new name is there before the field with it goes away.
                await model.readKeywordTree()
                let isUnchanged = rename.before == rename.after
                if model.keywordList.renamedID == keywordID {
                    model.endRenaming(highlighting: keywordID) {
                        isUnchanged ? nil : KeywordText.renamed(rename, highlighted: $0)
                    }
                } else if !isUnchanged {
                    model.announceKeywords(KeywordText.renamed(rename, highlighted: nil))
                }
                await model.filterAfterChange(.keywords)
            } catch {
                model.sayNotRenamed(error, keywordID)
            }
        }
    }

    private func sayNotRenamed(_ error: any Error, _ keywordID: Int64) {
        if case CatalogError.keywordNotFound = error {
            if keywordList.renamedID == keywordID {
                // Without the keyword, the field has no row.
                endRenaming(highlighting: nil) { _ in nil }
            }
            keywordRevision += 1
            setKeywordError(.keywordNotFound)
            return
        }
        let parent = keywordTree?.path(of: keywordID).dropLast().last?.name.text
        let problem = KeywordText.renameProblem(error, inside: parent)
        // Only below the text that it is about.
        if keywordList.renamedID == keywordID {
            keywordList.renameProblem = problem
        }
        announceKeywords(problem)
    }

    /// What Escape does in the field with the name.
    func stopRenamingKeyword() {
        endRenaming(highlighting: keywordList.renamedID) { $0 }
    }

    /// The keyboard goes back to where it was: the field above the list, with the keyword
    /// highlighted, or the photos. If something else has it by now, it stays there.
    ///
    /// - Parameter message: What to say, with what is said about the highlighted keyword.
    private func endRenaming(highlighting keywordID: Int64?, saying message: @escaping (String?) -> String?) {
        let movesKeyboard = keywordList.nameField.canPassOnKeyboard
        keywordList.renamedID = nil
        guard movesKeyboard, keywordList.renamesFromField else {
            if movesKeyboard {
                panels?.focusPhotos()
            }
            announceKeywords(message(nil))
            return
        }
        // Far down the list, the field has no view until the panel has scrolled to it.
        keywordList.fieldRequest += 1
        keywordList.field.takeKeyboard { [self] in
            announceKeywords(message(highlightKeyword(keywordID)))
        }
    }

    // MARK: - Deleting

    /// Finds out what deleting a keyword affects, and asks the user.
    func askToDeleteKeyword(_ keywordID: Int64) {
        keywordList.waitingQuestionCount += 1
        // The changes before can be about the same photos.
        afterEarlierChanges {
            await $0.askToDeleteNow(keywordID)
            $0.keywordList.waitingQuestionCount -= 1
        }
    }

    private func askToDeleteNow(_ keywordID: Int64) async {
        guard let keywords = environment?.photoKeywords else {
            return
        }
        noteThatNothingChanged()
        do {
            let read = try await Task.detached(priority: .userInitiated) {
                (tree: try keywords.all(), size: try keywords.deletionSize(of: keywordID))
            }.value
            let names = read.tree.path(of: keywordID).map(\.name.text)
            guard keywordsToConfirm == nil, keywordList.deletion == nil, keywordList.moving == nil else {
                // Pressing ⌘⌫ twice asks the same twice.
                if keywordList.deletion?.keywordID != keywordID {
                    setKeywordError(.questionWasOpen(names.suffix(1)))
                }
                return
            }
            keywordList.deletion = KeywordDeletion(
                keywordID: keywordID, path: names.joined(separator: " > "), size: read.size)
        } catch {
            sayNotDeleted(error)
        }
    }

    /// The question named other numbers of keywords or photos.
    private struct DeletionSizeChanged: Error {}

    /// Deletes the keyword that the user was asked about, or asks again if that would delete
    /// something else than the question said by now.
    func deleteKeyword(_ deletion: KeywordDeletion) {
        guard let environment else {
            return
        }
        afterEarlierChanges { model in
            do {
                let keywords = environment.photoKeywords
                let change = try await model.changePhotos(using: environment) {
                    // In here, so that no other change comes in between.
                    guard try keywords.deletionSize(of: deletion.keywordID) == deletion.size else {
                        throw DeletionSizeChanged()
                    }
                    return try $0.deleteKeyword(deletion.keywordID)
                }
                model.keywordRevision += 1
                let index = model.keywordList.rows.firstIndex { $0.keywordID == deletion.keywordID }
                let wasHighlighted = model.keywordList.highlighted == deletion.keywordID
                await model.readKeywordTree()
                var highlighted: String?
                // The next one, so that the arrow keys go on from there.
                let rows = model.keywordList.rows
                if wasHighlighted, let index, !rows.isEmpty, model.keywordList.field.hasKeyboard {
                    highlighted = model.highlightKeyword(rows[min(index, rows.count - 1)].keywordID)
                }
                model.announceKeywords(KeywordText.deleted(change, highlighted: highlighted))
                model.forgetDeletedKeywords(change)
                await model.showKeywordBadges(of: change, using: environment)
                await model.filterAfterChange(.keywords)
            } catch is DeletionSizeChanged {
                await model.askToDeleteNow(deletion.keywordID)
            } catch {
                model.sayNotDeleted(error)
            }
        }
    }

    /// Takes the keywords that the user deleted out of the filter, which would show no photo
    /// anymore. The one for ⇧K is no longer chosen, even if ⇧K created it: it mustn't create
    /// it again. If the deletion is undone, it is chosen again.
    func forgetDeletedKeywords(_ change: KeywordChange) {
        let deletedIDs = Set(change.deletedKeywords.map(\.id))
        if let id = chosenKeywordSetting?.id, deletedIDs.contains(id) {
            chosenKeywordSetting = ChosenKeyword(.existing(id))
        }
        var filter = filtering.chosen
        filter.keywordIDs.subtract(deletedIDs)
        setFilter(filter)
    }

    private func sayNotDeleted(_ error: any Error) {
        if case CatalogError.keywordNotFound = error {
            keywordRevision += 1
            setKeywordError(.keywordNotFound)
        } else {
            setKeywordError(.failed)
        }
    }
}
