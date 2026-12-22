import SwiftUI
import ChidoriDomain
import ChidoriServices

/// A button of the status bar.
enum LibraryStatusControl: Hashable {
    case pause
    case resume
    case abandon
    case checkVolume
    case start(LibraryIndexAction)
}

/// What the status bar says and offers.
struct LibraryStatus: Equatable {
    let text: String
    /// The first one is the suggested next step.
    let controls: [LibraryStatusControl]
    /// Other ways to start index work, shown in a menu.
    let more: [LibraryIndexAction]
    /// Whether the folders that couldn't be read can be tried again now.
    let offersRetry: Bool

    init(
        coverage: IndexCoverage,
        volume: VolumeAvailability,
        isIndexing: Bool,
        isRescanning: Bool,
        progress: IndexProgress? = nil
    ) {
        let job = coverage.activeJob
        // Only one job can be active, and resuming one leaves failed folders
        // out. An automatic job makes room for the user's own.
        offersRetry = !coverage.failedFolders.isEmpty && !coverage.hasUserJob
        let coverageText = LibrarySummaryText.coverageText(coverage)
        if isIndexing {
            // There is no progress in the first moment.
            text = progress.map(LibrarySummaryText.progressText) ?? "Starting to index"
            controls = [.pause]
            more = []
        } else if volume == .unavailable {
            text = switch job?.status {
            case .running:
                "The last indexing run didn't finish. Mount the volume in Finder to resume it."
            case .interrupted:
                "Indexing is paused. Mount the volume in Finder to resume it."
            case .queued:
                "Indexing is queued. Mount the volume in Finder to start it."
            case .completed, nil:
                LibrarySummaryText.volumeText(.unavailable)
            }
            // Abandoning works without the volume, because it only changes the
            // catalog.
            controls = job == nil ? [.checkVolume] : [.checkVolume, .abandon]
            more = []
        } else if let job {
            // Nothing runs right now, so a running job is left from a crash.
            text = job.status == .running
                ? "The last indexing run didn't finish. Resume continues it safely."
                : coverageText
            controls = [.resume, .abandon]
            // An automatic job makes room for the user's own. In the narrowest
            // window only the menu has space for starting one.
            let actions = LibraryIndexActions(coverage: coverage)
            more = coverage.hasUserJob ? [] : [actions.primary] + actions.more
        } else {
            let actions = LibraryIndexActions(coverage: coverage)
            // Opening a folder checks it too, so only the text changes. The
            // buttons stay in place and are disabled meanwhile.
            text = isRescanning ? "\(coverageText), checking for changes" : coverageText
            controls = [.start(actions.primary)]
            more = actions.more
        }
    }
}

