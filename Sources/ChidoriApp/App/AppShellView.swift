import AppKit
import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Startup shell and the first M1 workspace state (add root folder or show it).
public struct AppShellView: View {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            switch model.phase {
            case .opening:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Opening local catalog")
            case .ready:
                workspace
            case .failed(let error):
                StartupErrorView(title: "Can't open chidori", error: error)
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .task { await model.start() }
        .task { await model.runScheduledRescans() }
        .onChange(of: model.rootFolderError) { _, error in
            announce(error?.userMessage)
        }
        .onChange(of: model.indexingError) { _, error in
            announce(error?.userMessage)
        }
        .onChange(of: failedFolderCount) { old, new in
            if new > old {
                announce(LibrarySummaryText.failedFoldersText(count: new))
            }
        }
        .onChange(of: nameConflictCount) { old, new in
            if new > old {
                announce(LibrarySummaryText.nameConflictsText(count: new))
            }
        }
        .onChange(of: model.rescanError) { _, error in
            announce(error?.userMessage)
        }
        .onChange(of: model.browserError) { _, error in
            announce(error?.userMessage)
        }
        .onChange(of: model.labelErrorSequence) { _, _ in
            announce(model.labelError?.userMessage)
        }
        .onChange(of: model.mediaActionErrorSequence) { _, _ in
            if let error = model.mediaActionError {
                announce(AppModel.mediaActionMessage(for: error))
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
        ) { _ in
            model.flushBrowserStateSave()
        }
        .onDisappear {
            model.flushBrowserStateSave()
        }
    }

    private var failedFolderCount: Int {
        guard case .ready(let snapshot) = model.libraryState else {
            return 0
        }
        return snapshot.coverage?.failedFolders.count ?? 0
    }

    private var nameConflictCount: Int {
        guard case .ready(let snapshot) = model.libraryState else {
            return 0
        }
        return snapshot.coverage?.nameConflicts.count ?? 0
    }

    private func announce(_ message: String?) {
        guard let message else {
            return
        }
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    @ViewBuilder
    private var workspace: some View {
        switch model.libraryState {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Loading library")
        case .noRootFolder:
            AddRootFolderView(model: model)
        case .ready(let snapshot):
            LibraryWorkspaceView(
                model: model,
                snapshot: snapshot,
                error: model.rootFolderError
            )
        case .failed(let error):
            StartupErrorView(title: "Can't load the library", error: error)
        }
    }
}

/// Plain summary copy shared by the shell and tests.
enum LibrarySummaryText {
    static func coverageText(_ coverage: IndexCoverage) -> String {
        let total = coverage.totalFolderCount
        if !coverage.isPartial {
            return "\(coverage.indexedFolderCount) of \(total) folders indexed"
        }
        if coverage.indexedFolderCount == 0
            && coverage.indexingFolderCount == 0
            && coverage.staleFolderCount == 0
            && coverage.notIndexedFolderCount > 0
            && coverage.activeJob == nil {
            return "Not indexed yet"
        }
        let summary = "Partial coverage: \(coverage.indexedFolderCount) of \(total) folders indexed"
        if let job = coverage.activeJob {
            switch job.status {
            case .running:
                return "\(summary), indexing in progress"
            case .queued:
                return "\(summary), indexing queued"
            case .interrupted:
                return "\(summary), indexing interrupted"
            case .completed:
                break
            }
        }
        if coverage.indexingFolderCount > 0 {
            return "\(summary), indexing in progress"
        }
        return summary
    }

    static func coverageDetails(_ coverage: IndexCoverage) -> String {
        "Indexed \(coverage.indexedFolderCount) · Indexing \(coverage.indexingFolderCount) · Stale \(coverage.staleFolderCount) · Not indexed \(coverage.notIndexedFolderCount) · Remaining \(coverage.remainingFolderCount)"
    }

