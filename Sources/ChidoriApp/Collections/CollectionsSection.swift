import SwiftUI

/// The sidebar. Not done yet: it has only the folder tree.
struct LibrarySidebar: View {
    let model: AppModel

    var body: some View { LibraryFolderListView(model: model) }
}

/// Asks for the name of a new smart collection. Not done yet.
struct SaveFilterView: View {
    let model: AppModel
    let filter: FilterToSave

    var body: some View { EmptyView() }
}
