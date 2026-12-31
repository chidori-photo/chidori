import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The controls in the window's toolbar above the photos: the next step for the index if there is one,
/// and the filter bar. `RightPanelToolbar` has those to the right of them.
///
/// macOS lines them up at the right edge. So only the first one may come, go or change its width:
/// the others keep their place then.
///
/// `ToolbarContent` is to a toolbar what `View` is to a window. macOS draws the
/// glass behind the buttons and moves those that have no room into a menu.
struct LibraryToolbar: ToolbarContent {
    let model: AppModel

    var body: some ToolbarContent {
        if let status = model.libraryStatus, let button = status.button {
            ToolbarItem(placement: .primaryAction) {
                // The one tinted control of the window.
                if button == status.highlightedControl {
                    LibraryStatusButton(model: model, control: button)
                        .buttonStyle(.borderedProminent)
                } else {
                    LibraryStatusButton(model: model, control: button)
                }
            }
            // Without these, all of them would share one piece of glass.
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            FilterBarButton(model: model)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        // As wide as the space that macOS leaves at the edge of the right panel, with the flexible space above
        // the panel. So nothing here moves when a panel of the normal width is shown or hidden.
        if !model.showsRightPanel {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
    }
}

/// The controls at the right end of the window's toolbar: the switch between the grid and Loupe view, the
/// other index actions, the details, and the right panel.
///
/// They are always there, above the right panel while it is shown. They belong to it because macOS only then
/// ends the toolbar's background at its edge.
struct RightPanelToolbar: ToolbarContent {
    let model: AppModel
    let snapshot: LibrarySnapshot

    var body: some ToolbarContent {
        // Takes what a wider panel leaves. Otherwise all of them would keep to its left edge and move with it.
        if model.showsRightPanel {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            PhotoViewSwitch(model: model)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        if let status = model.libraryStatus {
            ToolbarItem(placement: .primaryAction) {
                LibraryIndexMenu(model: model, status: status)
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            LibraryDetailsButton(model: model, snapshot: snapshot)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            RightPanelButton(model: model)
        }
    }
}

/// Shows and hides the filter bar, as \ does. It is filled while a filter hides photos, also with
/// a hidden bar.
///
/// Not a `Toggle`, which would be filled while the bar is shown, with or without a filter.
private struct FilterBarButton: View {
    let model: AppModel

    var body: some View {
        let symbol = "line.3.horizontal.decrease.circle"
        Button(model.filterBarTitle, systemImage: model.isFiltered ? "\(symbol).fill" : symbol) {
            model.toggleFilterBar()
        }
        .help(model.enablesFilter ? "\(model.filterBarTitle) (\\)" : FilterText.onlyFolders)
        .accessibilityValue(model.isFiltered ? "Filter on" : "Filter off")
        .disabled(!model.enablesFilter)
    }
}

/// Switches between the grid and Loupe view, as G and E do, and shows which one is open.
private struct PhotoViewSwitch: View {
    /// With this, the switch, what is right of it and the space before it just fit above the narrowest right
    /// panel. So they have the same place without the panel and above a wider one, and each has room for a
    /// piece of glass of its own.
    private static let width: CGFloat = 84

    let model: AppModel
    /// How many clicks did nothing, because the photos were about to give way to another folder's.
    /// macOS has moved the mark to the other half by then, and a switch with a new `id` is a new
    /// one, which shows again what is open.
    @State private var ignoredClicks = 0

    var body: some View {
        Picker("View", selection: Binding(
            get: { model.loupe != nil },
            set: { showsLoupe in
                showsLoupe ? model.openLoupe() : model.closeLoupe()
                if showsLoupe != (model.loupe != nil) { ignoredClicks += 1 }
            }
        )) {
            Label("Grid", systemImage: "square.grid.2x2")
                .help("Grid (G)")
                .tag(false)
            Label("Loupe", systemImage: "squares.below.rectangle")
                .help("Loupe (E)")
                .tag(true)
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        // Otherwise it would stay as narrow as its symbols, in the middle of its place.
        .buttonSizing(.flexible)
        .frame(width: Self.width)
        .disabled(!model.canSwitchPhotoView)
        .id(ignoredClicks)
    }
}

/// Every index action but the one that has a button. It is always there and keeps its place.
private struct LibraryIndexMenu: View {
    let model: AppModel
    let status: LibraryStatus

    var body: some View {
        Menu("More Index Actions", systemImage: "ellipsis") {
            ForEach(status.more, id: \.self) { action in
                LibraryStatusButton(model: model, control: .start(action))
            }
            if !status.more.isEmpty, !status.others.isEmpty {
                Divider()
            }
            ForEach(status.others, id: \.self) { control in
                LibraryStatusButton(model: model, control: control)
            }
        }
        .menuIndicator(.hidden)
        // While something runs, the items that have to wait are gray, but not the one that stops it.
        .disabled(status.more.isEmpty && status.others.isEmpty)
        .help("More index actions")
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
        // The subtitle is about the open folder, so VoiceOver reads the whole status here. The
        // badge is only a number, and this says what it counts.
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
/// hours, so with Reduce Motion it stays as it is. The details say in words what runs.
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
    private let move: MoveMoment?
    private let onShowFolder: (Int64) -> Void

    /// - Parameters:
    ///   - work: For previews, whose work isn't real.
    ///   - backup: The same for a backup.
    ///   - move: The same for whether the open folder can be moved.
    init(
        model: AppModel, snapshot: LibrarySnapshot, work: WorkMoment? = nil, backup: CatalogBackupProgress? = nil,
        move: MoveMoment? = nil, onShowFolder: @escaping (Int64) -> Void
    ) {
        self.model = model
        self.snapshot = snapshot
        self.work = work
        self.backup = backup
        self.move = move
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
                OpenWindowButton("Show Event Log", windowID: EventLogView.windowID) { model.problems.detailsRequest = nil }
                    .padding(.top, 4)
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
                            photos: LibrarySummaryText.photosText(contents),
                            includesSubfolders: contents.snapshot.population.includesSubfolders
                        ))
                        // A new view for each folder, so that none shows the answer for another one.
                        MoveReadinessView(model: model, folder: folder, moment: move)
                            .id(folder.id)
                    }
                case .collection(let collection):
                    section("Open Smart Collection") {
                        Text(model.collections.path(of: collection))
                            .textSelection(.enabled)
                        Text(LibrarySummaryText.photosText(contents) ?? "")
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
