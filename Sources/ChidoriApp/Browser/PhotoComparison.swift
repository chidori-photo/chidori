import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// When the next comparison may begin. Its rules take up to two seconds with millions of
/// photos, so quick labeling mustn't start one each time.
struct ComparisonPace {
    /// So long nothing may change before one begins.
    static let quiet = Duration.seconds(1)
    /// How many times as long as a comparison took the pause after it is. The same as for a
    /// sorted order while photos are being indexed (`OrderingSessions`).
    private static let pauseFactor = 10

    private var last: (duration: Duration, end: ContinuousClock.Instant)?

    mutating func note(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) {
        last = (start.duration(to: end), end)
    }

    /// How long to wait from now on.
    func pause(at now: ContinuousClock.Instant) -> Duration {
        guard let last else {
            return Self.quiet
        }
        return max(Self.quiet, last.duration * Self.pauseFactor - last.end.duration(to: now))
    }
}

/// What is known about the photos of the open smart collection or filtered folder.
enum PhotoFit: Equatable {
    /// They are what the rules or the filter find, and nothing has changed since that was found out.
    case allFit
    /// They were others when they were compared last. The numbers stay until there are newer
    /// ones, so that Update doesn't go off and on with each label.
    case differs(FitChanges)
    /// Something may have changed, and they haven't been compared since.
    case notCompared
    /// Comparing them failed.
    case unknown
}

/// Whether the photos of the open smart collection are still those that its rules find, or those of
/// a filtered folder still what the filter finds. It is worked out in the background, and moves no
/// photo.
@MainActor
@Observable
final class PhotoComparison {
    var fit: PhotoFit {
        if let changes {
            return .differs(changes)
        }
        if isNeeded {
            return .notCompared
        }
        return hasFailed ? .unknown : .allFit
    }
    /// What Update would change, by the last comparison that succeeded, or nil if there is
    /// nothing or nobody knows.
    private(set) var changes: FitChanges?
    /// Whether the last comparison failed.
    private(set) var hasFailed = false
    /// Whether Update is working.
    fileprivate(set) var isUpdating = false
    /// Whether other rules were saved during an update, which may have read the old ones.
    @ObservationIgnored fileprivate var hasNewRules = false

    /// Whether nothing may have changed since the photos in view were compared or read. Tests wait
    /// for it.
    var isUpToDate: Bool { !isNeeded && task == nil }

    /// Counts everything after which the rules or the filter may find other photos. Whoever reads
    /// photos or compares them remembers the number from before that. So a change meanwhile is
    /// never lost, and nothing has to be put back if the reading fails or is canceled.
    private(set) var changeCount = 0
    /// How many of them the photos in view or their comparison take into account.
    private var consideredChangeCount = 0
    fileprivate var isNeeded: Bool { changeCount > consideredChangeCount }
    /// Waits, or compares. Nil while there is nothing to do.
    @ObservationIgnored fileprivate var task: Task<Void, Never>?
    @ObservationIgnored fileprivate var isComparing = false
    @ObservationIgnored fileprivate var pace = ComparisonPace()
    /// What was said about the last one that failed, so that the same isn't said after each label.
    @ObservationIgnored fileprivate var toldError: CollectionActionError?
    /// Waits before a comparison. A variable, so that a test doesn't have to.
    @ObservationIgnored var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    func noteChange() { changeCount += 1 }

    /// Stops what is going on, because other photos are about to be read. If something may have
    /// changed, that is still known.
    func stop() {
        task?.cancel()
        task = nil
        isComparing = false
    }

    /// Other photos are shown now, or the same ones after an update.
    ///
    /// - Parameter count: `changeCount` from before they were read.
    func photosWereRead(after count: Int) {
        consideredChangeCount = count
        forgetChanges()
    }

    /// Photos are shown that were read some time ago. So it isn't known which changes they take
    /// into account, and they are compared after any.
    func forgetChanges() {
        changes = nil
        hasFailed = false
        toldError = nil
    }

    /// - Parameter found: Nil if that failed. Numbers from before stay then.
    func photosWereCompared(after count: Int, _ found: FitChanges?) {
        consideredChangeCount = count
        hasFailed = found == nil
        if let found {
            changes = found.isEmpty ? nil : found
            toldError = nil
        }
    }
}

/// Update for an open smart collection (decision 0023, section 8) and for a filtered folder
/// (decision 0021, section 9).
extension AppModel {
    private var comparison: PhotoComparison { collections.comparison }

