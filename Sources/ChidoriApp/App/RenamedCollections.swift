import Observation
import ChidoriDomain
import ChidoriServices

/// The folder names that changed outside chidori and the smart collections that find fewer photos because of
/// them, until the user dismisses that.
@MainActor
@Observable
final class RenamedCollections {
    private(set) var counted: [FolderPathChange] = []
    private(set) var losses = CollectionLosses()

    func add(
        _ renames: [FolderPathChange], using find: FindLosingCollections,
        found: @escaping @MainActor (CollectionLosses) -> Void
    ) { found(losses) }

    func countAgain() {}

    func dismiss() {}
}

/// What the message about them says.
struct RenamedCollectionsMessage: Equatable {
    let text: String
    /// The collections that it is about, which the user can open and edit.
    let collections: [CollectionReference]

    init(changes: [FolderPathChange], collections: [(reference: CollectionReference, count: Int)]) {
        self.init(text: "", collections: [])
    }

    init(text: String, collections: [CollectionReference]) {
        self.text = text
        self.collections = collections
    }
}

extension AppModel {
    /// Nil while there is nothing to say.
    var renamedCollectionsMessage: RenamedCollectionsMessage? { nil }
}
