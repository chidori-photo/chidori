import Foundation
import ChidoriDomain
import ChidoriServices

/// Filtering the open folder (decision 0021, section 9).
///
/// One search runs at a time. A new order or new photos wait for it and are searched
/// afterward, because they can come several times a second while photos are indexed. Only
/// what makes its answer wrong cancels it: another filter, folder or sort order.
extension AppModel {
    /// Whether the photos in view can be filtered. In a smart collection that is still missing.
    var canFilter: Bool { openContents?.folder != nil }

    /// Whether the controls for that in view are enabled. They stay so for a moment while
    /// something else opens (`hasLeftFolder`).
    var enablesFilter: Bool { shownContents?.folder != nil }

    // MARK: - What the user does

    func toggleFilterBar() {
        filtering.showsBar.toggle()
        if !filtering.showsBar {
            filtering.isChoosingKeywords = false
        }
    }

    /// Shows the bar with the list for choosing keywords, ready to type.
    func chooseFilterKeywords() {
        guard canFilter else {
            return
        }
        filtering.showsBar = true
        filtering.isChoosingKeywords = true
    }

    /// Shows only the photos that this filter finds. What was shown before stays until
    /// they are found.
    func setFilter(_ filter: MediaFilter) {
        guard canFilter, filter != filtering.chosen else {
            return
        }
        filtering.chosen = filter
        filtering.failed = nil
        restartSearch()
    }

    func clearFilter() {
        setFilter(MediaFilter())
    }

    /// Chooses a label, or no longer. Nil stands for "no label".
    func toggleFilterLabel(_ label: Label?) {
        var filter = filtering.chosen
        if filter.labels.remove(label) == nil {
            filter.labels.insert(label)
        }
        setFilter(filter)
    }

    /// Nil for any rating.
    func chooseFilterRating(_ rating: RatingFilter?) {
        var filter = filtering.chosen
        filter.rating = rating
        setFilter(filter)
    }

    func toggleFilterKeyword(_ keywordID: Int64) {
        var filter = filtering.chosen
        if filter.keywordIDs.remove(keywordID) == nil {
            filter.keywordIDs.insert(keywordID)
        }
        setFilter(filter)
    }

    /// After an error.
    func tryFilterAgain() {
        guard canFilter, let failed = filtering.failed else {
            return
        }
        filtering.failed = nil
        filtering.chosen = failed
        restartSearch()
    }

    // MARK: - What the window shows

    /// Whether the row with the filter is there: the whole bar, or without it a line that
    /// says what is filtered. Not in a smart collection, but the bar comes back in the next folder.
    var showsFilterRow: Bool {
        guard (shownContents?.source ?? selectedSource)?.collectionID == nil else {
            return false
        }
        return filtering.showsBar || shownContents.map { !$0.filter.isEmpty || !filtering.chosen.isEmpty } == true
    }

    /// Whether the photos in view are the answer to another filter than the chosen one.
    var isLookingForPhotos: Bool {
        shownContents.map { $0.filter != filtering.chosen } ?? false
    }

    /// Whether the filter can't find some photos because folders of the view aren't
    /// completely indexed.
    var filterMayLackPhotos: Bool {
        guard let contents = shownContents, let folder = contents.folder, !filtering.chosen.isEmpty else {
            return false
        }
        return folderList.marks.isPartial(contents.allItems.population, openFolder: folder)
    }

    /// The filter to name while the bar is hidden. After Clear Filter, that is still the
    /// one before until all photos are there.
    var namedFilter: MediaFilter {
        filtering.chosen.isEmpty ? shownContents?.filter ?? MediaFilter() : filtering.chosen
    }

    /// The message about a search that failed. If it was for the filter in view, something
    /// has changed since, such as the label of a photo that doesn't fit anymore.
    var filterFailureText: String? {
        filtering.failed.map { $0 == shownContents?.filter ? FilterText.notUpdated : FilterText.failed }
    }

    // MARK: - Finding the photos

    /// Whether a filter hides photos, or a search is running, also the one that brings all
    /// photos back.
    var isFiltering: Bool {
        !filtering.chosen.isEmpty || folderContents?.filter.isEmpty == false || filtering.search != nil
    }

    /// Forgets the filter, because another folder opens. Lightroom Classic does so too.
    func endFilter() {
        filtering.search?.cancel()
        filtering.search = nil
        filtering.failed = nil
        filtering.isChoosingKeywords = false
        if !filtering.chosen.isEmpty {
            filtering.chosen = MediaFilter()
        }
    }

    /// Looks for the photos again, after the search that may be running.
    func filterAgain() {
        guard isFiltering else {
            return
        }
        filtering.request += 1
        if filtering.search == nil {
            startSearch()
        }
    }

    private func restartSearch() {
        filtering.search?.cancel()
        filtering.request += 1
        startSearch()
    }

