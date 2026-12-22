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
        // Room for a full row of thumbnails, also in a folder that says why it
        // couldn't be read while the status bar shows a problem.
        .frame(minWidth: 720, minHeight: 500)
        .task { await model.start() }
        .task { await model.runScheduledRescans() }
        .task { await model.runScheduledCatalogBackups() }
        .onChange(of: model.rootFolderError) { _, error in
            announce(error?.userMessage)
        }
        .onChange(of: model.indexingError) { _, error in
            announce(error?.userMessage)
        }
        .onChange(of: model.isIndexing) { _, isIndexing in
            announce(LibrarySummaryText.indexingAnnouncement(
                isIndexing: isIndexing,
                finished: model.finishedIndexing,
                hasError: model.indexingError != nil,
                job: model.currentSnapshot?.coverage?.activeJob?.status
            ))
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
        .onChange(of: model.backupFolderError) { _, error in
            announce(error?.userMessage)
        }
        .onChange(of: model.catalogBackupNotice) { _, notice in
            announce(notice)
        }
        .onChange(of: model.folderListingError) { _, error in
            announce(error?.userMessage)
        }
        .onChange(of: model.browserError) { _, error in
            announce(error?.userMessage)
        }
        .onChange(of: model.sortError) { _, error in
            announce(error?.userMessage)
        }
        .onChange(of: model.showsShuffleProgress) { _, isShuffling in
            // An error has its own announcement.
            if isShuffling || model.sortError == nil {
                announce(isShuffling ? ShuffleText.progress : ShuffleText.progressEnded)
            }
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
    /// Measures what the user chose to index, not the whole library, because it
    /// is indexed in groups of folders (decision 0015).
    static func coverageText(_ coverage: IndexCoverage) -> String {
        let chosen = coverage.chosenFolderCount
        if coverage.isComplete {
            return "Everything you chose is indexed (\(foldersText(chosen)))"
        }
        // With a job, all its folders can still have gone missing.
        guard chosen > 0 || coverage.activeJob != nil else {
            return "Not indexed yet"
        }
        let summary = chosen == 0
            ? "The folders you chose are missing"
            : "\(coverage.chosenIndexedFolderCount.formatted()) of \(chosen.formatted()) chosen "
                + "\(chosen == 1 ? "folder" : "folders") indexed"
        switch coverage.activeJob?.status {
        case .running:
            return "\(summary), indexing in progress"
        case .queued:
            return "\(summary), indexing queued"
        case .interrupted:
            return "\(summary), indexing paused"
        case .completed, nil:
            break
        }
        if coverage.indexingFolderCount > 0 {
            return "\(summary), indexing in progress"
        }
        // Folders that couldn't be read have their own line below the status.
        return coverage.chosenStaleFolderCount > 0
            ? "\(summary), \(coverage.chosenStaleFolderCount.formatted()) stale"
            : summary
    }

    static func coverageDetails(_ coverage: IndexCoverage) -> String {
        "Indexed \(coverage.indexedFolderCount) · Indexing \(coverage.indexingFolderCount) · Stale \(coverage.staleFolderCount) · Not indexed \(coverage.notIndexedFolderCount) · Remaining \(coverage.remainingFolderCount)"
    }

    /// A resumed job counts only what an earlier run left.
    static func progressText(_ progress: IndexProgress) -> String {
        let start = progress.isResumed ? "Indexing the rest" : "Indexing"
        return "\(start): \(progress.finishedFolderCount.formatted()) of "
            + "\(foldersText(progress.foundFolderCount)) done, "
            + "\(mediaText(progress.mediaCount)) so far"
    }

    static func finishedText(_ report: IndexingReport) -> String {
        let media = report.photoAndVideoCount == 0
            ? "without photos or videos"
            : "with \(mediaText(report.photoAndVideoCount))"
        let start = report.isResumed ? "Indexing is done. Since you resumed" : "Indexing is done"
        return "\(start): \(foldersText(report.processedFolderCount)) \(media)."
    }

    /// `formatted()` groups digits the way this Mac's region does.
    private static func foldersText(_ count: Int) -> String {
        count == 1 ? "1 folder" : "\(count.formatted()) folders"
    }

    private static func mediaText(_ count: Int) -> String {
        count == 1 ? "1 photo or video" : "\(count.formatted()) photos and videos"
    }

    /// What VoiceOver says when indexing starts or ends, or nil for nothing.
    /// `job` is the job that is left after indexing ended.
    static func indexingAnnouncement(
        isIndexing: Bool,
        finished: IndexingReport?,
        hasError: Bool,
        job: IndexJobStatus?
    ) -> String? {
        if isIndexing {
            return "Indexing started"
        }
        if let finished {
            return finishedText(finished)
        }
        // Errors have their own announcement.
        guard !hasError else {
            return nil
        }
        switch job {
        case .interrupted: return "Indexing paused"
        case .queued: return "Indexing queued"
        case .running, .completed, nil: return nil
        }
    }

    /// Shown instead of the contents of a folder that isn't indexed.
    static func notIndexedText(isRoot: Bool, showsSubfolders: Bool = false) -> String {
        if showsSubfolders {
            return "This folder isn't indexed yet. You see the photos of its indexed subfolders."
        }
        return isRoot
            ? "Not indexed yet. Choose folders to index. The first one opens here, and its photos appear as they are indexed."
            : "Not indexed yet. Index this folder to see its photos."
    }

    /// One line for the folders and names that need attention, or nil when there
    /// are none. The details list them.
    static func problemsText(_ coverage: IndexCoverage) -> String? {
        var problems: [String] = []
        if !coverage.failedFolders.isEmpty {
            problems.append(failedFoldersText(count: coverage.failedFolders.count))
        }
        if !coverage.nameConflicts.isEmpty {
            problems.append(nameConflictsText(count: coverage.nameConflicts.count))
        }
        return problems.isEmpty ? nil : problems.joined(separator: " · ")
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

    /// Why a folder's button is disabled while a job is active.
    static func waitForJobText(isIndexing: Bool, hasFailed: Bool) -> String {
        if isIndexing {
            let action = hasFailed ? "Try this folder again" : "Index this folder"
            return "Indexing is in progress. \(action) after the active job finishes."
        }
        let action = hasFailed ? "trying this folder again" : "indexing this folder"
        return "Finish or abandon the active index job before \(action)."
    }

    /// Shown in a folder that couldn't be read.
    static func failureNotice(_ failure: FolderFailure, showsItems: Bool) -> String {
        let notice = switch failure {
        case .permissionDenied:
            "chidori has no permission to open this folder. Change its permissions on the NAS, then try again."
        case .unreadable:
            "This folder couldn't be read. It may have been moved, renamed or damaged. Check it on the NAS, then try again."
        case .timedOut:
            "This folder took too long to answer. Wait until the NAS is less busy, then try again."
        }
        return showsItems ? "\(notice) The photos below were indexed earlier." : notice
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

    static func volumeText(_ availability: VolumeAvailability) -> String {
        switch availability {
        case .available:
            return "Volume available"
        case .unavailable:
            return "Volume unavailable. Mount it in Finder, then choose Check Volume Again."
        }
    }

    static func folderStateText(_ folder: Folder) -> String {
        if folder.isMissing {
            return "Missing"
        }
        return folder.failure == nil ? folderStateText(folder.indexState) : "Couldn't be read"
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
            Button("Choose Folder…") {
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
            LibraryStatusBar(model: model, snapshot: snapshot, error: error)
            Divider()
            HSplitView {
                LibraryFolderListView(model: model)
                    .frame(minWidth: 210, maxWidth: 340, maxHeight: .infinity)
                    .background(SplitPaneOpeningWidth(width: 260))
                FolderContentsView(model: model, snapshot: snapshot)
                    // Room for the widest titles of its controls.
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    // Gets all the space that a larger window adds. Without it,
                    // both panes would share that space, and the folder pane
                    // would lose the width that the user gave it.
                    .layoutPriority(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Opens the first pane of the `HSplitView` around it at a width.
///
/// `HSplitView` ignores a pane's `idealWidth`: it shares its space evenly within
/// the panes' limits, or gives it to the one with the higher layout priority. So
/// a pane opens at its maximum or minimum. SwiftUI has no way to set the width,
/// but `HSplitView` is an AppKit `NSSplitView`, which has one. If a later macOS
/// changes that, the pane opens at its minimum and can still be resized.
private struct SplitPaneOpeningWidth: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context: Context) -> OpeningWidthView {
        OpeningWidthView(width: width)
    }

    func updateNSView(_ view: OpeningWidthView, context: Context) {}

    /// An invisible view behind the pane that looks for the split view.
    final class OpeningWidthView: NSView {
        private let width: CGFloat
        private var isDone = false

        init(width: CGFloat) {
            self.width = width
            super.init(frame: .zero)
        }

        // `NSView` requires it for views that come from a storyboard.
        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        /// AppKit calls this once the view has its size, before it is drawn.
        override func layout() {
            super.layout()
            guard !isDone else {
                return
            }
            var ancestor = superview
            while let view = ancestor, !(view is NSSplitView) {
                ancestor = view.superview
            }
            guard let splitView = ancestor as? NSSplitView, splitView.bounds.width > 0 else {
                return
            }
            // Only once: afterwards the width is the user's.
            isDone = true
            splitView.setPosition(width, ofDividerAt: 0)
        }
    }
}

#if DEBUG
#Preview("Nothing indexed") {
    AppShellView(model: PreviewFixtures.makeNotIndexedModel())
}

#Preview("Volume not mounted") {
    AppShellView(model: PreviewFixtures.makeNotIndexedModel(volume: .unavailable))
}

#Preview("Library workspace") {
    AppShellView(model: PreviewFixtures.makeModel())
}

#Preview("Smallest window", traits: .fixedLayout(width: 720, height: 500)) {
    AppShellView(model: PreviewFixtures.makeModel())
}

#Preview("Smallest window with a problem", traits: .fixedLayout(width: 720, height: 500)) {
    AppShellView(model: PreviewFixtures.makeFailedFoldersModel())
}

#Preview("Smallest window with nothing selected", traits: .fixedLayout(width: 720, height: 500)) {
    let model = PreviewFixtures.makeModel()
    model.selectedItemID = nil
    return AppShellView(model: model)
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
