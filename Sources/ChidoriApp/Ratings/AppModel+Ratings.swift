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
    /// After a refused change, the photos are read again first (`canChangePhotos`).
    case stillChanging
    /// The Mac's disk has no room for the change.
    case macFull
    case catalogDamaged
    case failed

    /// As for a label (`LabelActionError`).
    var isFailure: Bool {
        switch self {
        case .nothingSelected, .tooManyItems, .stillChanging: false
        case .itemMoved, .itemsMoved, .selectionChanged, .macFull, .catalogDamaged, .failed: true
        }
    }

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
        case .macFull:
            "There isn't enough space on this Mac, so no rating changed. Free some space, then try again."
        case .catalogDamaged:
            "The catalog is damaged, so no rating changed."
        case .failed:
            "Couldn't change the rating. Try again."
        }
    }
}

/// A rating for many photos that waits for the user's answer.
struct RatingToConfirm {
    let rating: Rating
    let photos: PhotosToChange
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

/// Rating and rejecting photos (decision 0025). A rating goes only to photos that
/// are still as the user saw or selected them, by the same rule as a label (`photosToChange`).
extension AppModel {
    /// Rates these photos. Asks first if they are many, as for a label.
    ///
    /// - Parameter goesOn: Whether the next photo is selected then, without waiting until the rating
    ///   is saved.
    func chooseRating(_ rating: Rating, for photos: PhotosMeant, goesOn: Bool = false) {
        guard canRateOrSayWhy() else {
            return
        }
        guard photos.count > 0 else {
            setRatingError(.nothingSelected)
            return
        }
        guard photos.count <= labelLimit else {
            setRatingError(.tooManyItems(photos.count))
            return
        }
        guard let photos = photosToChange(photos) else {
            setRatingError(photos.count == 1 ? .itemMoved : .itemsMoved)
            return
        }
        guard !asksBeforeChanging(photos.count, hasUnseen: photos.hasUnseen) else {
            afterEarlierChanges { await $0.askAboutRating(rating, of: photos, goesOn: goesOn) }
            return
        }
        lastChange.note(rating)
        afterEarlierChanges { await $0.rate(photos, rating) }
        if goesOn {
            OtherPhotoMenuItems.step(forward: true, leavingSelection: true, in: self)
        }
    }

    /// Rates the photos that the question was about, if they are still the selected ones.
    func confirmRating(_ confirmed: RatingToConfirm) {
        guard confirmed.photos.itemIDs == selection.itemIDs else {
            setRatingError(.selectionChanged)
            return
        }
        guard canRateOrSayWhy() else {
            return
        }
        lastChange.note(confirmed.rating)
        afterEarlierChanges { await $0.rate(confirmed.photos, confirmed.rating) }
        if confirmed.goesOn {
            stepToPhoto(forward: true, leavingSelection: true)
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

    private func askAboutRating(_ rating: Rating, of photos: PhotosToChange, goesOn: Bool) async {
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
    private func rate(_ photos: PhotosToChange, _ rating: Rating) async {
        guard let environment else {
            return
        }
        let details = await photos.details()
        let generation = itemLoadGeneration
        do {
            let (rated, change) = try await changePhotos(using: environment) {
                // In here, so that it counts as a change that failed.
                try $0.setRatings(details.all(), rating: rating)
            }
            for item in rated {
                ratingsSetDuringLoad[item.id] = item.rating
            }
            await showChanged(rated, since: generation, using: environment)
            await filterAfterChange(.ratings)
            report(RatingText.changed(rating, change, of: photos.count), change)
        } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
            let read = await readAgain(photos, details, using: environment)
            setRatingError(
                photos.count == 1 ? .itemMoved : .itemsMoved,
                refused: read.map { RefusedChange(change: .rating(rating), photos: $0) })
        } catch CatalogError.macFull {
            setRatingError(.macFull)
        } catch CatalogError.damaged {
            setRatingError(.catalogDamaged)
        } catch {
            setRatingError(.failed)
        }
    }

    /// The photos show their rating, but not that nothing changed or that files were left out.
    private func report(_ text: String, _ change: RatingChange) {
        let hasLeftOut = change.leftOutCount > 0
        guard !change.photos.isEmpty else {
            reportEmptyChange(text, problem: hasLeftOut ? .ratings : nil)
            return
        }
        if hasLeftOut {
            undoReport = UndoReport(text: "\(text).", isShown: true, kind: .problem)
            sayProblem(text, about: .ratings)
        } else {
            say(text)
        }
    }

    /// - Parameter refused: As for a label (`setLabelError`).
    private func setRatingError(_ error: RatingActionError, refused: RefusedChange? = nil) {
        refusedChanges.set(refused, for: \.rating)
        ratingError = error
        undoReport = nil
        keywordNotice = nil
        sayProblem(ratingErrorText ?? error.userMessage, about: .ratings)
    }
}