    /// Whether the labels, ratings and keywords of photos can be changed now. Whatever changes them
    /// for the selection asks this first. While another folder opens they can't.
    ///
    /// With a filter, one change locks the next until `filterAfterChange` has returned.
    /// Otherwise the user could change a photo that is about to disappear, and mean the
    /// next one. After a refused change, all wait until `readRefusedItems` has returned.
    var canChangePhotos: Bool {
        !isLeavingFolder && !isChangeLocked
    }

    /// Whether the buttons that change keywords are enabled. They stay so for a moment while
    /// another folder opens, although `canChangePhotos` refuses what they do.
    var enablesPhotoChanges: Bool {
        !hasLeftFolder && !isChangeLocked
    }

    private var isChangeLocked: Bool {
        isUpdatingLabel || refusedReadCount > 0 || runningChangeCount > 0 && isFiltering
    }

    /// Every change to labels, ratings or keywords of photos ends with this, inside
    /// `afterEarlierChanges`. Returns once the view shows what fits now, or a message says
    /// that it couldn't be found out, or at once if the user has chosen to quit.
    func filterAfterChange(_ change: FilteredChange) async {
        // The window goes back to the filter in view if the search for the chosen one fails.
        guard change.matters(to: filtering.chosen)
                || folderContents.map({ change.matters(to: $0.filter) }) == true else {
            return
        }
        await unlessQuitting {
            $0.filterAgain()
            let request = $0.filtering.request
            if change == .keywords {
                await $0.loadFilterKeywords()
            }
            await $0.waitForAnswer(to: request)
        }
    }

    /// Returns once the view shows the answer to this request or a newer one.
    func waitForAnswer(to request: Int) async {
        // Not only one search: the running one may have asked before a change.
        while filtering.answer < request, let search = filtering.search {
            await search.value
        }
    }

    /// Takes over a refresh of the open folder while a filter hides photos. The photos in
    /// view stay until the search is done, but their details are read again.
    func showRefreshedFolder(_ loaded: ReadPhotos, in previous: OpenFolderContents) {
        dropItemReads()
        previous.loadedItems.markAllOutdated()
        folderContents = OpenFolderContents(
            opened: loaded.opened, snapshot: previous.snapshot, allItems: loaded.snapshot,
            filter: previous.filter, loadedItems: previous.loadedItems,
            hasPhotosInSubfolders: loaded.hasPhotosInSubfolders ?? previous.hasPhotosInSubfolders
        )
        showReadItems(loaded.items)
        // Each new order and each replacement cancels only what was started before it. If
        // later refreshes did so too, no search would end while photos are being indexed.
        var isOutdated = false
        if filtering.sortRevision != sortRevision {
            filtering.sortRevision = sortRevision
            isOutdated = true
        }
        if !selectionReplacements.isEmpty {
            // A selected item gives way to its replacement only in an answer that has both.
            filtering.replacements.merge(selectionReplacements) { $1 }
            selectionReplacements.removeAll()
            isOutdated = true
        }
        if placeChanges.nextCause == .refresh {
            // Another order waits for the search, because the views go to the active photo
            // when they get it.
            folderSnapshotRevision += 1
        }
        isOutdated ? restartSearch() : filterAgain()
    }

    private func startSearch() {
        // A `Task` made on the main actor runs there too, except while it awaits. So nothing
        // else can come between a check for cancellation and the lines after it.
        filtering.search = Task {
            await search()
        }
    }

    private func search() async {
        let request = filtering.request
        let filter = filtering.chosen
        guard !Task.isCancelled, let environment, let contents = folderContents else {
            return
        }
        do {
            let found = try await environment.filterMediaItems.execute(filter, in: contents.allItems)
            await show(found, of: filter, in: contents.allItems)
        } catch {
            // Without a new answer, the photos and the filter stay as they were.
            if !Task.isCancelled {
                filtering.chosen = folderContents?.filter ?? MediaFilter()
                filtering.failed = filter
            }
        }
        // Whoever canceled it has taken care of the rest.
        guard !Task.isCancelled else {
            return
        }
        filtering.answer = request
        if filtering.request == request {
            filtering.search = nil
        } else {
            startSearch()
        }
    }

    // MARK: - Showing them

    /// What the photos in view decide about: the selection, and where the grid and the
    /// filmstrip are scrolled to.
    private struct Place: Equatable, Sendable {
        var selection: MediaSelection
        var anchors: [ThumbnailGridViewLayout: BrowserScrollAnchor]
    }

    /// The same after other photos came into view.
    private struct NewPlace: Sendable {
        let place: Place
        let isSameOrder: Bool
        /// Among all photos that were searched.
        let highestID: Int64
        /// Set if the active photo, or one that tells where a view is, is still in the folder
        /// but doesn't fit the filter. Only the user does that, with another label or
        /// keyword. A refresh finds new photos, or doesn't find some anymore.
        let returnCause: ReturnCause?
    }

