import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Everything the window has to say about problems, errors, the open folder and
/// a running shuffle, in one matte area below the toolbar. Each message has a
/// line of its own. Without messages, the area takes no space.
struct LibraryMessages: View {
    let model: AppModel
    let snapshot: LibrarySnapshot

    var body: some View {
        // `Group(subviews:)` resolves the messages first, so that it can tell
        // whether there are any.
        Group(subviews: messages) { messages in
            if !messages.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(messages) { $0 }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Messages")
                Divider()
            }
        }
    }

    private var volume: VolumeAvailability {
        snapshot.volumeStatus?.availability ?? .available
    }

    /// Escape dismisses a message, because Tab reaches buttons only when Keyboard
    /// Navigation is on in System Settings. With several messages, SwiftUI presses
    /// the first button in the window. So while a shuffle can be canceled, Escape
    /// has to be only for that.
    private func dismissButton(
        _ accessibilityLabel: String, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button("Dismiss", action: action)
            .keyboardShortcut(model.showsShuffleProgress ? nil : .cancelAction)
            .help(model.showsShuffleProgress ? "Dismiss this message" : "Dismiss this message (Esc)")
            .accessibilityLabel(accessibilityLabel)
    }

    @ViewBuilder
    private var messages: some View {
        libraryMessages
        errors
        if model.showsShuffleProgress, model.openContents != nil {
            ShuffleProgressView(model: model)
        }
        if let contents = model.openContents {
            FolderNotices(model: model, snapshot: snapshot, contents: contents)
        }
    }

    /// About the index, the volume and the backups.
    @ViewBuilder
    private var libraryMessages: some View {
        if let problems = snapshot.coverage.flatMap(LibrarySummaryText.problemsText) {
            LibraryMessage(text: problems) {
                if model.libraryStatus?.offersRetry == true {
                    LibraryStatusButton(model: model, control: .retryFailed)
                }
            }
        }
        if let report = model.finishedIndexing {
            LibraryMessage(
                text: LibrarySummaryText.finishedText(report),
                symbol: "checkmark.circle"
            ) {
                dismissButton("Dismiss Indexing Message") { model.dismissFinishedIndexing() }
            }
        }
        if let error = model.rootFolderError {
            LibraryMessage(text: error.userMessage)
        }
        // What to do about it. The toolbar only has room to say that it is missing.
        if volume == .unavailable, let status = model.libraryStatus {
            LibraryMessage(text: status.text, symbol: "externaldrive.badge.xmark")
        }
        if let error = model.indexingError,
           !(error == .volumeUnavailable && volume == .unavailable) {
            LibraryMessage(text: error.userMessage) {
                dismissButton("Dismiss Indexing Message") { model.dismissIndexingError() }
            }
        }
        if let error = model.rescanError,
           !(error == .volumeUnavailable && volume == .unavailable) {
            LibraryMessage(text: error.userMessage)
        }
        if let error = model.backupFolderError {
            LibraryMessage(text: error.userMessage) {
                ChooseBackupFolderButton(model: model)
            }
        }
        if let notice = model.catalogBackupNotice {
            LibraryMessage(text: notice) {
                CatalogBackupNoticeButtons(model: model)
            }
        }
    }

    /// About what the user just did with folders and photos.
    @ViewBuilder
    private var errors: some View {
        if let error = model.folderListingError {
            LibraryMessage(text: error.userMessage) {
                dismissButton("Dismiss Folder Message") { model.dismissFolderListingError() }
            }
        }
        // Without an open folder, its place says so.
        if let error = model.browserError, model.openContents != nil {
            LibraryMessage(text: error.userMessage)
        }
        if let error = model.labelError {
            LibraryMessage(text: error.userMessage)
        }
        if let error = model.sortError {
            LibraryMessage(text: error.userMessage)
        }
        if let message = model.mediaActionMessage {
            LibraryMessage(text: message) {
                dismissButton("Dismiss Photo Message") { model.dismissMediaActionError() }
            }
        }
    }
}

