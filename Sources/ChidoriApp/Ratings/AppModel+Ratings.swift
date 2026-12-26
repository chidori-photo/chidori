import AppKit
import ChidoriDomain
import ChidoriServices

/// Why photos couldn't be rated.
enum RatingActionError: Error, Equatable, Sendable {
    case nothingSelected
    case itemMoved
    /// The same for one or more of several photos.
    case itemsMoved
    /// So many are selected.
    case tooManyItems(Int)
    /// chidori asks before rating so many photos, but others are selected by now.
    case selectionChanged
    /// With a filter, one change locks the next (`canChangePhotos`).
    case stillChanging
    case failed

    var userMessage: String {
        switch self {
        case .nothingSelected:
            KeywordText.selectFirst
        case .itemMoved:
            "That photo or video has moved or changed, so its rating stays as it was. Check it and try again."
        case .itemsMoved:
            "Some of the photos and videos have moved or changed, so no rating changed. Check the selection and try again."
        case .tooManyItems(let count):
            "\(count.formatted()) photos and videos are selected, but chidori rates at most \(AppModel.labelLimit.formatted()) at once. No rating changed. Select fewer."
        case .selectionChanged:
            "The selection changed before you confirmed, so no rating changed. Check it and try again."
        case .stillChanging:
            "An earlier change to the photos wasn't finished yet, so no rating changed. Try again."
        case .failed:
            "Couldn't change the rating. Try again."
        }
    }
}

/// A rating for many photos that waits for the user's answer.
struct RatingToConfirm {
    let rating: Rating
    let photos: PhotosToKeyword
    /// Whether the next photo follows.
    let goesOn: Bool
    /// How many of them can't get a rating, as far as the window knows.
    let otherCount: Int

    var title: String {
        switch rating {
        case .unrated: "Remove the ratings of \(KeywordText.photos(photos.count, others: otherCount))?"
        case .rejected: "Reject \(KeywordText.photos(photos.count - otherCount))?"
        case .stars: "Give \(RatingText.name(for: rating)) to \(KeywordText.photos(photos.count - otherCount))?"
        }
    }

    var button: String {
        switch rating {
        case .unrated: "Remove Ratings"
        case .rejected: "Reject"
        case .stars: "Set Rating"
        }
    }

    var message: String {
        let effect = switch rating {
        case .unrated: "Rejected ones aren't rejected anymore either."
        case .rejected: "This replaces the ratings they have now. chidori deletes no files."
        case .stars: "This replaces the ratings they have now."
        }
        return otherCount == 0 || rating == .unrated
            ? effect : "\(effect) \(KeywordText.leftOut(otherCount, isDone: false))."
    }
}

/// Rating and rejecting photos (decision 0025). It works like a change of keywords: a rating goes
/// only to photos that are still as the user saw or selected them (`PhotosToKeyword`).
extension AppModel {
    /// What a key for ratings does to the photos that are selected now.
    func rate(with key: RatingKey) {
        // Holding it down with Shift would rate one photo after the other.
        if !NSApplication.shared.isKeyHeldDown {
            rateSelectedPhotos(key.rating, goesOn: key.goesOn)
        }
    }

    /// Rates the selection, but in Loupe view only the photo shown. Asks first if that reaches many
    /// photos, as for a label.
    ///
    /// - Parameter goesOn: Whether the next photo is selected then, without waiting until the rating
    ///   is saved.
    func rateSelectedPhotos(_ rating: Rating, goesOn: Bool = false) {
        guard canRateOrSayWhy() else {
            return
        }
        let count = itemsForKeywords.count
        guard count > 0 else {
            setRatingError(.nothingSelected)
            return
        }
        guard count <= Self.labelLimit else {
            setRatingError(.tooManyItems(count))
            return
        }
        let photos = photosToKeyword
        guard !asksBeforeChanging(photos.count, hasUnseen: photos.hasUnseen) else {
            afterEarlierChanges { await $0.askAboutRating(rating, of: photos, goesOn: goesOn) }
            return
        }
        afterEarlierChanges { await $0.rate(photos, rating) }
        if goesOn {
            OtherPhotoMenuItems.step(forward: true, in: self)
        }
    }

