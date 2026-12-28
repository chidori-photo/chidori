import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The controls on the right side of the window's toolbar: what to do next with
/// the index, the details behind the short subtitle, and the right panel.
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
        // Without these, all of them would share one piece of glass.
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            LibraryDetailsButton(model: model, snapshot: snapshot)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            RightPanelButton(model: model)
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

    var body: some View {
        Button(control.title) {
            model.perform(control)
        }
        .disabled(!model.canPerform(control))
        .help(control.help ?? "")
        .accessibilityHint(control.accessibilityHint)
    }
}

/// Opens the details. Its symbol moves while something runs, and a badge says how many problems
/// there are.
private struct LibraryDetailsButton: View {
    let model: AppModel
    let snapshot: LibrarySnapshot

    var body: some View {
        // `@Bindable` makes bindings to the properties of an observable object.
        @Bindable var problems = model.problems
        let found = model.libraryProblems(in: snapshot)
        let text = [found.summary, model.libraryStatus?.text].compactMap(\.self).joined(separator: ". ")
        Button {
            if problems.detailsRequest == nil {
                problems.showDetails()
            } else {
                problems.detailsRequest = nil
            }
        } label: {
            LibraryDetailsSymbol(isWorking: model.isWorking)
        }
        // macOS draws it over the corner of the button, which keeps its size. So nothing in the
        // toolbar moves when the first problem comes, the number changes or the last one goes.
        .badge(found.badge.map { Text($0) })
        .help(text.isEmpty ? "Index details" : text)
        .accessibilityLabel("Index Details")
        // The subtitle is short, so VoiceOver reads the whole status here. The badge is
        // only a number, and this says what it counts.
        .accessibilityValue(text)
        .accessibilityHint("Shows the index status, the open folder, the selected photo and problems.")
        .popover(item: $problems.detailsRequest, arrowEdge: .bottom) { _ in
            LibraryDetails(model: model, snapshot: snapshot) { folderID in
                problems.detailsRequest = nil
                Task { await model.selectFolder(folderID) }
            }
            // Escape. While a list in here has the keyboard, macOS would give it to a message in the
            // window below.
            .onExitCommand { problems.detailsRequest = nil }
        }
    }
}

/// The only symbol that moves while chidori indexes, checks for changes or backs up. That can take
/// hours, so with Reduce Motion it stays as it is. The subtitle says in words what runs, except for
/// a backup, which only the details mention.
struct LibraryDetailsSymbol: View {
    let isWorking: Bool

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

/// Shows and hides the right panel, as F8 does. It is the last one, above the panel, as macOS's own
/// button for the sidebar is above that.
///
/// A plain button and not a `Toggle`, which would be filled while the panel is shown. Like the
/// one for the sidebar, it says in its name what a click does.
private struct RightPanelButton: View {
    let model: AppModel

    var body: some View {
        Button(model.rightPanelTitle, systemImage: "sidebar.trailing") {
            model.toggleRightPanel()
        }
        .help("\(model.rightPanelTitle) (F8)")
        .accessibilityValue(model.showsRightPanel ? "Shown" : "Hidden")
    }
}

/// The popover with everything that the toolbar has no room for: the problems of the library, what
/// goes on and in which folder, how much is indexed, the last backup, and where the open folder and
/// the selected photo are.
struct LibraryDetails: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    private let work: WorkMoment?
    private let backup: CatalogBackupProgress?
    private let onShowFolder: (Int64) -> Void

    /// - Parameters:
    ///   - work: For previews, whose work isn't real.
    ///   - backup: The same for a backup.
    init(
        model: AppModel, snapshot: LibrarySnapshot, work: WorkMoment? = nil, backup: CatalogBackupProgress? = nil,
        onShowFolder: @escaping (Int64) -> Void
    ) {
        self.model = model
        self.snapshot = snapshot
        self.work = work
        self.backup = backup
        self.onShowFolder = onShowFolder
    }

    var body: some View {
        let problems = model.libraryProblems(in: snapshot)
        VStack(alignment: .leading, spacing: 16) {
            if problems.count > 0 {
                LibraryProblemsView(model: model, problems: problems, onShowFolder: onShowFolder)
                Divider()
            }
            if model.isBackingUpCatalog {
                section("Backing up") {
                    RunningCatalogBackup(model: model, progress: backup)
                }
            }
            section(snapshot.rootFolder?.path.displayPath ?? "Library") {
                if let status = model.libraryStatus {
                    if let activity = status.activity {
                        Text(activity)
                        // The check of a folder that was just opened is over soon.
                        if model.isIndexing || model.folderCheck != nil {
                            WorkLinesView(model: model, moment: work)
                        }
                    }
                    if let next = status.next {
                        Text(next)
                    }
                    if let stop = model.folderCheck?.stop, status.controls.contains(stop) {
                        LibraryStatusButton(model: model, control: stop)
                            .padding(.vertical, 4)
                    }
                    if let obstacle = status.obstacle {
                        Text(obstacle)
                    }
                    Text(status.coverage)
                }
                if let details = snapshot.coverage.flatMap(LibrarySummaryText.coverageDetails) {
                    Text(details)
                }
                LastCatalogBackupLine(model: model)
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

#Preview("Details during a check and a backup") {
    let model = PreviewFixtures.makeCheckingModel()
    if let snapshot = model.currentSnapshot {
        LibraryDetails(
            model: model, snapshot: snapshot,
            work: WorkMoment(check: CheckProgress(
                .folders(finished: 10_400, found: 40_000),
                readingFolder: try? RelativePath("Library/Travel/Italy/Rome 2019"))),
            backup: CatalogBackupProgress(step: .sending, percent: 42, timeLeft: TimeLeft(seconds: 125))
        ) { _ in }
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
