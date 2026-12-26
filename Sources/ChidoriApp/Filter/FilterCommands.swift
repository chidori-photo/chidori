import SwiftUI

/// The View menu's items for the filter, with the keys of Lightroom Classic.
struct FilterMenuItems: View {
    let model: AppModel

    var body: some View {
        // Never disabled. A menu takes its keys even then, so a backslash couldn't be typed.
        Button(model.filtering.showsBar ? "Hide Filter Bar" : "Show Filter Bar") {
            SelectionMenuItems.unlessTyping(in: model.panels?.window, isCharacter: true) {
                model.toggleFilterBar()
            }
        }
        .keyboardShortcut("\\", modifiers: [])
        Button("Filter by Keyword…") {
            SelectionMenuItems.unlessElsewhere(than: model.panels?.window) {
                model.chooseFilterKeywords()
            }
        }
        .keyboardShortcut("f", modifiers: .command)
        .disabled(model.openContents == nil)
        // Each choice does what a click in the bar does. The bar stays hidden if it is,
        // because the row in its place names the filter.
        Menu("Filter by Color Label") {
            let chosen = model.filtering.chosen.labels
            ColorLabelMenuItems(isChecked: chosen.contains, onSelect: model.toggleFilterLabel)
        }
        .disabled(model.openContents == nil)
        Menu("Filter by Rating") {
            FilterRatingItems(model: model)
        }
        .disabled(model.openContents == nil)
        Button(FilterText.clear) {
            model.clearFilter()
        }
        .disabled(model.openContents == nil || model.filtering.chosen.isEmpty)
        Button(CollectionText.saveFilter) {
            model.askToSaveFilter()
        }
        .disabled(!model.canSaveFilter)
    }
}
