import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Everything the window has to say about problems, errors, the open folder and
/// an order that takes a while, in one matte area below the window's toolbar. Each
/// message has a line of its own, the most important kind first (`MessageKind`). Without
/// messages, the area takes no space, and many of them scroll inside it. The filter row
/// follows below them.
///
/// Both lie over the grid, so that no photo moves when they come or go
/// (`FolderContentsView`).
struct LibraryMessages: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    /// The photos keep the rest of the window.
    var maxHeight: CGFloat = .infinity
    var showsFilterRow = false
    /// Whether they slide out from under the window's toolbar. Not above a large photo,
    /// which makes room for them at once.
    var isAnimated = false

    /// How much of the height beside the sidebar the messages may take: 40 percent, or
    /// less in a low window, so that a full row of thumbnails stays in view. The area
    /// itself needs two more points, one above and one for the line below.
    static func maxHeight(in height: CGFloat) -> CGFloat {
        max(0, min(height * 0.4, height - ThumbnailGridMetrics.fullRowHeight - 2))
    }

    /// The message whose button has the keyboard focus, or the filter row.
    @FocusState private var focusedPart: AnyHashable?
    private static let filterRow = AnyHashable("filter row")
    private static let allMessages = "all messages"

    var body: some View {
        // `Group(subviews:)` resolves the messages first, so that it can tell
        // whether there are any.
        Group(subviews: messages) { unsorted in
            // Within a kind they stay in the order in which they are written below.
            let messages = unsorted.sorted { Self.place(of: $0) < Self.place(of: $1) }
            let parts = messages.map { AnyHashable($0.id) } + (showsFilterRow ? [Self.filterRow] : [])
            VStack(spacing: 0) {
                if !messages.isEmpty {
                    area(messages)
                        .lyingOverPhotos(isAnimated: isAnimated)
                        // The filter row comes out from under it.
                        .zIndex(1)
                }
                if showsFilterRow {
                    FilterBar(model: model)
                        .focused($focusedPart, equals: Self.filterRow)
                        .lyingOverPhotos(isAnimated: isAnimated)
                }
            }
            .modifier(MotionOverPhotos(parts: parts, isOn: isAnimated))
            // SwiftUI would give the keyboard to whatever comes next, such as the filmstrip.
            // The photos are what the user goes on with.
            .onChange(of: parts) { _, parts in
                if let focusedPart, !parts.contains(focusedPart) {
                    model.panels?.barWithKeyboardDidHide()
                }
            }
        }
    }

    private static func place(of message: Subview) -> Int {
        message.containerValues.messageKind?.rawValue ?? MessageKind.allCases.count
    }

    private func area(_ messages: [Subview]) -> some View {
        let danger = messages.first { $0.containerValues.messageKind == .danger }?.id
        return VStack(spacing: 0) {
            ScrollViewReader { scrolling in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(messages) { message in
                            message
                                .focused($focusedPart, equals: AnyHashable(message.id))
                                .transition(isAnimated ? .fadingOverPhotos : .identity)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .id(Self.allMessages)
                }
                // SwiftUI moves the focus to a button that is out of view, but
                // doesn't scroll to it.
                .onChange(of: focusedPart) { _, id in
                    if let id = id?.base as? Subview.ID {
                        scrolling.scrollTo(id)
                    }
                }
                // A new one is above the messages that the user scrolled to.
                .onChange(of: danger) { _, id in
                    if id != nil {
                        scrolling.scrollTo(Self.allMessages, anchor: .top)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            // Shows for a moment that there is more, also for a new message.
            .scrollIndicatorsFlash(onAppear: true)
            .scrollIndicatorsFlash(trigger: messages.count)
            // A scroll view takes all the height it is offered. `fixedSize`
            // offers none in particular, so it asks for that of its content.
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            // A scroll view that touches the toolbar goes on under it. Then the
            // messages would shine through the title.
            .padding(.top, 1)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Messages")
            Divider()
        }
    }

    private var volume: VolumeAvailability {
        snapshot.volumeStatus?.availability ?? .available
    }

    /// Escape dismisses a message, because Tab reaches buttons only when Keyboard
    /// Navigation is on in System Settings. With several messages, SwiftUI presses
    /// the first button in the window. So while an order can be canceled, Escape
    /// has to be only for that. In Loupe view it goes back to the grid first.
    private func dismissButton(
        _ accessibilityLabel: String, action: @escaping @MainActor () -> Void
    ) -> some View {
        let hasEscape = model.orderProgress == nil && model.loupe == nil
        return Button("Dismiss", action: action)
            .keyboardShortcut(hasEscape ? .cancelAction : nil)
            .help(hasEscape ? "Dismiss this message (Esc)" : "Dismiss this message")
            .accessibilityLabel(accessibilityLabel)
    }

    @ViewBuilder
    private var messages: some View {
        libraryMessages
        errors
        if let progress = model.orderProgress, model.openContents != nil {
            // It has a spinner in place of the symbol.
            OrderProgressView(model: model, progress: progress)
                .containerValue(\.messageKind, .waiting)
        }
        if let contents = model.shownContents, let folder = contents.folder {
            FolderNotices(model: model, snapshot: snapshot, contents: contents, folder: folder)
        }
        if model.filterMayLackPhotos {
            LibraryMessage(.note, FilterText.mayLackPhotos)
        }
    }

    /// About the index, the volume and the backups.
    @ViewBuilder
    private var libraryMessages: some View {
        if let problems = snapshot.coverage.flatMap(LibrarySummaryText.problemsText) {
            LibraryMessage(.problem, problems) {
                if volume != .unavailable, model.libraryStatus?.offersRetry == true {
                    LibraryStatusButton(model: model, control: .retryFailed, shortTitle: "Retry")
                }
                // They list what the message only counts.
                Button("Show Details") { model.problems.showDetails() }
                    .accessibilityHint("Lists the folders and names, and what to do about them.")
            }
        }
        if let report = model.finishedIndexing {
            LibraryMessage(.done, LibrarySummaryText.finishedText(report)) {
                switch report.indexed?.left {
                case .folders:
                    LibraryStatusButton(model: model, control: .start(.chooseFolders))
                case .onlyDirectlyInRoot:
                    LibraryStatusButton(model: model, control: .start(.indexRemaining))
                case .nothing, .onlyProblems, nil:
                    EmptyView()
                }
                dismissButton("Dismiss Indexing Message") { model.dismissFinishedIndexing() }
            }
        }
        if let error = model.rootFolderError {
            LibraryMessage(error.kind, error.userMessage) {
                dismissButton("Dismiss Root Folder Message") { model.rootFolderError = nil }
            }
        }
        // What to do about it. The toolbar only has room to say that it is missing.
        if volume == .unavailable, let status = model.libraryStatus {
            LibraryMessage(.volumeAway, status.text) {
                LibraryStatusButton(model: model, control: .checkVolume)
            }
        }
        if let error = model.indexingError,
           !(error == .volumeUnavailable && volume == .unavailable) {
            LibraryMessage(error.kind, error.userMessage) {
                dismissButton("Dismiss Indexing Message") { model.dismissIndexingError() }
            }
        }
        if let error = model.rescanError,
           !(error == .volumeUnavailable && volume == .unavailable) {
            LibraryMessage(.problem, error.userMessage) {
                dismissButton("Dismiss Check Message") { model.dismissRescanError() }
            }
        }
        if let error = model.backupFolderError {
            LibraryMessage(.problem, error.userMessage) {
                ChooseBackupFolderButton(model: model)
            }
        }
        if let notice = model.catalogBackupNotice {
            // Without Dismiss: it stays as long as it is true.
            LibraryMessage(model.isCatalogDamaged ? .danger : .problem, notice) {
                CatalogBackupNoticeButtons(model: model)
            }
        }
    }

    /// About what the user just did with folders and photos.
    @ViewBuilder
    private var errors: some View {
        if let error = model.folderListingError {
            LibraryMessage(.problem, error.userMessage) {
                dismissButton("Dismiss Folder Message") { model.dismissFolderListingError() }
            }
        }
        // Without an open folder, its place says so.
        if let error = model.browserError, model.shownContents != nil {
            LibraryMessage(.problem, error.userMessage) {
                switch error {
                case .loadFailed:
                    LoadFolderAgainButton(model: model)
                case .folderNotFound:
                    dismissButton("Dismiss Folder Message") { model.browserError = nil }
                }
            }
        }
        if let error = model.folderLabelError {
            LibraryMessage(.problem, error.userMessage) {
                dismissButton("Dismiss Folder Label Message") { model.folderLabelError = nil }
            }
        }
        if let error = model.labelError {
            LibraryMessage(.problem, error.userMessage) {
                dismissButton("Dismiss Label Message") { model.labelError = nil }
            }
        }
        ForEach(ChidoriDomain.Label.allCases, id: \.self) { label in
            if let problem = model.labelNaming.problem(with: label) {
                LibraryMessage(.problem, problem) {
                    dismissButton("Dismiss Label Name Message") { model.labelNaming.forgetRefused(label) }
                }
            }
        }
        if let error = model.ratingError {
            LibraryMessage(.problem, error.userMessage) {
                dismissButton("Dismiss Rating Message") { model.ratingError = nil }
            }
        }
        if let error = model.keywordError {
            LibraryMessage(.problem, error.userMessage) {
                dismissButton("Dismiss Keyword Message") { model.keywordError = nil }
            }
        }
        if let notice = model.keywordNotice {
            LibraryMessage(notice.kind, notice.text) {
                // An error about another keyword can stand beside it.
                dismissButton("Dismiss Keyword Change Message") { model.keywordNotice = nil }
            }
        }
        if let error = model.collections.error {
            LibraryMessage(.problem, error.userMessage) {
                if case .couldNotBeOpened(_, let id) = error {
                    Button("Try Again") { Task { await model.openCollection(id) } }
                        .accessibilityLabel("Try Again to Open the Smart Collection")
                }
                if case .couldNotCompare = error {
                    Button("Try Again") { model.compareCollectionAgain() }
                        .accessibilityLabel("Try Again to Compare the Smart Collection")
                }
                dismissButton("Dismiss Smart Collection Message") { model.collections.error = nil }
            }
        }
        if let report = model.undoReport, report.isShown {
            LibraryMessage(report.kind, report.text) {
                dismissButton("Dismiss Undo Message") { model.undoReport = nil }
            }
        }
        if let error = model.sortError {
            LibraryMessage(.problem, error.userMessage) {
                dismissButton("Dismiss Sort Message") { model.sortError = nil }
            }
        }
        if let message = model.mediaActionMessage {
            LibraryMessage(.problem, message) {
                dismissButton("Dismiss Photo Message") { model.dismissMediaActionError() }
            }
        }
        if let text = model.filterFailureText {
            LibraryMessage(.problem, text) {
                Button("Try Again") { model.tryFilterAgain() }
                    .accessibilityLabel("Try Again to Filter the Photos")
                dismissButton("Dismiss Filter Message") { model.filtering.failed = nil }
            }
        }
    }
}

private extension View {
    /// Matte, so that text can be read over any photo, and no click goes through to one.
    func lyingOverPhotos(isAnimated: Bool) -> some View {
        background(Color(nsColor: .windowBackgroundColor), ignoresSafeAreaEdges: [])
            .transition(isAnimated ? .slidingOverPhotos : .identity)
    }
}

extension AnyTransition {
    /// From under what is above it, or a fade with Reduce Motion.
    @MainActor static var slidingOverPhotos: AnyTransition {
        Motion.isReduced() ? fadingOverPhotos : AnyTransition(SlideFromAbove())
    }

    @MainActor fileprivate static var fadingOverPhotos: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(Motion.overPhotos(isLeaving: false)),
            removal: .opacity.animation(Motion.overPhotos(isLeaving: true)))
    }
}