/// One short bar above the browser: the root folder, how much is indexed and
/// what to do next. Counts and problem lists open in a popover, so they never
/// take space from the photos.
struct LibraryStatusBar: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    let error: AppModel.RootFolderActionError?
    @State private var isShowingDetails = false
    @State private var isConfirmingAbandon = false
    @State private var actionToConfirm: LibraryIndexAction?

    private var volume: VolumeAvailability {
        snapshot.volumeStatus?.availability ?? .available
    }

    private var isBusy: Bool {
        model.isIndexing
            || model.isRescanning
            || model.isChoosingIndexFolders
            || model.isAddingRootFolder
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                summary
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let coverage = snapshot.coverage {
                    actions(for: coverage)
                }
            }
            .confirmsWholeLibrary($actionToConfirm, model: model)
            messages
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Library status")
    }

    private var status: LibraryStatus? {
        snapshot.coverage.map {
            LibraryStatus(
                coverage: $0,
                volume: volume,
                isIndexing: model.isIndexing,
                isRescanning: model.isRescanning,
                progress: model.indexProgress
            )
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(snapshot.rootFolder?.path.displayPath ?? "Library")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(snapshot.rootFolder?.path.displayPath ?? "")
            if let status {
                HStack(spacing: 6) {
                    if model.isIndexing || model.isRescanning {
                        ProgressView()
                            .controlSize(.mini)
                            // The text next to it says what is going on.
                            .accessibilityHidden(true)
                    }
                    Text(status.text)
                        .font(.callout)
                        .monospacedDigit()
                        // Wraps onto more lines instead of being cut off.
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func actions(for coverage: IndexCoverage) -> some View {
        Button("Details") {
            isShowingDetails.toggle()
        }
        .accessibilityLabel("Index Details")
        .accessibilityHint("Shows folder counts and problems.")
        .popover(isPresented: $isShowingDetails, arrowEdge: .bottom) {
            LibraryStatusDetails(coverage: coverage, volumeStatus: snapshot.volumeStatus) { folderID in
                isShowingDetails = false
                Task { await model.selectFolder(folderID) }
            }
        }
        if let status {
            ForEach(status.controls, id: \.self) { control in
                if control == status.controls.first, control != .pause {
                    button(for: control)
                        .buttonStyle(.borderedProminent)
                } else {
                    button(for: control)
                }
            }
            if !status.more.isEmpty {
                Menu("More") {
                    ForEach(status.more, id: \.self) { action in
                        button(for: .start(action))
                    }
                }
                .fixedSize()
                .disabled(isBusy)
                .accessibilityLabel("More Index Actions")
            }
        }
    }

    @ViewBuilder
    private func button(for control: LibraryStatusControl) -> some View {
        switch control {
        case .pause:
            Button("Pause Indexing") {
                model.cancelIndexing()
            }
            .accessibilityHint("Stops indexing so that you can resume it later.")
        case .resume:
            Button("Resume Indexing") {
                Task { await model.resumeIndexing() }
            }
            .disabled(isBusy)
            .accessibilityHint("Continues the queued or paused index job without changing its scope.")
        case .abandon:
            Button("Abandon Indexing…") {
                isConfirmingAbandon = true
            }
            .confirmationDialog("Abandon indexing?", isPresented: $isConfirmingAbandon) {
                Button("Abandon Indexing", role: .destructive) {
                    Task { await model.abandonIndexing() }
                }
            } message: {
                Text("You can't resume this job afterwards. What is already indexed stays.")
            }
            // `abandonIndexing` would do nothing during a rescan.
            .disabled(isBusy)
            .keyboardShortcut(.delete, modifiers: [.command, .shift])
            .help("Stop for good and keep what is already indexed (⇧⌘⌫)")
            .accessibilityHint("Removes the queued or paused index job so that you can index other folders. What is already indexed stays.")
        case .checkVolume:
            Button("Check Volume Again") {
                Task { await model.refreshLibrary() }
            }
            .accessibilityHint("Reloads whether the root volume is mounted.")
        case .start(let action):
            Button(action.title) {
                if action.needsConfirmation {
                    actionToConfirm = action
                } else {
                    Task { await action.perform(on: model) }
                }
            }
            .disabled(isBusy)
            .accessibilityHint(action.accessibilityHint)
        }
    }

    /// Escape dismisses a message, unless it cancels a shuffle. If two buttons had
    /// the same shortcut, SwiftUI would press the first one in the window.
    private var dismissShortcut: KeyboardShortcut? {
        model.showsShuffleProgress ? nil : .cancelAction
    }

    private var dismissHelp: String {
        dismissShortcut == nil ? "Dismiss this message" : "Dismiss this message (Esc)"
    }

    /// Problems that need attention, each on its own line below the status.
    @ViewBuilder
    private var messages: some View {
        if let problems = snapshot.coverage.flatMap(LibrarySummaryText.problemsText) {
            StatusMessage(text: problems) {
                if status?.offersRetry == true {
                    Button("Retry Failed Folders") {
                        Task { await model.retryFailedFolders() }
                    }
                    .disabled(isBusy || volume == .unavailable)
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Try to index these folders again (⌘R)")
                    .accessibilityHint("Indexes the folders that couldn't be read, and their subfolders.")
                }
            }
        }
        if let report = model.finishedIndexing {
            StatusMessage(
                text: LibrarySummaryText.finishedText(report),
                symbol: "checkmark.circle"
            ) {
                Button("Dismiss") {
                    model.dismissFinishedIndexing()
                }
                .keyboardShortcut(dismissShortcut)
                .help(dismissHelp)
                .accessibilityLabel("Dismiss Indexing Message")
            }
        }
        if let error {
            StatusMessage(text: error.userMessage) {}
        }
        // Without the volume, the status above already says so.
        if let error = model.indexingError,
           !(error == .volumeUnavailable && volume == .unavailable) {
            StatusMessage(text: error.userMessage) {
                Button("Dismiss") {
                    model.dismissIndexingError()
                }
                // Tab reaches buttons only when Keyboard Navigation is on in
                // System Settings.
                .keyboardShortcut(dismissShortcut)
                .help(dismissHelp)
                .accessibilityLabel("Dismiss Indexing Message")
            }
        }
        if let error = model.rescanError,
           !(error == .volumeUnavailable && volume == .unavailable) {
            StatusMessage(text: error.userMessage) {}
        }
        if let error = model.backupFolderError {
            StatusMessage(text: error.userMessage) {
                ChooseBackupFolderButton(model: model)
            }
        }
        if let notice = model.catalogBackupNotice {
            StatusMessage(text: notice) {
                CatalogBackupNoticeButtons(model: model)
            }
        }
    }
}

/// One message below the status, with an optional button that deals with it.
private struct StatusMessage<Actions: View>: View {
    let text: String
    var symbol = "exclamationmark.triangle"
    // `@ViewBuilder` lets the caller list views in a closure, or none.
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .accessibilityHidden(true)
            Text(text)
                .monospacedDigit()
                // Wraps onto more lines instead of being cut off.
                .fixedSize(horizontal: false, vertical: true)
            actions
                .controlSize(.small)
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
    }
}

/// The popover with the folder counts and the lists of problems.
struct LibraryStatusDetails: View {
    let coverage: IndexCoverage
    let volumeStatus: VolumeStatus?
    let onShowFolder: (Int64) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Index Coverage")
                    .font(.headline)
                Text(LibrarySummaryText.coverageDetails(coverage))
                    .monospacedDigit()
                if let volumeStatus {
                    Text(LibrarySummaryText.volumeText(volumeStatus.availability))
                }
            }
            .font(.callout)
            if !coverage.failedFolders.isEmpty {
                FailedFoldersView(folders: coverage.failedFolders, onShow: onShowFolder)
            }
            if !coverage.nameConflicts.isEmpty {
                NameConflictsView(conflicts: coverage.nameConflicts)
            }
        }
        .padding(16)
        .frame(width: 560, alignment: .leading)
    }
}