    /// - Parameter all: What was searched. It can be older than `folderContents` by now.
    private func show(_ found: MediaIDSnapshot, of filter: MediaFilter, in all: MediaIDSnapshot) async {
        var before: Place
        var new: NewPlace
        repeat {
            before = Place(selection: selection, anchors: browserScrollAnchors)
            new = await Self.place(
                before, from: folderContents?.snapshot, to: found, in: all, replacements: filtering.replacements)
            filtering.whilePlacing?()
            guard !Task.isCancelled else {
                return
            }
            // The user may have selected something else meanwhile.
        } while selection != before.selection
        guard let contents = folderContents else {
            return
        }

        let isAnotherPhoto = selection.activeID != new.place.selection.activeID
        let returnCause = contents.filter == filter ? new.returnCause : .filter
        folderContents = OpenFolderContents(
            opened: contents.opened, snapshot: found, allItems: contents.allItems, filter: filter,
            loadedItems: contents.loadedItems, hasPhotosInSubfolders: contents.hasPhotosInSubfolders
        )
        endMediaItemActionIfPhotoIsGone()
        filtering.highestID = new.highestID
        if contents.filter != filter {
            forgetNewPhotos()
        }
        let hasOldOrder = placeChanges.nextCause != .refresh
        // Loading the same photos again would only cost time.
        if !new.isSameOrder || hasOldOrder {
            // Another order or a refresh needs no noted place. And while the user scrolls,
            // the views stay where they are.
            if !hasOldOrder, let returnCause, browserScrollAnchors == before.anchors {
                restoreScroll(new.place.anchors, because: returnCause)
            }
            folderSnapshotRevision += 1
        } else {
            // The grid doesn't look again, but the filter may hide photos that were just found.
            newPhotos.show(found.itemIDs, highestOfAll: new.highestID)
        }
        filtering.replacements.removeAll()
        if filtering.failed == filter {
            filtering.failed = nil
        }
        if selection != new.place.selection {
            selection = new.place.selection
            if isAnotherPhoto {
                placeChanges.noteActivePhoto(by: .app)
            }
            recordBrowserStateChange()
        }
        if let activeID = selection.activeID {
            loadItemsIfNeeded(ids: [activeID])
        }
        if found.isEmpty {
            // Nothing is left that handles G and Esc.
            loupe = nil
        }
    }

    /// Lets the grid and the filmstrip go to these places at their next update.
    func restoreScroll(
        _ anchors: [ThumbnailGridViewLayout: BrowserScrollAnchor], because cause: ReturnCause
    ) {
        browserScrollAnchors = anchors
        scrollRestoreToken += 1
        func restore(_ layout: ThumbnailGridViewLayout) -> BrowserScrollRestore? {
            anchors[layout].map {
                BrowserScrollRestore(anchor: $0, token: scrollRestoreToken, cause: cause)
            }
        }
        gridScrollRestore = restore(.grid)
        filmstripScrollRestore = restore(.filmstrip)
    }

    /// Finds out what is selected and where the views are among the photos in `found`.
    /// Off the main actor, because it goes through all photos of the view.
    ///
    /// - Photos that are hidden now aren't selected anymore: nobody would see what a
    ///   change does to them.
    /// - If none is left, the next photo becomes the active one, or else the last one
    ///   before it. So photos can be labeled one after another although each disappears,
    ///   as in Lightroom Classic. If the photo has left the folder, nothing is selected, as
    ///   without a filter.
    @concurrent
    private nonisolated static func place(
        _ old: Place, from shown: MediaIDSnapshot?, to found: MediaIDSnapshot, in all: MediaIDSnapshot,
        replacements: [Int64: Int64]
    ) async -> NewPlace {
        var new = old
        var hidesPlace = false
        let shown = shown?.itemIDs ?? []
        new.selection.follow(from: shown, to: found.itemIDs, replacements: replacements)
        if let active = old.selection.activeID, new.selection.activeID != active {
            let nearest = all.nearest(to: active, in: found)
            hidesPlace = nearest != nil
            if new.selection.isEmpty {
                new.selection = MediaSelection(nearest)
            }
        }
        for (layout, anchor) in old.anchors {
            // Without any photo, it stays for when the filter is cleared.
            if let itemID = all.nearest(to: anchor.itemID, in: found), itemID != anchor.itemID {
                new.anchors[layout] = BrowserScrollAnchor(
                    itemID: itemID, offsetX: anchor.offsetX, offsetY: anchor.offsetY)
                hidesPlace = true
            }
        }
        let isAnotherPhoto = new.selection.activeID != old.selection.activeID
        return NewPlace(
            place: new, isSameOrder: shown == found.itemIDs, highestID: all.itemIDs.max() ?? 0,
            returnCause: !hidesPlace ? nil : isAnotherPhoto ? .activePhotoHidden : .notedPhotoHidden)
    }

    // MARK: - Keywords

    /// Reads all keywords, for the names in the bar and the suggestions.
    func loadFilterKeywords() async {
        guard let keywords = environment?.photoKeywords else {
            return
        }
        let read = try? await Task.detached(priority: .userInitiated) { try keywords.all() }.value
        filtering.couldNotReadKeywords = read == nil
        // Old names are better than none.
        if let read, read != filtering.keywords {
            filtering.keywords = read
        }
    }
}