/// Like `.move(edge: .top)`, but only what is drawn moves. A scroll view that really is
/// under the window's toolbar would put its text below that.
private struct SlideFromAbove: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.visualEffect { content, geometry in
            content.offset(y: phase.isIdentity ? 0 : -geometry.size.height)
        }
    }
}

/// Animates messages and the filter row as they come and go. Only they move: whoever makes
/// room for them does so at once. If one goes at the moment when another comes, both take the
/// shorter time.
private struct MotionOverPhotos: ViewModifier {
    /// What there is now, from top to bottom.
    let parts: [AnyHashable]
    let isOn: Bool
    /// What there was before.
    @State private var before: [AnyHashable] = []

    func body(content: Content) -> some View {
        content
            .animation(
                isOn && !Motion.isReduced() ? Motion.overPhotos(isLeaving: !before.allSatisfy(parts.contains)) : nil,
                value: parts)
            .onChange(of: parts, initial: true) { before = parts }
            // They come from behind the window's toolbar, whose title has no background.
            .clipShape(BelowUpperEdge())
    }
}

/// Everything below the upper edge of a view, also what has just left the view and is
/// still on its way.
struct BelowUpperEdge: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 10_000))
    }
}

/// Loads the folder again that couldn't be loaded.
struct LoadFolderAgainButton: View {
    let model: AppModel

