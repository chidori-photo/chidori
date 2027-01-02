import AppKit
import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Startup shell and the first M1 workspace state (add root folder or show it).
public struct AppShellView: View {
    private static let smallestWidth: CGFloat = 960

    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            switch (model.phase, model.libraryState) {
            case (.failed(let error), _):
                StartupErrorView(model: model, title: "Can't open chidori", error: error)
            // One wait for the user, so one view for both: its text stays.
            case (.opening, _), (.ready, .loading):
                OpeningView(text: model.openingText)
            case (.ready, .noRootFolder):
                AddRootFolderView(model: model)
            case (.ready, .ready(let snapshot)):
                LibraryWorkspaceView(model: model, snapshot: snapshot)
            case (.ready, .failed(let error)):
                StartupErrorView(model: model, title: "Can't load the library", error: error)
            }
        }
        // Room for a full row of thumbnails, also in a folder that says why it
        // couldn't be read while another message is shown. It is as wide without the panel
        // on the right, so that showing or hiding one never changes the window. `SideWidths`
        // makes both sides narrow enough for it.
        .frame(minWidth: Self.smallestWidth, minHeight: 500)
        .background(WindowOnScreen(
            // Only an earlier chidori can have left it narrower.
            smallestWidth: model.isWindowClosed ? 0 : Self.smallestWidth))
        .onNews(of: model.openingText, in: model) { _, text in
            announce(text?.rawValue)
        }
        // Before the errors, so that what was done is said before what wasn't.
        .onNews(of: model.spokenText, in: model) { _, spoken in
            if let spoken, !model.spokenProblems.values.contains(spoken) {
                announce(spoken.text)
            }
        }
        // Each has a place of its own, because a newer message from the same one replaces it.
        .onNews(of: model.spokenProblems[.ratings], in: model) { _, spoken in
            announce(spoken?.text)
        }
        .onNews(of: model.spokenProblems[.keywords], in: model) { _, spoken in
            announce(spoken?.text)
        }
        .onNews(of: model.spokenProblems[.collections], in: model) { _, spoken in
            announce(spoken?.text)
        }
        .onNews(of: model.spokenProblems[.labelNames], in: model) { _, spoken in
            announce(spoken?.text)
        }
        .onNews(of: model.rootFolderError, in: model) { _, error in
            announce(error?.spokenMessage)
        }
        .onNews(of: model.volume.newsSequence, in: model) { _, _ in
            announceVolume(model.volume.availability.map {
                    LibrarySummaryText.volumeText($0, of: model.currentSnapshot?.volumeStatus?.identity.kind ?? .network)
                })
        }
        .onNews(of: model.indexingErrorSequence, in: model) { _, _ in
            let error = model.indexingError
            if error == .volumeUnavailable {
                announceVolume(error?.userMessage)
            } else {
                announce(error?.spokenMessage)
            }
        }
        .onNews(of: model.isIndexing, in: model) { _, isIndexing in
            announce(LibrarySummaryText.indexingAnnouncement(
                isIndexing: isIndexing,
                finished: model.finishedIndexing,
                hasError: model.indexingError != nil,
                job: model.currentSnapshot?.coverage?.activeJob?.status
            ))
        }
        .onNews(of: failures, in: model) { old, new in
            // Also if another folder was solved at the same time, or the same one failed again.
            if !new.isSubset(of: old) {
                announceProblem(LibrarySummaryText.failedFoldersText(count: new.count))
            }
        }
        .onNews(of: nameConflictCount, in: model) { old, new in
            if new > old {
                announceProblem(LibrarySummaryText.nameConflictsText(count: new))
            }
        }
        .onNews(of: model.rescanError, in: model) { _, error in
            if error == .volumeUnavailable {
                announceVolume(error?.userMessage)
            } else {
                announceProblem(error?.userMessage)
            }
        }
        .announcesBackups(model: model)
        .onNews(of: model.folderListingError, in: model) { _, error in
            if error?.reason == .volumeUnavailable {
                announceVolume(error?.userMessage)
            } else {
                announceProblem(error?.userMessage)
            }
        }
        .onNews(of: model.browserErrorSequence, in: model) { _, _ in
            announceProblem(model.browserError?.userMessage)
        }
        .onNews(of: model.sortErrorSequence, in: model) { _, _ in
            announceProblem(model.sortError?.userMessage)
        }
        .onNews(of: model.orderProgress, in: model) { _, progress in
            // `AppModel` says how it ended.
            announce(progress?.text)
        }
        .onNews(of: model.labelErrorSequence, in: model) { _, _ in
            announceProblem(model.labelErrorText)
        }
        .onNews(of: model.folderLabelErrorSequence, in: model) { _, _ in
            announceProblem(model.folderLabelError?.userMessage)
        }
        .onNews(of: model.undoReportSequence, in: model) { _, _ in
            announce(model.undoReport?.spokenText)
        }
        .onNews(of: model.mediaActionErrorSequence, in: model) { _, _ in
            announceProblem(model.mediaActionMessage)
        }
        .onChange(of: ShownSelection(model: model)) { old, new in
            // Opening something else clears the selection, but that isn't news.
            if old.source == new.source {
                announce(model.selectionAnnouncement, isLast: true)
            }
        }
        .onAppear { model.windowDidOpen() }
        .onDisappear { model.windowDidClose() }
    }

    /// `onChange` compares one value, so this puts both into one.
    private struct ShownSelection: Equatable {
        let source: PhotoSource?
        let selection: MediaSelection
        /// Its details can arrive later than the photo, and VoiceOver reads them.
        let largeItemID: Int64?

        @MainActor
        init(model: AppModel) {
            source = model.folderContents?.source
            selection = model.selection
            largeItemID = model.loupe == nil ? nil : model.selectedItem?.id
        }
    }

    private var failures: Set<ProblemState.Failure> {
        guard case .ready(let snapshot) = model.libraryState else {
            return []
        }
        return model.problems.failures(of: snapshot.coverage?.failedFolders ?? [])
    }

    private var nameConflictCount: Int {
        guard case .ready(let snapshot) = model.libraryState else {
            return 0
        }
        return snapshot.coverage?.nameConflicts.count ?? 0
    }

    /// Passes on which of the lines above called it (`Announcement.post`).
    private func announce(_ message: String?, isLast: Bool = false, line: Int = #line) {
        if let message {
            Announcement.post(message, isLast ? .last : .middle, line: line)
        }
    }

    /// Announces a message above the photos that something didn't work.
    private func announceProblem(_ message: String?, line: Int = #line) {
        announce(message.map(MessageKind.problem.spoken), line: line)
    }

    /// Says everything about whether the volume is there. All of it comes from this one
    /// line, so the newest replaces what still waits to be said.
    private func announceVolume(_ message: String?) {
        announce(message)
    }
}

