import ChidoriDomain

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
        let rows = keywordList.rows
        guard let index = rows.firstIndex(where: { $0.keywordID == keywordID }) else {
            return
        }
        let parts = [rows[index].path, keywordList.spokenState(of: rows[index]), "\(index + 1) of \(rows.count)"]
        announceKeywords(parts.filter { !$0.isEmpty }.joined(separator: ", "))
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
}