    var body: some View {
        Button("Try Again") {
            Task { await model.loadFailedFolderAgain() }
        }
        .accessibilityLabel("Try Again to Load the Folder")
    }
}

/// What the open folder's state means for the photos below.
private struct FolderNotices: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    let contents: OpenFolderContents
    /// The same as in `contents`.
    let folder: Folder

    var body: some View {
        if folder.isMissing {
            LibraryMessage(.problem, LibrarySummaryText.missingFolderText)
        } else {
            if let failure = folder.failure {
                LibraryMessage(.problem, LibrarySummaryText.failureNotice(
                    failure, showsItems: !contents.allItems.isEmpty, canIndex: canIndex
                )) {
                    if canIndex {
                        tryAgainButton(folder)
                    }
                }
            } else if let notice {
                LibraryMessage(notice.kind, notice.text)
            }
            if let waitText {
                // A paused job doesn't go on by itself.
                LibraryMessage(model.isIndexing ? .waiting : .note, waitText)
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

    /// Indexing needs the volume. Without it, only the message about that says what
    /// to do.
    private var canIndex: Bool {
        snapshot.volumeStatus?.availability != .unavailable
    }

    /// The job indexes the folder without being asked.
    private var isToBeFound: Bool {
        model.folderList.marks.isToBeFound(folder)
    }

    private var notice: (kind: MessageKind, text: String)? {
        return switch folder.indexState {
        case .notIndexed where isToBeFound:
            (.waiting, LibrarySummaryText.indexingText(isBeingRead: false))
        case .notIndexed:
            (.note, LibrarySummaryText.notIndexedText(
                isRoot: folder.isRoot,
                showsSubfolders: FolderContentsView.showsOnlySubfolders(contents),
                canIndex: canIndex
            ))
        case .stale:
            (.note, LibrarySummaryText.staleText(wasFinished: folder.lastCheckedAt != nil, canIndex: canIndex))
        case .indexing:
            (.waiting, LibrarySummaryText.indexingText(isBeingRead: model.isReadingOpenFolder))
        case .indexed:
            nil
        }
    }

    /// Why the folder can't be indexed right now, if it needs to be.
    private var waitText: String? {
        guard canIndex, !isToBeFound, let coverage = snapshot.coverage,
              folder.failure != nil || [.notIndexed, .stale].contains(folder.indexState),
              coverage.hasUserJob || (coverage.hasActiveJob && model.isIndexing) else {
            return nil
        }
        return LibrarySummaryText.waitForJobText(
            isIndexing: model.isIndexing,
            hasFailed: folder.failure != nil
        )
    }
}

/// One message, with optional buttons that deal with it. The settings say with it too
/// whether the catalog is backed up.
struct LibraryMessage<Actions: View>: View {
    let kind: MessageKind
    let text: String
    /// Without one, it is empty.
    let tooltip: String
    let actions: Actions

    /// `@ViewBuilder` lets the caller list views in a closure, or none.
    init(
        _ kind: MessageKind,
        _ text: String,
        tooltip: String = "",
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.kind = kind
        self.text = text
        self.tooltip = tooltip
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: kind.symbol)
                // Otherwise the octagon looks like the circle of a note.
                .imageScale(kind == .danger ? .large : .medium)
                .fontWeight(kind == .danger ? .semibold : nil)
                .accessibilityHidden(true)
                // The texts start at the same place, whatever the symbol.
                .frame(width: 18)
            MessageLayout {
                Text(text)
                    .monospacedDigit()
                    .accessibilityLabel(kind.spoken(text))
                    .help(tooltip)
                HStack(spacing: 8) { actions }
            }
            .controlSize(.small)
        }
        .font(.role(.explanation))
        .accessibilityElement(children: .contain)
        .containerValue(\.messageKind, kind)
    }
}

