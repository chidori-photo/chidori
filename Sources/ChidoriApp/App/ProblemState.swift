import Foundation
import Observation
import ChidoriDomain

/// One time that the details are asked for. SwiftUI opens a popover for each new
/// `Identifiable` value.
struct DetailsRequest: Identifiable, Equatable {
    let id: Int
}

/// Where the user reads about problems: whether the details are open, and which messages about
/// folders the user dismissed.
///
/// The problems themselves are in the catalog. A dismissal is remembered by what a message was
/// about, never by its text, which changes while indexing runs.
@MainActor
@Observable
final class ProblemState {
    /// The popover with the details, or nil when it is closed. The toolbar and the
    /// Library menu open it with `showDetails`.
    var detailsRequest: DetailsRequest?
    init(defaults: UserDefaults? = nil) {}
    func open(catalog: UInt64?) {}

    /// Opens the details. If they are open, they stay so.
    ///
    /// The popover belongs to a button in the toolbar. While that isn't there, as in
    /// full screen, macOS can't open it and doesn't say so. The next request is a
    /// new one, so SwiftUI sees a change and tries again.
    func showDetails() {
        detailsRequest = DetailsRequest(id: (detailsRequest?.id ?? 0) + 1)
    }

    // Nothing is remembered yet.
    func isDismissed(_ message: FolderMessage, of folderID: Int64) -> Bool { false }
    func dismiss(_ message: FolderMessage, of folderID: Int64) {}
    func update(failureTimes: [Int64: Int64], message: ((_ folderID: Int64) -> FolderMessage?)?) {}
}