/// What the open folder's state means for the photos below.
private struct FolderNotices: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    let contents: OpenFolderContents

    var body: some View {
        let folder = contents.folder
        if folder.isMissing {
            LibraryMessage(text: LibrarySummaryText.missingFolderText)
        } else {
            if let failure = folder.failure {
                LibraryMessage(text: LibrarySummaryText.failureNotice(
                    failure, showsItems: !contents.snapshot.isEmpty
                )) {
                    tryAgainButton(folder)
                }
            } else if let notice {
                LibraryMessage(text: notice, symbol: "info.circle")
            }
            if let waitText {
                LibraryMessage(text: waitText, symbol: "clock")
            }
        }
    }

    private func tryAgainButton(_ folder: Folder) -> some View {
        Button("Try Again") {
            Task { await model.retryFolder(folder.id) }
        }
        // It starts a job, like indexing the folder.
        .disabled(!model.canPerform(.start(.indexFolders(FoldersToIndex(
            ids: [folder.id], hasUnfinished: true
        )))))
        .accessibilityLabel("Try Again to Read \(folder.displayName)")
        .accessibilityHint("Indexes this folder and what was skipped inside it.")
    }

    private var notice: String? {
        let folder = contents.folder
        return switch folder.indexState {
        case .notIndexed:
            LibrarySummaryText.notIndexedText(
                isRoot: folder.isRoot,
                showsSubfolders: FolderContentsView.showsOnlySubfolders(contents)
            )
        case .stale:
            LibrarySummaryText.staleText(wasFinished: folder.lastCheckedAt != nil)
        case .indexing:
            "Indexing. Partial results are shown and update while indexing continues."
        case .indexed:
            nil
        }
    }

    /// Why the folder can't be indexed right now, if it needs to be.
    private var waitText: String? {
        guard let coverage = snapshot.coverage,
              contents.folder.failure != nil || [.notIndexed, .stale].contains(contents.folder.indexState),
              coverage.hasUserJob || (coverage.hasActiveJob && model.isIndexing) else {
            return nil
        }
        return LibrarySummaryText.waitForJobText(
            isIndexing: model.isIndexing,
            hasFailed: contents.folder.failure != nil
        )
    }
}

/// One message, with optional buttons that deal with it.
private struct LibraryMessage<Actions: View>: View {
    let text: String
    let symbol: String
    let actions: Actions

    /// `@ViewBuilder` lets the caller list views in a closure, or none.
    init(
        text: String,
        symbol: String = "exclamationmark.triangle",
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.text = text
        self.symbol = symbol
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .accessibilityHidden(true)
                // The texts start at the same place, whatever the symbol.
                .frame(width: 18)
            // The buttons are beside the text, or below it where they would leave
            // it too little width.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    message
                        // Only counts for the choice between the two.
                        .frame(idealWidth: 240)
                    actions
                }
                VStack(alignment: .leading, spacing: 6) {
                    message
                    HStack(spacing: 8) { actions }
                }
            }
            .controlSize(.small)
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
    }

    private var message: some View {
        Text(text)
            .monospacedDigit()
            // Wraps onto more lines instead of being cut off.
            .fixedSize(horizontal: false, vertical: true)
    }
}

#if DEBUG
#Preview("Problems and a finished job") {
    let model = PreviewFixtures.makeFailedFoldersModel(nameConflicts: PreviewFixtures.nameConflicts())
    model.finishedIndexing = IndexingReport(
        jobID: 1,
        processedFolderCount: 40,
        indexedMediaCount: 52_400,
        photoAndVideoCount: 52_310
    )
    return LibraryMessages(model: model, snapshot: model.currentSnapshot ?? PreviewFixtures.snapshot())
        .frame(width: 460)
}

#Preview("Errors") {
    LibraryMessages(model: PreviewFixtures.makeErrorModel(), snapshot: PreviewFixtures.snapshot())
        .frame(width: 720)
}

#Preview("Backup messages") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = PreviewFixtures.overdueCatalogBackupStatus
    model.backupFolderError = .notOnNAS
    return LibraryMessages(model: model, snapshot: PreviewFixtures.snapshot())
        .frame(width: 720)
}

#Preview("Folder that couldn't be read") {
    LibraryMessages(
        model: PreviewFixtures.makeFailedFoldersModel(selection: .archive, failure: .permissionDenied),
        snapshot: PreviewFixtures.snapshot()
    )
    .frame(width: 460)
}
#endif
