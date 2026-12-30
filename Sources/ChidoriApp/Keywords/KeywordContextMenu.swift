import SwiftUI

/// What a right-click on a keyword offers, wherever the keyword is shown: use it, change it,
/// delete it.
///
/// It says for how many photos it adds or removes the keyword, and is off when the box in the
/// Keyword List is.
struct KeywordContextMenu: View {
    let model: AppModel
    let keywordID: Int64

    /// The Keyword List hands these to AppKit.
    var items: [OutlineMenuItem] {
        // Without the keyword, such as after it was deleted, macOS opens no empty menu.
        guard let name = KeywordText.titleName(of: keywordID, in: model.keywordTree) else {
            return []
        }
        // Among several keywords in the filter, choosing this one leaves only it.
        let isOnlyFilter = model.filtering.chosen.keywordIDs == [keywordID]
        let isOnAll = model.keywordList.marks?.mark(of: keywordID) == .onAll
        return [
            OutlineMenuItem(
                title: isOnlyFilter ? "Remove “\(name)” from the Filter" : "Show Only Photos with “\(name)”",
                isEnabled: model.enablesFilter, help: model.hasLeftFolder ? model.whatIsOpening : nil
            ) { model.filterByKeyword(keywordID, isRemoving: isOnlyFilter) },
            OutlineMenuItem(
                title: KeywordText.change(name, isRemoving: isOnAll, of: model.keywordPhotoCount),
                isEnabled: model.enablesKeywordMark(keywordID), help: model.whyKeywordMarkIsOff(keywordID)
            ) { model.changeKeyword(keywordID, isRemoving: isOnAll, of: model.photosOfMenuItem) },
            OutlineMenuItem(title: KeywordText.rename(name), isEnabled: true, startsGroup: true) {
                model.startRenamingKeyword(keywordID)
            },
            OutlineMenuItem(title: KeywordText.moveTitle(name), isEnabled: true) {
                model.startMovingKeyword(keywordID)
            },
            OutlineMenuItem(title: KeywordText.delete(name), isEnabled: true, startsGroup: true, isDestructive: true) {
                model.askToDeleteKeyword(keywordID)
            },
        ]
    }

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if item.startsGroup {
                Divider()
            }
            Button(item.title, role: item.isDestructive ? .destructive : nil, action: item.action)
                .disabled(!item.isEnabled)
                .help(item.help ?? "")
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
