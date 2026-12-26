import ChidoriDomain

/// Why photos couldn't be rated.
enum RatingActionError: Error, Equatable, Sendable {
    case nothingSelected
    case itemMoved
    case itemsMoved
    case tooManyItems(Int)
    case selectionChanged

    var userMessage: String { "" }
}

/// A rating for many photos that waits for the user's answer.
struct RatingToConfirm {
    let rating: Rating
    let title = ""
    let button = ""
    let message = ""
}

/// Nothing rates photos yet.
extension AppModel {
    func rateSelectedPhotos(_ rating: Rating, goesOn: Bool = false) {}
    func confirmRating(_ confirmed: RatingToConfirm) {}
}
