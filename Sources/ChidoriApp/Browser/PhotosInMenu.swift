import Observation
import ChidoriDomain

/// The photos that a context menu or the menu bar is about, and what it says about them.
///
/// Up to 100,000 can be selected, so this goes through them once, when the menu opens, and not
/// for each item. It never waits for the catalog: whoever makes it reads the labels of photos that
/// nobody scrolled to in the background, and the check mark appears once they are known.
@MainActor
@Observable
final class PhotosInMenu {
    /// All that the menu is about: what was selected, or only the photo that was clicked.
    let selection: MediaSelection
    /// Whether these were selected when the menu opened. If not, the menu leaves the selection
    /// alone, and an outline shows which photo it is about.
    let areSelected: Bool
    /// As in `PhotosMeant`.
    private let lookedSelected: Bool
    /// The photo that was clicked, whatever is active by the time of the choice. Nil while its
    /// details are loading.
    let clicked: MediaItem?
    /// How many of them can get keywords and ratings, 0 if none can. Nil if that isn't known, because the
    /// title must never have a wrong number.
    let keywordCount: Int?
    /// Those that couldn't be loaded (`AppModel.failedPhotos`).
    let failedIDs: Set<Int64>
    /// The different labels that they have now, where nil stands for no label. Empty while
    /// that isn't known.
    private var labels: Set<Label?> = []
    /// The same for the ratings, without files that can't get one and have none.
    private var ratings: Set<Rating> = []

    var count: Int { selection.count }
    /// What choosing an item is about.
    var meant: PhotosMeant {
        PhotosMeant(selection: selection, areSelected: areSelected, clicked: areSelected ? nil : clicked,
            lookedSelected: lookedSelected)
    }

    /// Whether all of them have this label.
    func isChecked(_ label: Label?) -> Bool { labels == [label] }
    func isChecked(_ rating: Rating) -> Bool { ratings == [rating] }

    /// Whether rating them can do anything. A file that chidori can't show can still have a rating
    /// from before, which the user can remove.
    var canBeRated: Bool { keywordCount != 0 || ratings.contains { $0 != .unrated } }

    /// What VoiceOver says if the photo isn't selected.
    var announcement: String {
        clicked.map { "Menu for \($0.displayName), which isn't selected" } ?? "Menu for a photo that isn't selected"
    }

    /// Whether the catalog has to say which labels they have, because too few of them are loaded.
    let needsLabels: Bool
    let needsRatings: Bool
    /// Asks the catalog for that, if anything does. Tests wait for it.
    @ObservationIgnored var catalogRead: Task<Void, Never>?

    /// - Parameters:
    ///   - summary: What is known about them without the catalog. Nil if nothing may be said about
    ///     them, such as when they are too many. Then nothing has to be asked either.
    ///   - keywordCount: How many can get keywords, if the catalog was asked that before.
    init(
        _ selection: MediaSelection, areSelected: Bool, clicked: MediaItem?, summary: PhotoSummary?,
        keywordCount: Int? = nil, lookedSelected: Bool = true, failedIDs: Set<Int64> = []
    ) {
        self.selection = selection
        self.areSelected = areSelected
        self.lookedSelected = lookedSelected
        self.clicked = clicked
        self.failedIDs = failedIDs
        guard let summary else {
            self.keywordCount = nil
            needsLabels = false
            needsRatings = false
            return
        }
        self.keywordCount = keywordCount
            ?? (summary.isComplete ? selection.count - summary.countWithoutKeywords : nil)
        // Two different ones say enough: then nothing is checked.
        needsLabels = !summary.isComplete && summary.labels.count < 2
        needsRatings = !summary.isComplete && summary.ratings.count < 2
        if !needsLabels { labels = summary.labels }
        if !needsRatings { ratings = summary.ratings }
    }

    /// Takes over what the catalog says. Nil if it wasn't asked or didn't answer, and then nothing
    /// changes.
    func show(labels: Set<Label?>?, ratings: Set<Rating>?) {
        if let labels { self.labels = labels }
        if let ratings { self.ratings = ratings }
    }
}

/// What the menu that opened last is about. It knows nothing about `AppModel`, which notes all of it when
/// a menu opens (`menuDidOpen`, `menuBarDidOpen`).
@MainActor
@Observable
final class OpenedMenu {
    /// The photos that were selected then, whichever menu it is. No view shows them.
    @ObservationIgnored var photos: PhotosMeant?
    /// What Repeat was about then.
    @ObservationIgnored var change: RepeatableChange?
    /// The photos that the menu bar was about when it opened last. `AppModel.photosInMenuBar` says
    /// whether it still is.
    var inMenuBar: PhotosInMenu?
}