    static func jobStatusText(_ job: IndexJob) -> String {
        switch job.status {
        case .queued:
            return "Indexing is queued."
        case .running:
            return "Indexing is running."
        case .interrupted:
            return "Indexing is paused. Resume to continue where it stopped."
        case .completed:
            return "Indexing is complete."
        }
    }

    static func failedFoldersText(count: Int) -> String {
        count == 1 ? "1 folder couldn't be read" : "\(count) folders couldn't be read"
    }

    static func failureText(_ failure: FolderFailure) -> String {
        switch failure {
        case .permissionDenied:
            return "No permission to open it"
        case .unreadable:
            return "Missing or damaged"
        case .timedOut:
            return "Took too long to answer"
        }
    }

    /// What VoiceOver reads for one folder in the list of failed folders.
    static func failedFolderLabel(_ folder: Folder) -> String {
        guard let failure = folder.failure else {
            return folder.path.displayPath
        }
        return "\(folder.path.displayPath). \(failureText(failure))."
    }

    static func nameConflictsText(count: Int) -> String {
        count == 1 ? "1 name exists in two spellings" : "\(count) names exist in two spellings"
    }

    /// Names the second spelling of a pair.
    static func otherNameText(_ conflict: NameConflict) -> String {
        "also “\(conflict.otherName)”" + identicalLookText(conflict)
    }

    /// Without this, a pair such as "é" and "e" plus an accent would look like
    /// the same name shown twice.
    private static func identicalLookText(_ conflict: NameConflict) -> String {
        conflict.looksIdentical ? ", which looks the same but is stored differently" : ""
    }

    /// What VoiceOver reads for one pair in the list of name conflicts.
    static func nameConflictLabel(_ conflict: NameConflict) -> String {
        let kind = switch conflict.kind {
        case .folder: "Folder"
        case .file: "File"
        }
        return "\(kind) \(conflict.path.displayPath). "
            + "Its other spelling is \(conflict.otherName)\(identicalLookText(conflict))."
    }

    static func volumeText(_ status: VolumeStatus) -> String {
        switch status.availability {
        case .available:
            return "Volume available"
        case .unavailable:
            return "Volume unavailable. Mount it in Finder, then choose Check Volume Again."
        }
    }

    static func folderStateText(_ folder: Folder) -> String {
        folder.isMissing ? "Missing" : folderStateText(folder.indexState)
    }

    static func folderStateText(_ state: IndexState) -> String {
        switch state {
        case .notIndexed:
            return "Not indexed"
        case .indexing:
            return "Indexing"
        case .indexed:
            return "Indexed"
        case .stale:
            return "Stale"
        }
    }

    static func mediaItemText(_ item: MediaItem) -> String {
        if item.isMissing {
            return "Missing"
        }
        switch item.kind {
        case .photo:
            return "Photo"
        case .video:
            return "Video"
        case .unsupported:
            return "Unsupported"
        }
    }
}

private struct StartupErrorView: View {
    let title: String
    let error: AppStartupError

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.title2.weight(.semibold))
            Text(error.userMessage)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 420)
        .padding(32)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(error.userMessage)")
    }
}

private struct AddRootFolderView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            Text("Add Root Folder")
                .font(.title2.weight(.semibold))
            Text("Choose the folder that holds your photo library. chidori indexes it in place and never changes your originals.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            Button("Choose Folder...") {
                Task { await model.addRootFolder() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.isAddingRootFolder)
            .accessibilityLabel("Choose Folder")
            .accessibilityHint("Opens the folder picker to choose the library root folder.")
            if model.isAddingRootFolder {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Adding root folder")
            }
            if let error = model.rootFolderError {
                Text(error.userMessage)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                    .accessibilityLabel(error.userMessage)
            }
        }
        .padding(32)
    }
}

