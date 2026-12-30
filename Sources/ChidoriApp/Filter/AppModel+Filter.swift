import Foundation
import ChidoriDomain
import ChidoriServices

/// Filtering the open folder (decision 0021, section 9).
///
/// One search runs at a time. What a refresh finds waits for it and is searched afterward,
/// because that can come several times a second while photos are indexed. Only what the user
/// asks for cancels it: another filter, folder or sort order, or Update.
///
/// Photos in view that no longer fit stay until the user chooses Update, as in a smart
/// collection (decision 0023, section 8). So only what the user asks for leaves photos out:
/// another filter, another order, or Update (`searchForWhatFits`). `PhotoComparison` tells
/// whether Update would change something. A search after a refresh finds that out too.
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
        searchForWhatFits()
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

    /// Any label, or none. The rest of the filter stays.
    func clearFilterLabels() {
        var filter = filtering.chosen
        filter.labels = []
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

    /// After an error. What comes of it is always told, also if it is the same as before.
    func tryFilterAgain() {
        guard canFilter, let failed = filtering.failed else {
            return
        }
        if failed != folderContents?.filter {
            filtering.failed = nil
            filtering.chosen = failed
            searchForWhatFits()
        } else if filtering.failedShowsOnlyWhatFits {
            Task.immediate { await showWhatFitsTheFilter() }
        } else {
            // It failed after a refresh or in a comparison. So nobody asked for the photos that no
            // longer fit to go.
            filtering.failed = nil
            filtering.isRetry = true
            filterAgain()
        }
    }

    // MARK: - What the window shows

    /// See `FilterState.showsRow`.
    var showsFilterRow: Bool {
        filtering.showsRow(
            over: shownContents?.filter,
            inCollection: (shownContents?.source ?? selectedSource)?.collectionID != nil)
    }

    /// What the button and the menu item for the bar do next.
    var filterBarTitle: String { filtering.showsBar ? "Hide Filter Bar" : "Show Filter Bar" }

    /// Whether a filter hides photos, as the row above them says too.
    var isFiltered: Bool { enablesFilter && !namedFilter.isEmpty }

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

    /// See `FilterState.named`.
    var namedFilter: MediaFilter {
        filtering.named(over: shownContents?.filter ?? MediaFilter())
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
        // Can hold millions of IDs.
        filtering.searched = nil
        filtering.failed = nil
        filtering.isRetry = false
        filtering.isChoosingKeywords = false
        if !filtering.chosen.isEmpty {
            filtering.chosen = MediaFilter()
        }
    }

    /// Looks for the photos again, after the search that may be running. What is in view stays, and
    /// photos that are new in the folder come if they fit.
    func filterAgain() {
        guard isFiltering else {
            return
        }
        // The answer takes it into account. If the user asks for something else first and that fails,
        // the photos in view are still to be compared.
        collections.comparison.noteChange()
        // It is no change by the user (`searchAgainAfterEarlierChanges`).
        filtering.knownChangeCount += 1
        filtering.request += 1
        if filtering.search == nil {
            startSearch()
        }
    }

    /// Shows what fits the chosen filter now, because the user asked for it: photos in view that
    /// no longer fit go, and others that fit by now come.
    func searchForWhatFits() {
        filtering.showsOnlyWhatFits = true
        filtering.isRetry = false
        filtering.earlierChangeCount = runningChangeCount
        filtering.knownChangeCount = collections.comparison.changeCount
        filtering.search?.cancel()
        filtering.request += 1
        startSearch()
    }

    /// Call it when a change to photos has ended. If the user asked for what fits while it was
    /// still waiting or running, such as with a key and the filter right after it, the answer may
    /// lack it. Then the photos are looked for once more. But not if the user has changed others
    /// since: those stay in view.
    func searchAgainAfterEarlierChanges() {
        guard filtering.earlierChangeCount > 0 else {
            return
        }
        filtering.earlierChangeCount -= 1
        if filtering.earlierChangeCount == 0, runningChangeCount == 0, isFiltering,
           collections.comparison.changeCount > filtering.knownChangeCount {
            searchForWhatFits()
        }
    }

    /// Whether the labels, ratings and keywords of photos can be changed now. Whatever changes them
    /// for the selection asks this first. While another folder opens they can't.
    ///
    /// After a refused change, all wait until `readRefusedItems` has returned. Otherwise the next
    /// one could go to a photo that took the place of the one that the user selected.
    var canChangePhotos: Bool {
        !isLeavingFolder && !isChangeLocked
    }

    /// Whether the buttons that change keywords are enabled. They stay so for a moment while
    /// another folder opens, although `canChangePhotos` refuses what they do.
    var enablesPhotoChanges: Bool {
        !hasLeftFolder && !isChangeLocked
    }

    private var isChangeLocked: Bool { refusedReadCount > 0 }

    /// Every change to labels, ratings or keywords of photos ends with this, inside
    /// `afterEarlierChanges`. No photo comes or goes, but others may fit the filter now, so they
    /// are compared in the background. A change that the filter doesn't ask about needs no search.
    func filterAfterChange(_ change: FilteredChange) async {
        // The window goes back to the filter in view if the search for the chosen one fails.
        guard change.matters(to: filtering.chosen)
                || folderContents.map({ change.matters(to: $0.filter) }) == true else {
            return
        }
        fitMayHaveChanged(byUser: true)
        if change == .keywords {
            await unlessQuitting { await $0.loadFilterKeywords() }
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
    func showRefreshedFolder(_ loaded: ReadPhotos, in previous: OpenFolderContents, isBeforeOrder: Bool) {
        dropItemReads()
        previous.loadedItems.markAllOutdated()
        folderContents = OpenFolderContents(
            opened: loaded.opened, snapshot: previous.snapshot, allItems: loaded.snapshot,
            filter: previous.filter, loadedItems: previous.loadedItems,
            hasPhotosInSubfolders: loaded.hasPhotosInSubfolders ?? previous.hasPhotosInSubfolders
        )
        showReadItems(loaded.items)
        // Each new order cancels only what was started before it. If later refreshes did so too, no
        // search would end while photos are being indexed.
        let isOtherOrder = filtering.sortRevision != sortRevision
        filtering.sortRevision = sortRevision
        if placeChanges.nextCause == .refresh {
            // Another order waits for the search, because the views go to the active photo
            // when they get it.
            folderSnapshotRevision += 1
        }
        if isOtherOrder {
            // The user asked for it, or for the photos of subfolders, and reads all of them anew.
            filtering.isNewOrderMissing = true
            searchForWhatFits()
        } else if !isBeforeOrder {
            // Otherwise the catalog wouldn't find photos that are gone, although they are still
            // in this order.
            filterAgain()
        }
    }

    private func startSearch() {
        // The answer tells what a comparison would.
        collections.comparison.stop()
        if filtering.isNewOrderMissing {
            // Also after a search for it that failed. Otherwise the view would mix both.
            filtering.showsOnlyWhatFits = true
        }
        // A `Task` made on the main actor runs there too, except while it awaits. So nothing
        // else can come between a check for cancellation and the lines after it.
        filtering.search = Task {
            await search()
        }
    }

    private func search() async {
        let request = filtering.request
        let filter = filtering.chosen
        // From before the catalog is read, so that a change meanwhile isn't lost.
        let changeCount = collections.comparison.changeCount
        // Those that come meanwhile are for the next answer.
        let replacements = replacedItems.confirmed
        guard !Task.isCancelled, let environment, let contents = folderContents else {
            return
        }
        do {
            let found = try await environment.filterMediaItems.execute(filter, in: contents.allItems)
            await show(found, of: filter, in: contents.allItems, replacements: replacements, after: changeCount)
        } catch {
            // Without a new answer, the photos and the filter stay as they were.
            if !Task.isCancelled {
                filtering.chosen = folderContents?.filter ?? MediaFilter()
                noteFailure(of: filter, after: changeCount)
                // A change that ends later has nothing to do with it anymore.
                filtering.earlierChangeCount = 0
                if filtering.chosen.isEmpty {
                    // A refresh or another order may wait for the answer, and showing all photos
                    // can't fail.
                    filtering.request += 1
                } else if filtering.showsOnlyWhatFits, !filtering.isNewOrderMissing,
                          filtering.searched?.itemIDs != folderContents?.allItems.itemIDs {
                    // A refresh found something, but its search gave way to this one. The user didn't
                    // ask for the next one, so it isn't repeated if it fails too.
                    filtering.request += 1
                }
            }
        }
        // Whoever canceled it has taken care of the rest.
        guard !Task.isCancelled else {
            return
        }
        filtering.answer = request
        filtering.showsOnlyWhatFits = false
        filtering.isRetry = false
        if filtering.request == request {
            filtering.search = nil
            compareIfNeeded()
        } else {
            startSearch()
        }
    }

    /// The photos stay, and a message says so. If the user asked neither for others nor to try
    /// again, it is said only once, and not after each further label.
    ///
    /// - Parameter count: `PhotoComparison.changeCount` from before the search.
    func noteFailure(of filter: MediaFilter, after count: Int) {
        let isInView = filter == folderContents?.filter
        let isAsked = filtering.showsOnlyWhatFits || !isInView
        // The message about what the user asked for counts more, too.
        if isAsked || filtering.isRetry || !collections.comparison.hasFailed && filtering.failed == nil {
            filtering.failed = filter
            filtering.failureCount += 1
            filtering.failedShowsOnlyWhatFits = isAsked
        }
        // Nor does anybody know how many photos fit among those of an order that is still missing.
        if isInView || filtering.isNewOrderMissing {
            collections.comparison.photosWereCompared(after: count, nil)
        }
    }

    /// The message about a filter goes once the photos in view are those that the user asked for.
    ///
    /// - Parameter changes: How they differ from what fits.
    func forgetFailure(of filter: MediaFilter, after changes: FitChanges) {
        if filtering.failed == filter,
           !filtering.failedShowsOnlyWhatFits || changes.isEmpty && !filtering.isNewOrderMissing {
            filtering.failed = nil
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
        /// but not in view anymore. Only the user does that, with Update or another filter. A
        /// refresh finds new photos, or doesn't find some anymore.
        let returnCause: ReturnCause?
    }

    /// - Parameters:
    ///   - all: What was searched. It can be older than `folderContents` by now.
    ///   - replacements: What stands for photos that `all` no longer has.
    ///   - changeCount: `PhotoComparison.changeCount` from before the search.
    private func show(
        _ fitting: MediaIDSnapshot, of filter: MediaFilter, in all: MediaIDSnapshot,
        replacements: [Int64: MediaItem], after changeCount: Int
    ) async {
        var found = fitting
        var changes = FitChanges(leavingCount: 0, arrivingCount: 0)
        // Without those whose photo came back since.
        let replacements = replacements.filter { replacedItems.confirmed[$0.key] == $0.value }
        if !filtering.showsOnlyWhatFits, let shown = folderContents, shown.filter == filter,
           let searched = filtering.searched {
            (found, changes) = await Self.keeping(
                shown.snapshot, of: searched, addingNew: fitting, in: all,
                replacements: replacements.mapValues(\.id))
        }
        let gone = await findUndecidedPhotosThatAreGone()
        var before: Place
        var new: NewPlace
        var others: [Int64: MediaItem]
        repeat {
            others = withoutOtherPhotos(replacedItems.replacements(alsoFor: gone))
            before = Place(selection: selection, anchors: browserScrollAnchors)
            new = await Self.place(
                before, from: folderContents?.snapshot, to: found, in: all,
                replacements: others.mapValues(\.id))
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
        readItemsElsewhereAgain()
        folderContents = OpenFolderContents(
            opened: contents.opened, snapshot: found, allItems: contents.allItems, filter: filter,
            loadedItems: contents.loadedItems, hasPhotosInSubfolders: contents.hasPhotosInSubfolders
        )
        endMediaItemActionIfPhotoIsGone()
        filtering.highestID = new.highestID
        // Without a filter, all photos are in view, and this would only keep millions of old IDs.
        filtering.searched = filter.isEmpty ? nil : all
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
            if contents.filter == filter, filtering.showsOnlyWhatFits {
                placeChanges.expectPhotos(because: .update)
            }
            folderSnapshotRevision += 1
        } else {
            // The grid doesn't look again, but the filter may hide photos that were just found.
            newPhotos.show(found.itemIDs, highestOfAll: new.highestID)
        }
        replacedItems.viewShows(found.itemIDs)
        filtering.isNewOrderMissing = false
        forgetFailure(of: filter, after: changes)
        showComparison(changes, after: changeCount)
        if selection != new.place.selection {
            selectInstead(others) { selection = new.place.selection }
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

    /// The items that a check reported as replaced and that are gone from the folder, although no
    /// order says so yet. The search doesn't find them, but that can also be because they don't fit
    /// the filter. The reports about those that are still there are forgotten.
    ///
    /// There are hardly ever any reports, and nothing is read then.
    private func findUndecidedPhotosThatAreGone() async -> Set<Int64> {
        let ids = replacedItems.undecidedIDs
        guard !ids.isEmpty, let service = environment?.getMediaItems else {
            return []
        }
        let read = try? await Task.detached(priority: .userInitiated) { try service.execute(ids: ids) }.value
        guard let read, let contents = folderContents else {
            return []
        }
        let there = read.filter(contents.includes).map(\.id)
        replacedItems.areThere(there)
        return Set(ids)
    }

    /// What is in view after a refresh, and how that differs from what fits. Off the main actor,
    /// because it goes through all photos of the view.
    @concurrent
    private nonisolated static func keeping(
        _ shown: MediaIDSnapshot, of searched: MediaIDSnapshot, addingNew found: MediaIDSnapshot,
        in all: MediaIDSnapshot, replacements: [Int64: Int64]
    ) async -> (MediaIDSnapshot, FitChanges) {
        let kept = all.keepingInView(shown, of: searched, addingNew: found, replacements: replacements)
        return (kept, FitChanges(from: kept.itemIDs, to: found.itemIDs))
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
    ///   before it, so the user stays where they were. If the photo has left the folder,
    ///   nothing is selected, as without a filter.
    @concurrent
    private nonisolated static func place(
        _ old: Place, from shown: MediaIDSnapshot?, to found: MediaIDSnapshot, in all: MediaIDSnapshot,
        replacements: [Int64: Int64]
    ) async -> NewPlace {
        var new = old
        var hidesPlace = false
        let shown = shown?.itemIDs ?? []
        if new.selection.goOn(
            from: shown, to: found.itemIDs, in: all, keeping: { found }, replacements: replacements) != nil {
            hidesPlace = true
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
