import Observation
import ChidoriDomain
import ChidoriServices

/// The folder names that changed outside chidori and the smart collections that find fewer photos because of
/// them, until the user dismisses that. Only the names and the numbers are kept, and only in memory.
@MainActor
@Observable
final class RenamedCollections {
    /// The renames that `losses` is about, each from the first name to the latest. The two only change together,
    /// so that the message never has the names of one count and the numbers of another.
    private(set) var counted: [FolderPathChange] = []
    private(set) var losses = CollectionLosses()
    /// All renames since the user last dismissed the message, also those that aren't counted yet.
    @ObservationIgnored private var renames: [FolderRenames] = []
    /// Those of them that `losses` was counted from.
    @ObservationIgnored private var countedRenames: [FolderRenames] = []
    @ObservationIgnored private var find: FindLosingCollections?
    /// The newest count, which tests wait for.
    @ObservationIgnored private(set) var counting: Task<Void, Never>?

    /// Counts again with these renames too, without making whoever found them wait. A failure leaves the
    /// message as it is: the folders have their new names anyway.
    ///
    /// - Parameters:
    ///   - newestCollectionID: The highest ID of a smart collection now. Those that the user makes from here on
    ///     have lost nothing to these names.
    ///   - found: Called when `losses` is new.
    func add(
        _ new: [FolderPathChange], newestCollectionID: Int64, using find: FindLosingCollections,
        found: @escaping @MainActor (CollectionLosses) -> Void
    ) {
        renames = renames.adding(new, newestCollectionID: newestCollectionID)
        self.find = find
        count(found: found)
    }

    /// After the user changed smart collections, whose rules may find those photos again.
    func countAgain() { count { _ in } }

    /// Renames that the message didn't tell yet stay, from the names that it told.
    func dismiss() {
        renames = renames.removing(countedRenames)
        (counted, countedRenames, losses) = ([], [], CollectionLosses())
        countAgain()
    }

    /// - Parameter found: Called after a count that no newer one replaced.
    private func count(found: @escaping @MainActor (CollectionLosses) -> Void) {
        counting?.cancel()
        guard let find, !renames.isEmpty else { return }
        let renames = renames.removing([])
        counting = Task {
            // Canceling happens on the main actor too, so nothing comes between this and the new values.
            guard let losses = try? await find.execute(renames), !Task.isCancelled else { return }
            (counted, countedRenames, self.losses) = (renames.folderChanges, renames, losses)
            // Renames that take no photos from any collection are done with, also if this count replaced the one
            // that they came with. Otherwise changing a collection later could bring them up.
            if losses.isEmpty { (self.renames, counted, countedRenames) = ([], [], []) }
            found(losses)
        }
    }
}

/// What the message about them says.
struct RenamedCollectionsMessage: Equatable {
    let text: String
    /// The collections that it is about, which the user can open and edit.
    let collections: [CollectionReference]

    /// Names this many folders and collections, and counts the others.
    private static let namedFolders = 2
    private static let namedCollections = 3

    /// - Parameters:
    ///   - changes: Those that are a reason.
    ///   - collections: At least one, each with how many photos fewer it finds.
    init(changes: [FolderPathChange], collections: [(reference: CollectionReference, count: Int)]) {
        var renames = changes.prefix(Self.namedFolders).map {
            "“\($0.from.lastComponent)” is now called “\($0.to.lastComponent)”"
        }
        let otherFolders = changes.count - renames.count
        if otherFolders > 0 {
            let others = ShownCheck.count(otherFolders, "other folder", "other folders")
            renames.append(others + (otherFolders == 1 ? " has a new name" : " have new names"))
        }
        func fewer(_ count: Int) -> String { ShownCheck.count(count, "fewer photo", "fewer photos") }
        let found: String
        if let only = collections.first, collections.count == 1 {
            found = "The smart collection “\(CollectionText.name(only.reference.name))” finds \(fewer(only.count)) now."
        } else {
            var names = collections.prefix(Self.namedCollections).map {
                "“\(CollectionText.name($0.reference.name))” (\(fewer($0.count)))"
            }
            if collections.count > names.count { names.append("\(collections.count - names.count) more") }
            found = "\(collections.count) smart collections find fewer photos now: "
                + names.formatted(.list(type: .and)) + "."
        }
        text = renames.formatted(.list(type: .and)) + ". " + found
        self.collections = collections.map(\.reference)
    }

    init(text: String, collections: [CollectionReference]) {
        self.text = text
        self.collections = collections
    }
}

extension AppModel {
    /// Nil while there is nothing to say.
    var renamedCollectionsMessage: RenamedCollectionsMessage? {
        let losses = collections.renamed.losses
        // With the name that each has now, and without those that the user deleted since.
        let named = losses.collections.compactMap { lost -> (reference: CollectionReference, count: Int)? in
            guard let tree = collections.tree else { return (lost.reference, lost.count) }
            return tree.collections.first { $0.id == lost.reference.id }.map { ($0, lost.count) }
        }
        guard !named.isEmpty else { return nil }
        return RenamedCollectionsMessage(
            changes: collections.renamed.counted.filter { losses.folderIDs.contains($0.folderID) }, collections: named)
    }

    /// Starts to find out what the new names change, without waiting for the answer.
    func findCollectionsLosingPhotos(_ renames: [FolderPathChange], using environment: AppEnvironment) {
        guard !renames.isEmpty, let find = environment.findLosingCollections else { return }
        // The window reads the list when it opens. If it couldn't yet, better name one too many.
        let newest = collections.tree.map { $0.collections.map(\.id).max() ?? 0 } ?? .max
        collections.renamed.add(renames, newestCollectionID: newest, using: find) { [weak self] losses in
            guard let self, !losses.isEmpty, let text = renamedCollectionsMessage?.text else { return }
            say(MessageKind.note.spoken(text))
        }
    }
}