    /// What choosing a rating in a context menu or the open menu bar does. As for a label, nothing
    /// changes if other photos are selected by now than the title named.
    ///
    /// - Parameter photos: Nil if the menu bar named none.
    func chooseRating(_ rating: Rating, for photos: PhotosInMenu?, goesOn: Bool = false) {
        guard let photos else {
            rateSelectedPhotos(rating, goesOn: goesOn)
            return
        }
        guard photos.areSelected else {
            if canRateOrSayWhy(), let item = photos.clicked {
                let clicked = PhotosToKeyword(clicked: item)
                afterEarlierChanges { await $0.rate(clicked, rating) }
            }
            return
        }
        guard photos.selection.itemIDs == itemsForKeywords else {
            setRatingError(photos.count == 1 ? .itemMoved : .itemsMoved)
            return
        }
        rateSelectedPhotos(rating, goesOn: goesOn)
    }

    /// Rates the photos that the question was about, if they are still the selected ones. Loupe
    /// view may be open by now, as for a label.
    func confirmRating(_ confirmed: RatingToConfirm) {
        guard confirmed.photos.itemIDs == selection.itemIDs else {
            setRatingError(.selectionChanged)
            return
        }
        guard canRateOrSayWhy() else {
            return
        }
        afterEarlierChanges { await $0.rate(confirmed.photos, confirmed.rating) }
        if confirmed.goesOn {
            stepToPhoto(forward: true)
        }
    }

    private func canRateOrSayWhy() -> Bool {
        guard canChangePhotos else {
            // While another folder opens, the photos are about to go.
            if !isLeavingFolder {
                setRatingError(.stillChanging)
            }
            return false
        }
        // About something the user did before.
        ratingError = nil
        return true
    }

    private func askAboutRating(_ rating: Rating, of photos: PhotosToKeyword, goesOn: Bool) async {
        // Pressing ⌘Z right after this meant it, and not the change before.
        noteThatNothingChanged()
        let otherCount = await photos.countOfThoseWithoutKeywords()
        guard photos.itemIDs == selection.itemIDs else {
            setRatingError(.selectionChanged)
            return
        }
        guard otherCount < photos.count || rating == .unrated else {
            // Nothing to ask. This says why nothing changes.
            await rate(photos, rating)
            return
        }
        // The question that is open already stays, because its button does what its title says.
        if ratingToConfirm == nil {
            ratingToConfirm = RatingToConfirm(
                rating: rating, photos: photos, goesOn: goesOn, otherCount: otherCount)
        }
    }

    /// Rates these photos, or none of them if one isn't as the user saw it. Only for use inside
    /// `afterEarlierChanges`.
    private func rate(_ photos: PhotosToKeyword, _ rating: Rating) async {
        guard let environment else {
            return
        }
        let items = await photos.items()
        do {
            let (rated, change) = try await changePhotos(using: environment) {
                // In here, so that it counts as a change that failed.
                guard items.count == photos.count else {
                    throw CatalogError.mediaItemNotFound(0)
                }
                return try $0.setRatings(items, rating: rating)
            }
            for item in rated {
                ratingsSetDuringLoad[item.id] = item.rating
            }
            // A read that is still running has the old rating. It doesn't replace what is shown here.
            showReadItems(rated.filter { isLoadedOrLoading($0.id) })
            await filterAfterChange(.ratings)
            // Only now, so that it is said together with what the filter selects.
            report(RatingText.changed(rating, change, of: photos.count), change)
        } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
            await unlessQuitting { await $0.readRefusedItems(photos, known: items, using: environment) }
            setRatingError(photos.count == 1 ? .itemMoved : .itemsMoved)
        } catch {
            setRatingError(.failed)
        }
    }

    /// The photos show their rating, but not that nothing changed or that files were left out.
    private func report(_ text: String, _ change: RatingChange) {
        let hasLeftOut = change.leftOutCount > 0
        guard !change.photos.isEmpty else {
            reportEmptyChange(text, hasLeftOut: hasLeftOut)
            return
        }
        if hasLeftOut {
            undoReport = UndoReport(text: "\(text).", isShown: true, kind: .problem)
        }
        say(hasLeftOut ? MessageKind.problem.spoken(text) : text)
    }

    private func setRatingError(_ error: RatingActionError) {
        ratingError = error
        undoReport = nil
        keywordNotice = nil
        say(MessageKind.problem.spoken(error.userMessage))
    }
}