/// Plain summary copy shared by the shell and tests.
enum LibrarySummaryText {
    /// Measures what the user chose to index, not the whole library, because it
    /// is indexed in groups of folders (decision 0015).
    static func coverageText(_ coverage: IndexCoverage) -> String {
        if coverage.left == .nothing, !coverage.hasActiveJob {
            return "Your whole library is indexed (\(foldersText(coverage.indexedFolderCount)))"
        }
        let chosen = coverage.chosenFolderCount
        if coverage.isComplete {
            return "Everything you chose is indexed (\(foldersText(chosen)))"
        }
        // With a job, all its folders can still have gone missing.
        guard chosen > 0 || coverage.activeJob != nil else {
            return "Not indexed yet"
        }
        // What the job is doing stands before this.
        return chosen == 0
            ? "The folders you chose are missing"
            : "\(coverage.chosenIndexedFolderCount.formatted()) of \(chosen.formatted()) chosen "
                + "\(chosen == 1 ? "folder" : "folders") indexed"
    }

    /// The line below the name of the open folder or smart collection: its state, unless that is
    /// "Indexed", and how many photos it shows.
    ///
    /// Only two things take its place, because the user has to act or waits for them: the volume is
    /// away, or an index job that the user started or paused. Everything else that goes on is in the
    /// details.
    ///
    /// - Parameters:
    ///   - job: The active one, if any.
    ///   - missesFolders: Whether a smart collection is open and folders aren't completely indexed,
    ///     so that it may lack photos.
    ///   - photos: How many there are (`photosText`). Nil until that is known.
    static func subtitle(
        job: IndexJob?,
        volume: VolumeAvailability,
        isIndexing: Bool,
        progress: IndexProgress?,
        mark: FolderMark?,
        missesFolders: Bool = false,
        photos: String?,
        includesSubfolders: Bool
    ) -> String {
        let isUsers = job?.isAutomatic == false
        if isIndexing, isUsers {
            guard let progress else {
                return "Starting to index"
            }
            // Has to fit beside the buttons in the smallest window. The details
            // also count the photos.
            let finished = progress.finishedFolderCount.formatted()
            return progress.isResumed
                ? "Indexing rest: \(finished) of \(progress.foundFolderCount.formatted())"
                : "Indexing \(finished) of \(foldersText(progress.foundFolderCount))"
        }
        if volume == .unavailable {
            return "Volume unavailable"
        }
        if volume == .noAnswer {
            return "Volume doesn't answer"
        }
        if !isIndexing {
            switch job?.status {
            // The user can pause an automatic one too.
            case .interrupted: return "Indexing paused"
            case .running where isUsers: return "Indexing didn't finish"
            case .queued where isUsers: return "Indexing queued"
            case .running, .queued, .completed, nil: break
            }
        }
        // While the photos of an indexed folder aren't there yet, its state keeps the line from being
        // empty. Otherwise the name above it would jump.
        let state = mark == .indexed && photos != nil ? nil : mark?.text
        return [state, missesFolders ? CollectionText.missesFolders : nil, photos, includesSubfolders ? "With subfolders" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// How many photos the open view shows, of how many if a filter hides some, in the words of the
    /// filter bar. These are all that can be selected, also videos, missing ones and unsupported
    /// files. Nil if nothing is known.
    static func photosText(_ contents: OpenFolderContents) -> String? {
        let total = contents.allItems.count
        // Nobody has looked into a folder yet, so it may not be empty.
        let isKnown = total > 0 || contents.folder.map {
            $0.lastCheckedAt != nil || [.indexed, .stale].contains($0.indexState)
        } ?? true
        guard isKnown else {
            return nil
        }
        return contents.filter.isEmpty
            ? FilterText.photos(total) : FilterText.found(contents.snapshot.count, of: total)
    }

    /// The open folder's state, label (`ColorLabelText.labelText`) and number of photos, and whether those of subfolders are
    /// shown.
    static func folderDetails(
        mark: FolderMark?, label: String?, photos: String?, includesSubfolders: Bool
    ) -> String {
        [
            mark?.text,
            label,
            photos,
            includesSubfolders ? FolderSortText.includesSubfolders : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }

    /// The details of a selected item can still be on their way, or couldn't be
    /// read. Its cell says the same.
    static func itemName(_ name: String?, selectedID: Int64?, unavailableIDs: Set<Int64>) -> String {
        guard let selectedID else {
            return "Nothing selected"
        }
        return name ?? (unavailableIDs.contains(selectedID) ? "Unavailable" : "Loading…")
    }

    /// The folders that aren't indexed, by why. Nil if there are none.
    static func coverageDetails(_ coverage: IndexCoverage) -> String? {
        let parts = [
            (coverage.indexingFolderCount, "left in the index job"),
            // Folders that couldn't be read have a message of their own.
            (coverage.onlyStaleFolderCount, "stale"),
            (coverage.notIndexedFolderCount, "not indexed"),
        ].filter { $0.0 > 0 }.map { count, state in "\(count.formatted()) \(state)" }
        return parts.isEmpty ? nil : "Folders: \(parts.joined(separator: " · "))"
    }

    /// A resumed job counts only what an earlier run left.
    static func progressText(_ progress: IndexProgress) -> String {
        let start = progress.isResumed ? "Indexing the rest" : "Indexing"
        return "\(start): \(progress.finishedFolderCount.formatted()) of "
            + "\(foldersText(progress.foundFolderCount)) done, "
            + "\(mediaText(progress.mediaCount)) so far"
    }

    /// Names what an index job was about, and says if other folders are left.
    static func finishedText(_ report: IndexingReport) -> String {
        guard let indexed = report.indexed else {
            return "Indexing is done."
        }
        let folders = foldersText(indexed.folderCount)
        let hasMedia = indexed.photoAndVideoCount > 0
        let media = mediaText(indexed.photoAndVideoCount)
        let contents = hasMedia ? "\(folders) with \(media)" : "\(folders) without photos or videos"
        if indexed.left == .nothing {
            return "Your whole library is indexed: \(contents)."
        }
        // Then the names say how many folders there are.
        let hasOnlyNamed = !indexed.hasSubfolders && indexed.folderCount == indexed.names.count
        let names = namesText(indexed)
        let text = if indexed.folderCount == 0 {
            "Indexing is done, but \(names) couldn't be read."
        } else {
            "\(names) \(indexed.names.count == 1 && !indexed.hasSubfolders ? "is" : "are") indexed"
                + (indexed.hasUnreadable ? " as far as they could be read" : "")
                + (!hasOnlyNamed ? ": \(contents)." : hasMedia ? ": \(media)." : ", without photos or videos.")
        }
        return switch indexed.left {
        case .folders: "\(text) Other folders aren't indexed yet."
        case .onlyDirectlyInRoot(let name): "\(text) Photos directly in “\(name)”, if there are any, aren't indexed yet."
        case .nothing, .onlyProblems: text
        }
    }

    /// Two names at most, because the message has to stay short.
    private static func namesText(_ indexed: IndexedFolders) -> String {
        let names = indexed.names.map { "“\($0)”" }
        return switch (names.count, indexed.hasSubfolders) {
        case (1, false): names[0]
        case (1, true): "\(names[0]) and its subfolders"
        case (2, false): "\(names[0]) and \(names[1])"
        case (2, true): "\(names[0]), \(names[1]) and their subfolders"
        case (let count, false): foldersText(count)
        case (let count, true): "\(foldersText(count)) and their subfolders"
        }
    }

    /// `formatted()` groups digits the way this Mac's region does.
    static func foldersText(_ count: Int) -> String {
        count == 1 ? "1 folder" : "\(count.formatted()) folders"
    }

    static func mediaText(_ count: Int) -> String {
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

    /// Shown above the photos of a `stale` folder, in the words of its mark.
    static func staleText(wasFinished: Bool, chance: IndexChance = .now) -> String {
        let state = wasFinished
            ? "May have changed. The photos below were indexed earlier."
            : "Partly indexed."
        let advice = wasFinished
            ? "Index the folder again to refresh them."
            : "Index the folder again to see the rest."
        return joined(state, chance == .now ? advice : waitText("index the folder again", chance))
    }

    /// When the user can do something that starts an index job, if not now. Nil without the
    /// volume, because the message about that says what to do.
    static func waitText(_ action: String, _ chance: IndexChance) -> String? {
        switch chance {
        case .now, .withoutVolume: nil
        case .afterIndexing: "You can \(action) once indexing is done."
        case .afterUnfinishedJob: "To \(action), first finish or abandon the paused index job."
        }
    }

    private static func joined(_ parts: String?...) -> String {
        parts.compactMap(\.self).joined(separator: " ")
    }

    /// Shown in a folder of the running or queued job.
    static func indexingText(isBeingRead: Bool) -> String {
        isBeingRead
            ? "Indexing. Partial results are shown and update while indexing continues."
            : "Waiting to be indexed. New photos appear as soon as this folder is read."
    }

    /// Shown instead of the contents of a folder that isn't indexed.
    static func notIndexedText(isRoot: Bool, showsSubfolders: Bool = false, chance: IndexChance = .now) -> String {
        let state = showsSubfolders
            ? "This folder isn't indexed yet. You see the photos of its indexed subfolders."
            : "Not indexed yet."
        guard chance == .now else {
            return joined(state, waitText(isRoot ? "choose folders to index" : "index this folder", chance))
        }
        guard !showsSubfolders else {
            return state
        }
        return joined(state, isRoot
            ? "Choose folders to index. The first one opens here, and its photos appear as they are indexed."
            : "Index this folder to see its photos.")
    }

    static func failedFoldersText(count: Int) -> String {
        count == 1 ? "1 folder couldn't be read" : "\(count.formatted()) folders couldn't be read"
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

    static let missingFolderText =
        "Missing. This folder is no longer on the NAS. Its items and color labels are kept in case it comes back."

    /// Shown in a folder that couldn't be read: why, and what can be done now.
    static func failureNotice(_ failure: FolderFailure, showsItems: Bool, chance: IndexChance = .now) -> String {
        let (reason, repair) = switch failure {
        case .permissionDenied:
            ("chidori has no permission to open this folder.", "Change its permissions on the NAS")
        case .unreadable:
            ("This folder couldn't be read. It may have been moved, renamed or damaged.", "Check it on the NAS")
        case .timedOut:
            ("This folder took too long to answer.", "Wait until the NAS is less busy")
        }
        let advice: String? = switch chance {
        case .now: "\(repair), then try again."
        // The NAS is busy with that, so there is nothing else to wait for.
        case .afterIndexing where failure == .timedOut: waitText("try again", chance)
        case .afterIndexing: "\(repair), then try again once indexing is done."
        case .afterUnfinishedJob: "\(repair), then finish or abandon the paused index job and try again."
        case .withoutVolume: nil
        }
        return joined(reason, advice, showsItems ? "The photos below were indexed earlier." : nil)
    }

    /// What VoiceOver reads for one folder in the list of failed folders.
    static func failedFolderLabel(_ folder: Folder) -> String {
        guard let failure = folder.failure else {
            return folder.path.displayPath
        }
        return "\(folder.path.displayPath). \(failureText(failure))."
    }

    static func nameConflictsText(count: Int) -> String {
        count == 1 ? "1 name exists in two spellings" : "\(count.formatted()) names exist in two spellings"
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

    static func volumeText(_ availability: VolumeAvailability, of kind: VolumeIdentity.Kind = .network) -> String {
        switch availability {
        case .available:
            return "Volume available"
        case .unavailable:
            return kind == .local
                ? "Volume unavailable. Connect the drive." : "Volume unavailable. Choose Connect to connect it."
        case .noAnswer:
            return "\(kind == .local ? "Drive" : "Volume") doesn't answer. chidori tries again by itself."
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
    let model: AppModel
    let title: String
    let error: AppStartupError

    var body: some View {
        VStack(spacing: 8) {
            if model.isCatalogDamaged {
                heading
                DamagedCatalogMessage(model: model, isInPlaceOfLibrary: true)
            } else {
                VStack(spacing: 8) {
                    heading
                    Text(message)
                        .multilineTextAlignment(.center)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(title). \(message)")
                if error.offersRestoring {
                    HStack(spacing: 8) { RestoreBackupButtons(model: model) }
                    if let reason = model.backupsNotShown {
                        Text(reason)
                            .multilineTextAlignment(.center)
                    }
                }
                if error.offersStartingAnew {
                    Text(CatalogBackupText.startingAnew)
                        .multilineTextAlignment(.center)
                        .padding(.top, 16)
                    Button("Start with an Empty Catalog") { Task { await model.startAnew() } }
                }
            }
        }
        // With a second long text below the stack inside, SwiftUI cuts off the first one, however
        // high the window is. This gives each text all its lines.
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 420)
        .padding(32)
    }

    private var message: String { CatalogBackupText.startupMessage(error, model.catalogBackupStatus) }

    private var heading: some View {
        Text(title)
            .font(.role(.title))
    }
}

private struct AddRootFolderView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            Text("Add Root Folder")
                .font(.role(.title))
            Text("Choose the folder that holds your photo library. chidori indexes it in place and never changes your originals.")
                .multilineTextAlignment(.center)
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
                    .font(.role(.explanation))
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

    var body: some View {
        // Gives the window a system sidebar, with a button in the toolbar that
        // hides it. The edge between the columns can be dragged.
        NavigationSplitView {
            LibrarySidebar(model: model)
                .sidebarWidth(model.sections.widths)
        } detail: {
            FolderContentsView(model: model, snapshot: snapshot)
                // Without a smallest width: `SideWidths` leaves the photos enough. With one, macOS 27.0
                // never ends its layout beside the right panel in a small window, and ends the app instead.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // macOS shows both in the toolbar.
                .navigationTitle(AppBuild.current.windowTitle(folder: model.openName))
                .navigationSubtitle(model.librarySubtitle)
                .background(ReadableTitle())
                .background(SideEdges(widths: model.sections.widths))
                .toolbar {
                    LibraryToolbar(model: model, snapshot: snapshot)
                }
        }
        .rightPanel(model: model, snapshot: snapshot)
        .confirmsIndexActions(model: model)
        .confirmsLabels(model: model)
        .confirmsRatings(model: model)
        .movesKeywords(model: model)
        .confirmsKeywords(model: model)
        .confirmsKeywordDeletion(model: model)
        .asksAboutCollections(model: model)
        .asksAboutCollectionFolders(model: model)
        .background(PhotoUndo(model: model))
        .task(id: model.keywordRevision) { await model.readKeywordTree(force: false) }
        .showsShuffleSettings(model: model)
    }
}

#if DEBUG
#Preview("Nothing indexed") {
    AppShellView(model: PreviewFixtures.makeNotIndexedModel())
}

#Preview("Volume not mounted") {
    AppShellView(model: PreviewFixtures.makeNotIndexedModel(volume: .unavailable))
}

#Preview("Volume doesn't answer") {
    AppShellView(model: PreviewFixtures.makeNotIndexedModel(volume: .noAnswer))
}

#Preview("Library workspace") {
    AppShellView(model: PreviewFixtures.makeModel())
}

#Preview("Smallest window", traits: .fixedLayout(width: 960, height: 500)) {
    AppShellView(model: PreviewFixtures.makeModel())
}

#Preview("Smallest window with the right panel", traits: .fixedLayout(width: 960, height: 500)) {
    let model = PreviewFixtures.makeModel()
    model.showsRightPanel = true
    return AppShellView(model: model)
}

#Preview("Smallest window with a problem", traits: .fixedLayout(width: 960, height: 500)) {
    AppShellView(model: PreviewFixtures.makeFailedFoldersModel())
}

#Preview("Smallest window with nothing selected", traits: .fixedLayout(width: 960, height: 500)) {
    let model = PreviewFixtures.makeModel()
    model.selection = MediaSelection()
    return AppShellView(model: model)
}

#Preview("Add root folder") {
    AppShellView(model: PreviewFixtures.makeNoRootModel())
}

#Preview("Startup failure") {
    AppShellView(model: PreviewFixtures.makeStartupFailureModel())
}

#Preview("Startup failure: damaged catalog") {
    AppShellView(model: PreviewFixtures.makeDamagedCatalogModel())
}

#Preview("Startup failure: missing catalog") {
    AppShellView(model: PreviewFixtures.makeMissingCatalogModel())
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
