import SwiftUI

/// What a right-click on a keyword offers, wherever the keyword is shown: use it, change it,
/// delete it.
///
/// It says for how many photos it adds or removes the keyword, and is off when the mark in the
/// Keyword List is.
struct KeywordContextMenu: View {
    let model: AppModel
    let keywordID: Int64

    var body: some View {
        // Without the keyword, such as after it was deleted, macOS opens no empty menu.
        if let name = model.keywordTree?.keyword(id: keywordID)?.name.text {
            // Among several keywords, the arrow is filled, but a click on it leaves only this one.
            Button(model.filtering.chosen.keywordIDs == [keywordID]
                ? "Remove “\(name)” from the Filter" : "Show Only Photos with “\(name)”") {
                model.filterByKeyword(keywordID)
            }
            .disabled(model.hasLeftFolder)
            .help(model.hasLeftFolder ? AppModel.folderIsOpening : "")
            let isOnAll = model.keywordList.marks?.mark(of: keywordID) == .onAll
            Button(KeywordText.change(name, isRemoving: isOnAll, of: model.keywordPhotoCount)) {
                // What the title says, even if the marks have changed since.
                model.changeSelectedKeyword(isOnAll ? .remove(keywordID) : .add([.existing(keywordID)]))
            }
            .disabled(!model.enablesKeywordMark(keywordID))
            .help(model.whyKeywordMarkIsOff(keywordID) ?? "")
            Divider()
            Button(KeywordText.rename(name)) { model.startRenamingKeyword(keywordID) }
            Divider()
            Button(KeywordText.delete(name), role: .destructive) { model.askToDeleteKeyword(keywordID) }
        }
    }
}

extension View {
    /// Gives a view that shows a keyword the menu for it.
    func keywordContextMenu(model: AppModel, keywordID: Int64) -> some View {
        contextMenu {
            KeywordContextMenu(model: model, keywordID: keywordID)
        }
    }

    /// Makes a keyword a row of the panel's list, with its menu. A list has one menu for each of
    /// its rows, so several keywords in one row would all get that of the first.
    func keywordListRow(model: AppModel, keywordID: Int64) -> some View {
        listRowInsets(EdgeInsets())
            .keywordContextMenu(model: model, keywordID: keywordID)
    }
}
