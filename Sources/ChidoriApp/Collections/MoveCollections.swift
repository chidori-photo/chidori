import SwiftUI
import ChidoriDomain

/// A place in the menu that moves something in the list of collections.
struct CollectionTarget: Equatable {
    let place: CollectionPlace
    /// It is there now, so this can't be chosen.
    let isCurrent: Bool
}

extension CollectionListState {
    /// Where a smart collection or a collection folder can go. Not built yet.
    func targets(for entry: CollectionEntry) -> [CollectionTarget] { [] }
}

/// The places in the Library menu.
struct MoveCollectionItems: View {
    let model: AppModel
    let targets: [CollectionTarget]

    var body: some View { EmptyView() }
}