/// Places the buttons of a message beside its text, or below it where they would
/// leave it too little width.
///
/// `ViewThatFits` would do so with two versions of the buttons. When it changes to
/// the other one, the keyboard no longer finds them. A `Layout` moves the same views.
private struct MessageLayout: Layout {
    private let minimumTextWidth: CGFloat = 240

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = frames(width: proposal.width, subviews).reduce(CGRect.zero) { $0.union($1) }.size
        // Takes the whole width it is offered, because it is placed in the size
        // from here. In a smaller one, the buttons could change their place.
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    /// The symbol before the message stands on its first line.
    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        guard guide == .firstTextBaseline, let text = subviews.first,
              let frame = frames(width: bounds.width, subviews).first else {
            return nil
        }
        return frame.minY + text.dimensions(in: ProposedViewSize(frame.size))[.firstTextBaseline]
    }

    /// Where the text and the buttons go in this width.
    private func frames(width: CGFloat?, _ subviews: Subviews) -> [CGRect] {
        let (text, buttons) = (subviews[0], subviews[1])
        let buttonSize = buttons.sizeThatFits(.unspecified)
        let textWidth = width.map { $0 - buttonSize.width - 8 }
        let isBeside = buttonSize.width > 0 && (textWidth ?? .infinity) >= minimumTextWidth
        let textProposal = ProposedViewSize(width: isBeside ? textWidth : width, height: nil)
        let textSize = text.sizeThatFits(textProposal)
        guard isBeside else {
            let y = buttonSize.width > 0 ? textSize.height + 6 : textSize.height
            return [CGRect(origin: .zero, size: textSize), CGRect(origin: CGPoint(x: 0, y: y), size: buttonSize)]
        }
        // Both stand on the same line.
        let difference = text.dimensions(in: textProposal)[.firstTextBaseline]
            - buttons.dimensions(in: .unspecified)[.firstTextBaseline]
        return [
            CGRect(origin: CGPoint(x: 0, y: max(0, -difference)), size: textSize),
            CGRect(origin: CGPoint(x: textSize.width + 8, y: max(0, difference)), size: buttonSize),
        ]
    }
}

#if DEBUG
#Preview("Problems and a finished job") {
    let model = PreviewFixtures.makeFailedFoldersModel(nameConflicts: PreviewFixtures.nameConflicts())
    model.finishedIndexing = IndexingReport(
        jobID: 1,
        processedFolderCount: 40,
        indexedMediaCount: 52_400,
        indexed: IndexedFolders(
            names: ["Travel"], hasSubfolders: true, left: .folders,
            folderCount: 40, photoAndVideoCount: 52_310)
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

#Preview("Damaged catalog") {
    let model = PreviewFixtures.makeErrorModel()
    model.catalogBackupStatus = CatalogBackupStatus(
        folder: PreviewFixtures.backupFolder, lastBackup: .now, isCatalogDamaged: true)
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