    /// Whether Update would change something. Not while another filter is on its way, which shows
    /// what fits anyway.
    var canUpdatePhotos: Bool {
        guard let contents = openContents, comparison.changes != nil, !comparison.isUpdating else {
            return false
        }
        return contents.source.collectionID != nil
            || !contents.filter.isEmpty && contents.filter == filtering.chosen
    }

    /// Shows what the rules of the open smart collection, or the filter, find now: photos that no
    /// longer fit leave, and new ones come. What was in view stays where it is.
    func updatePhotos() async {
        guard canUpdatePhotos else {
            return
        }
        if openContents?.source.collectionID != nil {
            await showWhatFitsNow()
        } else {
            await showWhatFitsTheFilter()
        }
    }

    func showWhatFitsTheFilter() async {
        guard let contents = openContents else {
            return
        }
        comparison.isUpdating = true
        defer {
            comparison.isUpdating = false
            compareIfNeeded()
        }
        filtering.failed = nil
        searchForWhatFits()
        await waitForAnswer(to: filtering.request)
        // Another folder or filter says itself what it shows, and a failure has a message.
        if let new = openContents, new.source == contents.source, new.filter == contents.filter,
           filtering.failed == nil {
            say(FitText.updated(count: new.snapshot.count))
        }
    }

    /// The same without a question whether something is different, after the user saved other rules
    /// for the open one, or after an error.
    func showNewRules() async {
        guard !comparison.isUpdating else {
            comparison.hasNewRules = true
            return
        }
        await showWhatFitsNow()
    }

    private func showWhatFitsNow() async {
        await showWhatFitsOnce()
        if comparison.hasNewRules {
            comparison.hasNewRules = false
            await showWhatFitsNow()
        }
    }

    private func showWhatFitsOnce() async {
        guard let environment, let contents = openContents, case .collection(let id) = contents.source else {
            return
        }
        collections.error = nil
        comparison.toldError = nil
        comparison.stop()
        let (changeCount, moment) = (comparison.changeCount, replacedItems.now)
        comparison.isUpdating = true
        defer {
            comparison.isUpdating = false
            compareIfNeeded()
        }
        do {
            let update = try await environment.shuffle.sessions.refresh(.update, of: contents.allItems.population)
            let newSelection = await selection(after: update, of: contents.allItems)
            // Something else may be open or opening by now.
            guard pendingOrder == nil, openContents?.source == contents.source else {
                return
            }
            if let update {
                let hadSelection = !selection.isEmpty
                noteOrder(update, readAfter: moment)
                showNewestOrder(isUpdate: true)
                if hadSelection, selection.isEmpty {
                    changeSelection(byUser: false) { selection, _ in selection = newSelection }
                    if newSelection.isEmpty {
                        // As if nothing were left at all: there is no photo to go on with.
                        loupe = nil
                    }
                }
                collections.unopenable.remove(id)
                // Also if the order is still the same, and so wasn't shown anew.
                comparison.photosWereRead(after: changeCount)
            } else {
                // Its session was closed for an order that couldn't be shown after all.
                guard await showOrder(of: contents.source, orderChoice) else {
                    return
                }
            }
            say(FitText.updated(count: folderContents?.allItems.count ?? 0))
        } catch {
            if openContents?.source == contents.source {
                showUpdateError(error, ofCollection: id, otherwise: CollectionActionError.couldNotUpdate)
            }
        }
    }

    /// What is selected once this update is shown: the same as after a filter has hidden what is
    /// gone. `shown` are the photos in view.
    ///
    /// No other item takes the place of a photo here, although a check may just have said that one
    /// does: nothing tells whether a photo is gone or only doesn't fit anymore.
    private func selection(after update: OrderingUpdate?, of shown: MediaIDSnapshot) async -> MediaSelection {
        while true {
            let before = selection
            guard let found = update?.session.snapshot, !before.isEmpty else {
                return before
            }
            let new = await Self.selection(before, from: shown, to: found)
            filtering.whilePlacing?()
            // The user may have selected something else meanwhile.
            if selection == before {
                return new
            }
        }
    }

    /// Off the main actor, because it goes through all photos of the view.
    @concurrent
    private nonisolated static func selection(
        _ old: MediaSelection, from shown: MediaIDSnapshot, to found: MediaIDSnapshot
    ) async -> MediaSelection {
        var new = old
        new.goOn(
            from: shown.itemIDs, to: found.itemIDs, in: shown, keeping: { shown.keeping(Set(found.itemIDs)) })
        return new
    }