#if DEBUG
#Preview("Status bar: nothing indexed") {
    let model = PreviewFixtures.makeNotIndexedModel()
    if let snapshot = model.currentSnapshot {
        LibraryStatusBar(model: model, snapshot: snapshot, error: nil)
            .frame(width: 720)
    }
}

#Preview("Status bar: indexing is done") {
    let model = PreviewFixtures.makeModel()
    model.finishedIndexing = IndexingReport(
        jobID: 1,
        processedFolderCount: 40,
        indexedMediaCount: 52_400,
        photoAndVideoCount: 52_310
    )
    return LibraryStatusBar(
        model: model,
        snapshot: PreviewFixtures.snapshot(),
        error: nil
    )
    .frame(width: 720)
}

#Preview("Status bar: no backup folder") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus(folder: nil)
    return LibraryStatusBar(
        model: model,
        snapshot: PreviewFixtures.snapshot(),
        error: nil
    )
    .frame(width: 720)
}

#Preview("Status bar: no backup for days") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = PreviewFixtures.overdueCatalogBackupStatus
    return LibraryStatusBar(
        model: model,
        snapshot: PreviewFixtures.snapshot(),
        error: nil
    )
    .frame(width: 720)
}

#Preview("Status bar: automatic indexing paused") {
    let model = PreviewFixtures.makeNotIndexedModel(job: .interrupted, isAutomatic: true)
    if let snapshot = model.currentSnapshot {
        LibraryStatusBar(model: model, snapshot: snapshot, error: nil)
            .frame(width: 720)
    }
}

#Preview("Status details with problems") {
    let model = PreviewFixtures.makeFailedFoldersModel(
        nameConflicts: PreviewFixtures.nameConflicts()
    )
    if let snapshot = model.currentSnapshot, let coverage = snapshot.coverage {
        LibraryStatusDetails(coverage: coverage, volumeStatus: snapshot.volumeStatus) { _ in }
    }
}
#endif
