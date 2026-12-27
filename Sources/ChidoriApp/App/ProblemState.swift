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
    /// What was dismissed for a folder. The next failure has another time, also if its reason
    /// is the same.
    private struct Dismissal: Codable, Equatable {
        let message: FolderMessage
        /// When the folder couldn't be read, in milliseconds since the Unix epoch. Nil if that
        /// was before chidori opened, or if the message was about something else.
        let failedAt: Int64?
    }

    /// What is saved. The IDs of the folders mean others in another catalog.
    private struct Saved: Codable {
        let catalog: UInt64?
        let dismissed: [Int64: Dismissal]
    }

    /// The popover with the details, or nil when it is closed. The toolbar and the
    /// Library menu open it with `showDetails`.
    var detailsRequest: DetailsRequest?
    /// By folder. A folder has one message at a time.
    private var dismissed: [Int64: Dismissal] = [:]
    /// The catalog that `dismissed` is about (`AppEnvironment.catalogFileID`).
    @ObservationIgnored private var catalog: UInt64?
    /// When indexing last failed to read a folder, since chidori opened.
    private var failureTimes: [Int64: Int64] = [:]
    @ObservationIgnored private let defaults: UserDefaults?
    private static let key = "dismissedFolderMessages"

    /// - Parameter defaults: Where dismissals outlast chidori, or nil to keep them in memory.
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
    }

    /// Takes over what the user dismissed in this catalog, before the library is shown. After a
    /// new start or a restored backup, that is nothing.
    func open(catalog: UInt64?) {
        self.catalog = catalog
        let saved = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        dismissed = saved.flatMap { $0.catalog == catalog ? $0.dismissed : nil } ?? [:]
    }

    /// Opens the details. If they are open, they stay so.
    ///
    /// The popover belongs to a button in the toolbar. While that isn't there,
    /// macOS can't open it and doesn't say so. The next request is a
    /// new one, so SwiftUI sees a change and tries again.
    func showDetails() {
        detailsRequest = DetailsRequest(id: (detailsRequest?.id ?? 0) + 1)
    }

    func isDismissed(_ message: FolderMessage, of folderID: Int64) -> Bool {
        dismissed[folderID].map { $0.message == message && isSameFailure($0, of: folderID) } ?? false
    }

    func dismiss(_ message: FolderMessage, of folderID: Int64) {
        dismissed[folderID] = Dismissal(message: message, failedAt: failureTimes[folderID])
        save()
    }

    /// One time that a folder couldn't be read.
    struct Failure: Hashable {
        let folderID: Int64
        let reason: FolderFailure?
        let at: Int64?
    }

    /// Tells a new failure from an earlier one, also of the same folder. VoiceOver says each once.
    func failures(of folders: [Folder]) -> Set<Failure> {
        Set(folders.map { Failure(folderID: $0.id, reason: $0.failure, at: failureTimes[$0.id]) })
    }

    /// Takes over what a library load read, and forgets each dismissal whose message is over. So
    /// it comes back when the same happens again.
    /// - Parameters:
    ///   - failureTimes: When indexing last failed to read a folder, since chidori opened.
    ///   - message: What there is to say about a folder now, or nil for nothing. Without this
    ///     function, only the times are known.
    func update(failureTimes: [Int64: Int64], message: ((_ folderID: Int64) -> FolderMessage?)?) {
        // Assigning the same again would still update the views.
        if self.failureTimes != failureTimes {
            self.failureTimes = failureTimes
        }
        let current = dismissed.filter { folderID, dismissal in
            isSameFailure(dismissal, of: folderID) && message.map { $0(folderID) == dismissal.message } ?? true
        }
        if current.count != dismissed.count {
            dismissed = current
            save()
        }
    }

    /// Without a time, chidori hasn't tried the folder again since it opened.
    private func isSameFailure(_ dismissal: Dismissal, of folderID: Int64) -> Bool {
        failureTimes[folderID].map { $0 == dismissal.failedAt } ?? true
    }

    private func save() {
        defaults?.set(try? JSONEncoder().encode(Saved(catalog: catalog, dismissed: dismissed)), forKey: Self.key)
    }
}
