import SwiftUI
import ChidoriDomain

/// The sidebar: the folder tree, and below it the smart collections.
struct LibrarySidebar: View {
    let model: AppModel

    var body: some View {
        FoldersAboveCollections {
            // Always the first one, so that it stays the same view when the section comes or goes.
            LibraryFolderListView(model: model)
            if model.collections.isShown {
                CollectionsSection(model: model)
            }
        }
        .task { await model.readCollections() }
    }
}

/// Gives the collections as much height as they need, but at most 40 percent, and the folder
/// tree the rest.
private struct FoldersAboveCollections: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let most = ProposedViewSize(width: bounds.width, height: bounds.height * 0.4)
        let height = subviews.dropFirst().first?.sizeThatFits(most).height ?? 0
        let edge = bounds.maxY - height
        subviews.first?.place(
            at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: edge - bounds.minY))
        subviews.dropFirst().first?.place(
            at: CGPoint(x: bounds.minX, y: edge), proposal: ProposedViewSize(width: bounds.width, height: height))
    }
}

/// The heading, which hides the list, and the smart collections in their folders.
private struct CollectionsSection: View {
    let model: AppModel

    private var highlighted: Binding<[CollectionRowID]> {
        Binding(
            get: { model.collections.highlighted.map { [$0] } ?? [] },
            set: { $0.first.map(model.chooseCollectionRow) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                Button {
                    model.expandsCollections.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: model.expandsCollections ? "chevron.down" : "chevron.right")
                            .imageScale(.small)
                            .frame(width: 14)
                        Text("Collections")
                            .fontWeight(.semibold)
                    }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(model.expandsCollections ? "Hide" : "Show") Collections")
                Button {
                    Task { await model.newSmartCollection() }
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 24, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!model.canEditCollections)
                .padding(.trailing, 8)
                .help("New Smart Collection (⌘N)")
                .accessibilityLabel("New Smart Collection")
            }
            if model.expandsCollections {
                if model.collections.couldNotRead {
                    unreadable
                }
                if model.collections.nodes.isEmpty, !model.collections.couldNotRead {
                    empty
                }
                OutlineTreeView(
                    nodes: model.collections.nodes,
                    selection: highlighted,
                    accessibilityLabel: "Collections",
                    menuItems: { model.collectionMenu(for: $0) },
                    onChoose: { model.chooseCollectionRow($0) },
                    onReturn: { model.enterCollectionRow($0) },
                    onDoubleClick: { model.editCollectionRow($0) },
                    allowsSeveral: false,
                    fitsRows: true
                )
            }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(CollectionText.none)
            Button(CollectionText.new) {
                Task { await model.newSmartCollection() }
            }
            .disabled(!model.canEditCollections)
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private var unreadable: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(CollectionText.couldNotRead)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again") {
                Task { await model.readCollections() }
            }
            .accessibilityLabel("Try Again to Read the Smart Collections")
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }
}

extension View {
    /// Asks for the name of a new smart collection, and before one is deleted.
    func asksAboutCollections(model: AppModel) -> some View {
        sheet(item: Binding(
            get: { model.collections.filterToSave },
            set: { model.collections.filterToSave = $0 }
        )) { filter in
            SaveFilterView(model: model, filter: filter)
        }
        .sheet(item: Binding(
            get: { model.collections.editor },
            // SwiftUI only ever sets it to nil.
            set: { _ in model.editorWasDismissed() }
        )) { editor in
            CollectionEditorView(model: model, editor: editor)
        }
        .confirmationDialog(
            model.collections.toReplaceRules.map {
                CollectionText.replaceQuestion(CollectionText.name($0.name))
            } ?? "",
            isPresented: Binding(
                get: { model.collections.toReplaceRules != nil },
                set: { if !$0 { model.collections.toReplaceRules = nil } }
            ),
            presenting: model.collections.toReplaceRules
        ) { collection in
            Button("Replace Rules…") {
                Task { await model.replaceRules(of: collection) }
            }
        } message: { _ in
            Text(CollectionText.replaceDetails)
        }
        .confirmationDialog(
            model.collections.toDelete.map { CollectionText.question(CollectionText.name($0.name)) } ?? "",
            isPresented: Binding(
                get: { model.collections.toDelete != nil },
                set: { if !$0 { model.collections.toDelete = nil } }
            ),
            presenting: model.collections.toDelete
        ) { collection in
            Button("Delete Smart Collection", role: .destructive) {
                model.delete(collection)
            }
        } message: { _ in
            Text(CollectionText.questionDetails)
        }
    }
}

struct SaveFilterView: View {
    let model: AppModel
    let filter: FilterToSave

    var body: some View {
        TextEntryView(
            title: "Save Filter as Smart Collection",
            note: filter.text,
            label: "Name",
            text: "",
            action: "Save",
            problem: { CollectionText.problem(withName: $0, in: model.collections.tree) },
            onEnter: { model.saveFilter(filter, as: $0) },
            onCancel: { model.collections.filterToSave = nil }
        )
    }
}

#if DEBUG
#Preview("Smart collections") {
    LibrarySidebar(model: PreviewFixtures.makeCollectionsModel())
        .frame(width: 260, height: 500)
}

#Preview("Couldn't be read") {
    let model = PreviewFixtures.makeModel()
    model.collections.couldNotRead = true
    return LibrarySidebar(model: model)
        .frame(width: 260, height: 500)
}

#Preview("Saving a filter") {
    let model = PreviewFixtures.makeCollectionsModel()
    model.toggleFilterLabel(.red)
    model.askToSaveFilter()
    return model.collections.filterToSave.map { SaveFilterView(model: model, filter: $0) }
}
#endif