private struct LibraryWorkspaceView: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    let error: AppModel.RootFolderActionError?

    var body: some View {
        VStack(spacing: 0) {
            LibrarySummaryPane(model: model, snapshot: snapshot, error: error)
            Divider()
            HSplitView {
                LibraryFolderListView(model: model)
                    .frame(minWidth: 210, idealWidth: 260, maxWidth: 340, maxHeight: .infinity)
                FolderContentsView(model: model, snapshot: snapshot)
                    .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct LibrarySummaryPane: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    let error: AppModel.RootFolderActionError?
    @State private var isConfirmingAbandon = false

    private var volumeAvailable: Bool {
        snapshot.volumeStatus?.availability != .unavailable
    }

    private var actionsDisabled: Bool {
        model.isIndexing
            || model.isRescanning
            || model.isChoosingIndexFolders
            || model.isAddingRootFolder
            || !volumeAvailable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(snapshot.rootFolder?.path.displayPath ?? "Library")
                    .font(.title2.weight(.semibold))
                if let status = snapshot.volumeStatus {
                    Text(LibrarySummaryText.volumeText(status))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if let coverage = snapshot.coverage {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Index Coverage")
                        .font(.headline)
                    Text(LibrarySummaryText.coverageText(coverage))
                        .font(.callout)
                        .monospacedDigit()
                    Text(LibrarySummaryText.coverageDetails(coverage))
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(LibrarySummaryText.coverageDetails(coverage))
                    if let job = coverage.activeJob {
                        if model.isIndexing {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                    .accessibilityLabel("Indexing in progress")
                                Text("Indexing is running.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(LibrarySummaryText.jobStatusText(job))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 560, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: Rectangle())
                .overlay(Rectangle().strokeBorder(.separator, lineWidth: 1))
                .accessibilityElement(children: .contain)

                if !coverage.failedFolders.isEmpty || !coverage.nameConflicts.isEmpty {
                    // Side by side, because the pane doesn't scroll and must
                    // leave room for the browser below it.
                    HStack(alignment: .top, spacing: 24) {
                        if !coverage.failedFolders.isEmpty {
                            FailedFoldersView(
                                folders: coverage.failedFolders,
                                retry: coverage.activeJob == nil
                                    ? { Task { await model.retryFailedFolders() } }
                                    : nil,
                                isRetryDisabled: actionsDisabled
                            )
                        }
                        if !coverage.nameConflicts.isEmpty {
                            NameConflictsView(conflicts: coverage.nameConflicts)
                        }
                    }
                }

                controls(for: coverage)
            }

            if let error {
                Text(error.userMessage)
                    .font(.callout)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: 560, alignment: .leading)
                    .accessibilityLabel(error.userMessage)
            }
            if let indexingError = model.indexingError {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(indexingError.userMessage)
                        .font(.callout)
                        .multilineTextAlignment(.leading)
                        .accessibilityLabel(indexingError.userMessage)
                    Button("Dismiss") {
                        model.dismissIndexingError()
                    }
                    // `.cancelAction` is the Escape key. Tab reaches buttons
                    // only when Keyboard Navigation is on in System Settings.
                    .keyboardShortcut(.cancelAction)
                    .help("Dismiss this message (Esc)")
                    .accessibilityLabel("Dismiss Indexing Message")
                }
                .frame(maxWidth: 560, alignment: .leading)
            }
            if let rescanError = model.rescanError {
                Text(rescanError.userMessage)
                    .font(.callout)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: 560, alignment: .leading)
                    .accessibilityLabel(rescanError.userMessage)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(24)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func controls(for coverage: IndexCoverage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isIndexing {
                Button("Pause Indexing") {
                    model.cancelIndexing()
                }
                .controlSize(.large)
                .accessibilityLabel("Pause Indexing")
                .accessibilityHint("Stops indexing so that you can resume it later.")
            } else if model.isRescanning {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Checking folders for changes")
                    Text("Checking folders for changes.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else if let job = coverage.activeJob {
                Button("Resume Indexing") {
                    Task { await model.resumeIndexing() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(actionsDisabled)
                .accessibilityLabel("Resume Indexing")
                .accessibilityHint("Continues the queued or paused index job without changing its scope.")
                // Works without the volume too, because it only changes the
                // catalog.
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
                .controlSize(.large)
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .help("Stop for good and keep what is already indexed (⇧⌘⌫)")
                .accessibilityLabel("Abandon Indexing")
                .accessibilityHint("Removes the queued or paused index job so that you can index other folders. What is already indexed stays.")
                if job.status == .running {
                    Text("A previous indexing run did not finish cleanly. Resume recovers it safely.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                let remaining = coverage.notIndexedFolderCount + coverage.staleFolderCount
                if coverage.indexedFolderCount == 0 && remaining > 0 {
                    Button("Index Everything") {
                        Task { await model.indexEverything() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(actionsDisabled)
                    .accessibilityLabel("Index Everything")
                    .accessibilityHint("Indexes the whole root folder and its subfolders.")
                } else if remaining > 0 {
                    Button("Index Remaining") {
                        Task { await model.indexRemaining() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(actionsDisabled)
                    .accessibilityLabel("Index Remaining")
                    .accessibilityHint("Indexes only folders that are not indexed or are stale.")
                    Button("Index Everything") {
                        Task { await model.indexEverything() }
                    }
                    .controlSize(.large)
                    .disabled(actionsDisabled)
                    .accessibilityLabel("Index Everything")
                    .accessibilityHint("Reindexes every known folder from the root.")
                } else {
                    Button("Reindex Everything") {
                        Task { await model.indexEverything() }
                    }
                    .controlSize(.large)
                    .disabled(actionsDisabled)
                    .accessibilityLabel("Reindex Everything")
                    .accessibilityHint("Reindexes every known folder from the root.")
                }
                Button("Choose Folders...") {
                    Task { await model.chooseFoldersToIndex() }
                }
                .controlSize(.large)
                .disabled(actionsDisabled)
                .accessibilityLabel("Choose Folders")
                .accessibilityHint("Choose one or more folders inside the root folder to index first.")
                if coverage.indexedFolderCount > 0 {
                    Button("Check for Changes") {
                        Task { await model.rescanIndexedFolders(policy: .scheduled) }
                    }
                    .controlSize(.large)
                    .disabled(actionsDisabled)
                    .accessibilityLabel("Check for Changes")
                    .accessibilityHint("Rescans indexed folders for files added, changed, renamed or removed outside chidori.")
                }
            }
            if !volumeAvailable && !model.isIndexing {
                Text("Mount the volume in Finder before indexing.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Check Volume Again") {
                    Task { await model.refreshLibrary() }
                }
                .controlSize(.large)
                .accessibilityLabel("Check Volume Again")
                .accessibilityHint("Reloads whether the root volume is mounted.")
            }
        }
    }
}

#if DEBUG
#Preview("Library workspace") {
    AppShellView(model: PreviewFixtures.makeModel())
}

#Preview("Add root folder") {
    AppShellView(model: PreviewFixtures.makeNoRootModel())
}

#Preview("Startup failure") {
    AppShellView(model: PreviewFixtures.makeStartupFailureModel())
}

#Preview("Library read failure") {
    AppShellView(model: PreviewFixtures.makeLibraryFailureModel())
}

#Preview("Indexing in progress") {
    AppShellView(model: PreviewFixtures.makeIndexingModel())
}

#Preview("Indexing stopped by a disconnect") {
    AppShellView(model: PreviewFixtures.makeDisconnectedModel())
}

#Preview("Folders that couldn't be read") {
    AppShellView(model: PreviewFixtures.makeFailedFoldersModel())
}

#Preview("Failed folders and name conflicts") {
    AppShellView(
        model: PreviewFixtures.makeFailedFoldersModel(nameConflicts: PreviewFixtures.nameConflicts())
    )
}
#endif
