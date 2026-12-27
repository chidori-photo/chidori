import SwiftUI

/// Asks for the name of a new collection folder.
struct CollectionNameView: View {
    let model: AppModel
    let naming: CollectionNaming

    var body: some View {
        let tree = model.collections.tree
        TextEntryView(
            title: "New Collection Folder",
            note: CollectionText.newFolderNote(inFolder: naming.folderID, in: tree),
            label: "Name",
            text: "",
            action: "Save",
            problem: { naming.problem(with: $0, in: tree) },
            failure: { naming.failure(of: $0) },
            onEnter: { model.saveName($0, for: naming) },
            onCancel: { model.collections.naming = nil }
        )
        .letsQuit()
    }
}

extension View {
    /// Asks for the name of a collection folder, and before one is deleted.
    func asksAboutCollectionFolders(model: AppModel) -> some View {
        sheet(item: Binding(
            get: { model.collections.naming },
            // SwiftUI only ever sets it to nil.
            set: { _ in model.nameSheetWasDismissed() }
        )) { naming in
            CollectionNameView(model: model, naming: naming)
        }
        .confirmationDialog(
            model.collections.folderToDelete.map { CollectionText.folderQuestion(CollectionText.name($0.folder.name)) } ?? "",
            isPresented: Binding(
                get: { model.collections.folderToDelete != nil },
                set: { if !$0 { model.collections.folderToDelete = nil } }
            ),
            presenting: model.collections.folderToDelete
        ) { deletion in
            Button("Delete Collection Folder", role: .destructive) {
                model.delete(deletion)
            }
        } message: { deletion in
            Text(CollectionText.folderQuestionDetails(deletion))
        }
    }
}

#if DEBUG
#Preview("A new collection folder") {
    CollectionNameView(model: PreviewFixtures.makeCollectionsModel(), naming: CollectionNaming(folderID: 1))
}

/// Click the button to see what is asked before a collection folder is deleted.
#Preview("Deleting a collection folder") {
    let model = PreviewFixtures.makeCollectionsModel()
    Button("Delete “Trips”…") {
        if let trips = model.collections.tree?.folders.first { model.askToDelete(trips) }
    }
    .frame(width: 500, height: 300)
    .asksAboutCollectionFolders(model: model)
}
#endif
