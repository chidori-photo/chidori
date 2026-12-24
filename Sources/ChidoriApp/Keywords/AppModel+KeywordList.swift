import ChidoriDomain
import ChidoriServices

/// What the user does in the Keyword List. The keyboard stays in its field, as in the
/// field for adding keywords.
extension AppModel {
    /// Shows what the photos have that the panel is about now, or no marks until that is
    /// read. Only called when one of the two changes, because comparing a large selection
    /// for each row would take long.
    func updateKeywordMarks() {
        let photoCount = itemsForKeywords.count
        var marks: KeywordMarks?
        // Of more photos, the keywords aren't read.
        if photoCount > 0, photoCount <= Self.labelLimit, let entries = shownKeywords?.entries {
            marks = KeywordMarks(
                photoCount: photoCount,
                counts: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.count) }))
        }
        if marks != keywordList.marks {
            keywordList.marks = marks
        }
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

    /// Shows only the photos with this keyword, or no longer. As in Lightroom Classic, it
    /// takes the place of the keywords that were chosen before. Chosen labels stay.
    func filterByKeyword(_ keywordID: Int64) {
        var filter = filtering.chosen
        filter.keywordIDs = filter.keywordIDs == [keywordID] ? [] : [keywordID]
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
        announceRow(row.keywordID)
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
    private func highlightKeyword(_ keywordID: Int64?) -> String? {
        guard let keywordID, let spoken = spokenRow(keywordID) else {
            return nil
        }
        keywordList.highlighted = keywordID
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
        keywordList.fieldRequest += 1
        keywordList.field.takeKeyboard()
    }

    // MARK: - Renaming

    /// Puts a field with its name in place of a keyword in the list.
    func startRenamingKeyword(_ keywordID: Int64) {
        guard let keyword = keywordTree?.keyword(id: keywordID) else {
            return
        }
        keywordList.renamesFromField = keywordList.field.hasKeyboard
        keywordList.newName = keyword.name.text
        keywordList.renameProblem = nil
        keywordList.renamedID = keywordID
        keywordList.nameField.takeKeyboard()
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

    func askToDeleteKeyword(_ keywordID: Int64) {}

    func deleteKeyword(_ deletion: KeywordDeletion) {}
}
