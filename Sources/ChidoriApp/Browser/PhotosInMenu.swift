import Observation
import ChidoriDomain

/// The photos that a context menu or the menu bar is about, and what it says about them.
///
/// Up to 100,000 can be selected, so this goes through them once, when the menu opens, and not
/// for each item. It never waits for the catalog: the labels of photos that nobody scrolled
/// to are read in the background, and the check mark appears once they are known.
@MainActor
@Observable
final class PhotosInMenu {
    /// All that the menu is about: what was selected, or only the photo that was clicked.
    let selection: MediaSelection
    /// Whether these were selected when the menu opened. If not, the menu leaves the selection
    /// alone, and an outline shows which photo it is about.
    let areSelected: Bool
    /// The photo that was clicked, whatever is active by the time of the choice. Nil while its
    /// details are loading.
    let clicked: MediaItem?
    /// How many of them can get keywords, 0 if none can. Nil if that isn't known, because the
    /// title must never have a wrong number.
    let keywordCount: Int?
    /// The different labels that they have now, where nil stands for no label. Empty while
    /// that isn't known.
    private var labels: Set<Label?> = []

    var count: Int { selection.count }

    /// Whether all of them have this label.
    func isChecked(_ label: Label?) -> Bool { labels == [label] }

    /// What VoiceOver says if the photo isn't selected.
    var announcement: String {
        clicked.map { "Menu for \($0.displayName), which isn't selected" } ?? "Menu for a photo that isn't selected"
    }

    init(_ selection: MediaSelection, areSelected: Bool, clicked: MediaItem?, in model: AppModel) {
        self.selection = selection
        self.areSelected = areSelected
        self.clicked = clicked
        // More can get neither a label nor keywords. Choosing one says so.
        guard selection.count <= AppModel.labelLimit, let loaded = model.folderContents?.loadedItems else {
            keywordCount = nil
            return
        }
        let summary = loaded.summary(of: selection.itemIDs)
        if model.showsRightPanel, let shown = model.selectionKeywords, shown.entries != nil,
           shown.itemIDs == selection.itemIDs {
            // The panel has asked the catalog about the same photos, also those that aren't loaded.
            keywordCount = shown.canAdd ? shown.total : 0
        } else {
            keywordCount = summary.isComplete ? selection.count - summary.countWithoutKeywords : nil
        }
        if summary.isComplete || summary.labels.count > 1 {
            labels = summary.labels
        } else if let store = model.environment?.catalogStore {
            let itemIDs = selection.itemIDs
            model.menuLabelRead = Task {
                let read = Task.detached(priority: .userInitiated) { try store.colorLabels(ofItems: itemIDs) }
                // Without an answer, no label is checked.
                labels = (try? await read.value) ?? []
            }
        }
    }
}
