import SwiftUI
import ChidoriDomain

/// Giving all selected photos the keywords of the active one.
extension AppModel {
    /// Why that is off, or nil if it isn't. It can still find nothing to give, because the window can
    /// be behind the catalog.
    func whyKeywordsOfActivePhotoAreOff(_ photos: PhotosInMenu?) -> String? {
        if let reason = whyLabelingIsOff {
            return reason
        }
        guard selection.count > 1 else {
            return KeywordText.onlyActiveSelected
        }
        if selectedItem?.hasKeywords == false {
            return KeywordText.activeHasNone
        }
        return photos.flatMap(countOfOthers) == 0 ? KeywordText.cantGetKeywords : nil
    }

    /// How many photos besides the active one can get keywords, or nil if that isn't known. The title
    /// must never have a wrong number.
    fileprivate func countOfOthers(in photos: PhotosInMenu) -> Int? {
        guard let count = photos.keywordCount, let active = selectedItem else {
            return nil
        }
        return active.canGetKeywords ? count - 1 : count
    }

    /// Adds the keywords of the active photo to the other selected ones that lack them.
    ///
    /// - Parameter photos: What the menu was about. If others are selected by now, or another one is
    ///   active, the title meant something else, so nothing changes.
    func addKeywordsOfActivePhoto(to photos: PhotosMeant) {
        guard photos.selection == selection else {
            setKeywordError(.itemsMoved)
            return
        }
        guard let chosen = takePhotosToKeyword(photos, orRefuse: { setKeywordError($0) }) else {
            return
        }
        guard chosen.count > 1, let activeID = selection.activeID else {
            setKeywordError(.onlyActiveSelected)
            return
        }
        let asked = lastChange.startAdding()
        // The change before can be the one that gives the active photo its keywords.
        afterEarlierChanges { model in
            defer { asked.end() }
            guard let keywords = model.environment?.photoKeywords else {
                return
            }
            let revision = model.keywordRevision
            let read: (tree: KeywordTree, counts: KeywordCounts)
            do {
                read = try await Task.detached(priority: .userInitiated) {
                    (tree: try keywords.all(), counts: try keywords.counts(ofSelection: [activeID]))
                }.value
            } catch {
                await model.noteDamage(in: error)
                model.noteThatNothingChanged()
                model.setKeywordError(KeywordActionError(catalogProblem: error))
                return
            }
            model.keepKeywordTree(read.tree, from: revision)
            // In a fixed order, for a message that names them.
            let ids = read.counts.onAll.keys.sorted()
            guard !ids.isEmpty else {
                model.noteThatNothingChanged()
                model.setKeywordError(.activeHasNoKeywords)
                return
            }
            // The active photo is among them although it gets nothing. If another photo took
            // its place, its item still stands for the one that the user saw (decision 0017, section 8).
            let choices = ids.map(KeywordChoice.existing)
            asked.set(choices, in: read.tree)
            await model.confirmOrChange(.add(choices), of: chosen, asked: asked, keepsNumbers: true)
        }
    }
}

/// The item for it, the same in the context menu of a photo and in the menu bar.
struct KeywordsOfActivePhotoItem: View {
    let model: AppModel
    /// Nil in the menu bar while that is closed.
    let photos: PhotosInMenu?

    var body: some View {
        let reason = model.whyKeywordsOfActivePhotoAreOff(photos)
        let count = reason == nil ? photos.flatMap(model.countOfOthers) : nil
        Button(KeywordText.ofActivePhotoTitle(others: count)) {
            model.addKeywordsOfActivePhoto(to: photos?.meant ?? model.photosOfMenuItem)
        }
        .off(because: reason)
    }
}