    /// Call it when the photos that a smart collection finds may be others: after a change of
    /// labels, keywords or rules, and when indexing or a check found something. A filtered folder
    /// is searched after a refresh anyway, and `filterAfterChange` knows which changes matter to it.
    func collectionMayHaveChanged(byUser: Bool) {
        collections.editor?.matches.catalogChanged()
        if !byUser {
            // What the user changed is known in detail (`changePhotos`, `saveEditedCollection`).
            collections.counts.photosChanged()
        }
        if openSource?.collectionID != nil {
            fitMayHaveChanged(byUser: byUser)
        }
    }

    /// The same for what is open. Not for a folder without a filter, where all photos fit.
    ///
    /// - Parameter byUser: Waits until the user has changed nothing for a moment. Indexing goes on
    ///   for hours and would never leave such a moment.
    func fitMayHaveChanged(byUser: Bool) {
        comparison.noteChange()
        if comparison.task == nil || byUser && !comparison.isComparing {
            compareIfNeeded()
        }
    }

    /// After an error.
    func compareCollectionAgain() {
        collections.error = nil
        comparison.toldError = nil
        collectionMayHaveChanged(byUser: true)
    }

    /// Compares after a pause, unless nothing has changed, or an order or the answer to a filter
    /// is on its way. Without the window nobody sees the numbers, and indexing can go on for hours.
    func compareIfNeeded() {
        guard comparison.isNeeded, !comparison.isComparing, pendingOrder == nil, filtering.search == nil,
              !comparison.isUpdating, !isWindowClosed else {
            return
        }
        comparison.task?.cancel()
        let (wait, pause) = (comparison.wait, comparison.pace.pause(at: .now))
        comparison.task = Task { [weak self] in
            try? await wait(pause)
            if !Task.isCancelled {
                await self?.compareNow()
            }
        }
    }

    private func compareNow() async {
        guard let environment, let smartCollections = environment.smartCollections, let contents = folderContents,
              contents.source.collectionID != nil || !contents.filter.isEmpty else {
            // A folder without a filter is shown, which needs no comparison.
            comparison.task = nil
            comparison.photosWereRead(after: comparison.changeCount)
            return
        }
        let changeCount = comparison.changeCount
        comparison.isComparing = true
        let start = ContinuousClock.now
        let result: Result<FitChanges, any Error>
        do {
            let changes = if let id = contents.source.collectionID {
                try await smartCollections.changes(in: id, since: contents.allItems.itemIDs)
            } else {
                try await environment.filterMediaItems.changes(
                    contents.filter, in: contents.allItems, since: contents.snapshot)
            }
            result = .success(changes)
        } catch {
            result = .failure(error)
        }
        // Whoever canceled it reads other photos, and has taken care of the rest.
        guard !Task.isCancelled else {
            return
        }
        comparison.task = nil
        comparison.isComparing = false
        comparison.pace.note(from: start, to: .now)
        // Another view can have opened without canceling this.
        guard let current = folderContents, current.source == contents.source, current.filter == contents.filter else {
            compareIfNeeded()
            return
        }
        switch result {
        case .success(let changes):
            showComparison(changes, after: changeCount)
            if let id = contents.source.collectionID {
                collections.unopenable.remove(id)
            } else {
                forgetFailure(of: contents.filter, after: changes)
            }
        case .failure(let error):
            if let id = contents.source.collectionID {
                comparison.photosWereCompared(after: changeCount, nil)
                showUpdateError(error, ofCollection: id, otherwise: CollectionActionError.couldNotCompare)
            } else {
                noteFailure(of: contents.filter, after: changeCount)
            }
        }
        compareIfNeeded()
    }

    /// VoiceOver says it once, and not again after each further label, but always after Try Again.
    func showComparison(_ changes: FitChanges, after changeCount: Int) {
        let isNews = filtering.isRetry || comparison.changes == nil && !changes.isEmpty
        comparison.photosWereCompared(after: changeCount, changes)
        if isNews, !isWindowClosed {
            say(FitText.state(changes.isEmpty ? .allFit : .differs(changes)))
        }
    }

    /// The photos stay as they are, and a message says why, but only once for the same reason.
    private func showUpdateError(
        _ error: any Error, ofCollection id: Int64, otherwise: (String) -> CollectionActionError
    ) {
        let name = collections.name(of: id)
        let problem = CollectionProblem(error, of: id)
        let told = problem.map { CollectionActionError.notUpdated(name: name, $0) } ?? otherwise(name)
        guard told != comparison.toldError else {
            return
        }
        comparison.toldError = told
        if problem != nil {
            collections.unopenable.insert(id)
        }
        showCollectionError(told)
    }
}
