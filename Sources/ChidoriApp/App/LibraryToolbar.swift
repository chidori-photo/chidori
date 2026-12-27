import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The controls on the right side of the window's toolbar: what to do next with
/// the index, and the details behind the short subtitle.
///
/// `ToolbarContent` is to a toolbar what `View` is to a window. macOS draws the
/// glass behind the buttons and moves those that have no room into a menu.
struct LibraryToolbar: ToolbarContent {
    let model: AppModel
    let snapshot: LibrarySnapshot

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if snapshot.coverage != nil {
                LibraryIndexButtons(model: model)
            }
        }
        // Without it, both groups would share one piece of glass.
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            LibraryDetailsButton(model: model, snapshot: snapshot)
        }
    }
}

/// The suggested next step, and a menu with every other index action. The menu is
/// always there, so all of it fits into the narrowest window and keeps its place.
private struct LibraryIndexButtons: View {
    let model: AppModel

    var body: some View {
        if let status = model.libraryStatus {
            if let control = status.controls.first {
                // The one tinted control of the window.
                if control == status.highlightedControl {
                    LibraryStatusButton(model: model, control: control)
                        .buttonStyle(.borderedProminent)
                } else {
                    LibraryStatusButton(model: model, control: control)
                }
            }
            let others = status.controls.dropFirst()
            Menu("More Index Actions", systemImage: "ellipsis") {
                ForEach(status.more, id: \.self) { action in
                    LibraryStatusButton(model: model, control: .start(action))
                }
                if !status.more.isEmpty, !others.isEmpty {
                    Divider()
                }
                ForEach(others, id: \.self) { control in
                    LibraryStatusButton(model: model, control: control)
                }
            }
            .menuIndicator(.hidden)
            .disabled(model.isBusyWithIndexing || (status.more.isEmpty && others.isEmpty))
            .help("More index actions")
        }
    }
}

/// A button or menu item for one index action.
struct LibraryStatusButton: View {
    let model: AppModel
    let control: LibraryStatusControl
    /// A shorter title, where the text beside the button says the rest.
    var shortTitle: String?

    var body: some View {
        Button(shortTitle ?? control.title) {
            model.perform(control)
        }
        .disabled(!model.canPerform(control))
        .help(control.help ?? "")
        // Contains the short title, so Voice Control finds the button by either.
        .accessibilityLabel(control.title)
        .accessibilityHint(control.accessibilityHint)
    }
}

/// Opens the details. Its symbol moves while something runs.
private struct LibraryDetailsButton: View {
    let model: AppModel
    let snapshot: LibrarySnapshot

    var body: some View {
        // `@Bindable` makes bindings to the properties of an observable object.
        @Bindable var problems = model.problems
        Button {
            if problems.detailsRequest == nil {
                problems.showDetails()
            } else {
                problems.detailsRequest = nil
            }
        } label: {
            LibraryDetailsSymbol(isWorking: model.isWorking)
        }
        .help(model.libraryStatus?.text ?? "Index details")
        .accessibilityLabel("Index Details")
        // The subtitle is short, so VoiceOver reads the whole status here.
        .accessibilityValue(model.libraryStatus?.text ?? "")
        .accessibilityHint("Shows the index status, the open folder, the selected photo and problems.")
        .popover(item: $problems.detailsRequest, arrowEdge: .bottom) { _ in
            LibraryDetails(model: model, snapshot: snapshot) { folderID in
                problems.detailsRequest = nil
                Task { await model.selectFolder(folderID) }
            }
        }
    }
}

/// The only symbol that moves while chidori indexes or checks for changes. That can take
/// hours, so with Reduce Motion it stays as it is. The subtitle says in words what runs.
struct LibraryDetailsSymbol: View {
    let isWorking: Bool
    /// It isn't shown yet.
    var problemCount: String?

    // SwiftUI updates the view when the user changes the setting.
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let showsSpinner = isWorking && !reducesMotion
        // The symbol stays there without a color, so the button and the
        // toolbar keep their width when work starts or ends.
        Label("Index Details", systemImage: "list.bullet.rectangle")
            .labelStyle(.iconOnly)
            .foregroundStyle(showsSpinner ? AnyShapeStyle(.clear) : AnyShapeStyle(.primary))
            .overlay {
                if showsSpinner {
                    ProgressView()
                        .controlSize(.small)
                        // Otherwise the button would count as an indicator.
                        .accessibilityHidden(true)
                }
            }
    }
}

/// The popover with everything that the toolbar has no room for: the whole
/// status, where the open folder and the selected photo are, the folder counts
/// and the lists of problems.
struct LibraryDetails: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    let onShowFolder: (Int64) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            section(snapshot.rootFolder?.path.displayPath ?? "Library") {
                if let status = model.libraryStatus {
                    Text(status.text)
                }
                if let coverage = snapshot.coverage {
                    Text(LibrarySummaryText.coverageDetails(coverage))
                }
                if let volume = snapshot.volumeStatus {
                    Text(LibrarySummaryText.volumeText(volume.availability))
                }
                if let stop = model.folderCheck?.stop, model.libraryStatus?.controls.contains(stop) == true {
                    LibraryStatusButton(model: model, control: stop)
                }
            }
            if let contents = model.shownContents {
                switch contents.opened {
                case .folder(let folder):
                    section("Open Folder") {
                        Text(folder.path.displayPath)
                            .textSelection(.enabled)
                        Text(LibrarySummaryText.folderDetails(
                            mark: model.openFolderMark,
                            label: folder.colorLabel.map(model.labelText.labelText),
                            items: LibrarySummaryText.itemsText(contents),
                            includesSubfolders: contents.snapshot.population.includesSubfolders
                        ))
                    }
                case .collection(let collection):
                    section("Open Smart Collection") {
                        Text(model.collections.path(of: collection))
                            .textSelection(.enabled)
                        Text(LibrarySummaryText.itemsText(contents) ?? "")
                    }
                }
                section("Selected Photo or Video") {
                    let item = model.selectedItem
                    Text(item?.path.displayPath ?? LibrarySummaryText.itemName(
                        nil,
                        selectedID: model.selectedItemID,
                        unavailableIDs: model.unavailableItemIDs
                    ))
                    .textSelection(.enabled)
                }
            }
            if let coverage = snapshot.coverage {
                if !coverage.failedFolders.isEmpty {
                    FailedFoldersView(folders: coverage.failedFolders, onShow: onShowFolder)
                }
                if !coverage.nameConflicts.isEmpty {
                    NameConflictsView(conflicts: coverage.nameConflicts)
                }
            }
        }
        .padding(16)
        .frame(width: 560, alignment: .leading)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.role(.heading))
            content()
                .monospacedDigit()
                // Wraps onto more lines instead of being cut off.
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.role(.explanation))
        .accessibilityElement(children: .contain)
    }
}

#if DEBUG
#Preview("Details with problems") {
    let model = PreviewFixtures.makeFailedFoldersModel(
        nameConflicts: PreviewFixtures.nameConflicts()
    )
    if let snapshot = model.currentSnapshot {
        LibraryDetails(model: model, snapshot: snapshot) { _ in }
    }
}

/// Without work, while something runs, and the same with Reduce Motion.
#Preview("Symbol of the details") {
    HStack(spacing: 16) {
        LibraryDetailsSymbol(isWorking: false)
        LibraryDetailsSymbol(isWorking: true)
        LibraryDetailsSymbol(isWorking: true)
            .environment(\._accessibilityReduceMotion, true)
    }
    .padding()
}
#endif
