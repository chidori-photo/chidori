// Covers how the catalog stores chosen folders and automatic jobs in
// features/indexing/chosen-folders.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private struct Library {
    let catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
    let root: RootFolder

    init(_ kind: CatalogKind) throws {
        switch kind {
        case .fake: catalog = FakeCatalog()
        case .grdb: catalog = try CatalogDatabase(path: ":memory:")
        }
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
    }

    /// Registers a folder as a listing of its parent does.
    @discardableResult
    func find(_ path: String, in parentID: Int64? = nil, _ state: IndexState = .notIndexed) throws -> Int64 {
        try catalog.upsertFolder(
            volumeID: root.volumeID,
            parentID: parentID ?? root.id,
            path: try RelativePath(path),
            indexState: state
        ).id
    }

    func addItem(in folderID: Int64) throws {
        let folder = try folder(folderID)
        try catalog.upsertMediaItems([
            MediaItemDraft(
                volumeID: root.volumeID,
                folderID: folderID,
                kind: .unsupported,
                path: try RelativePath(folder.path.displayPath + "/a.raw"),
                randomKey: try #require(RandomKey(1)),
                metadata: .unsupported,
                fileSize: 100,
                modifiedAt: 1_000,
                dateAdded: 5_000
            ),
        ])
    }

    var choose: ChooseIndexScope { ChooseIndexScope(store: catalog, writer: catalog) }

    func queue(_ ids: Int64...) throws {
        _ = try choose.execute(try .folders(ids))
    }

    /// Indexes everything the active job still has to index.
    func finishJob() throws {
        _ = try catalog.startNextIndexJob()
        for folder in try catalog.folders() where folder.indexState == .indexing {
            _ = try catalog.markFolderIndexed(folderID: folder.id, checkedAt: 1_000)
        }
        _ = try #require(try catalog.completeActiveIndexJob())
    }

    func folder(_ id: Int64) throws -> Folder {
        try #require(try catalog.folder(id: id))
    }

    /// The names of the chosen folders.
    var chosen: Set<String> {
        get throws { Set(try catalog.folders().filter(\.isChosen).map(\.displayName)) }
    }

    func names(_ state: IndexState) throws -> Set<String> {
        Set(try catalog.folders().filter { $0.indexState == state }.map(\.displayName))
    }
}

@Test(arguments: CatalogKind.allCases)
func queuingAScopeChoosesTheFoldersInIt(kind: CatalogKind) throws {
    let library = try Library(kind)
    let a = try library.find("Library/A")
    try library.find("Library/A/B", in: a)
    let gone = try library.find("Library/A/Gone", in: a)
    let inside = try library.find("Library/A/Gone/Inside", in: gone)
    _ = try library.catalog.markFolderMissing(folderID: gone)
    let c = try library.find("Library/C")
    let goneInC = try library.find("Library/C/Gone C", in: c)
    _ = try library.catalog.markFolderMissing(folderID: goneInC)
    #expect(try library.chosen.isEmpty)

    try library.queue(a)
    // Missing folders are chosen too, but the job leaves them out.
    #expect(try library.chosen == ["A", "B", "Gone", "Inside"])
    #expect(try library.names(.indexing) == ["A", "B"])
    try library.finishJob()
    #expect(try library.chosen == ["A", "B", "Gone", "Inside"])
    #expect(try library.names(.indexed) == ["A", "B"])
    #expect(try library.folder(gone).isMissing)
    #expect(try library.folder(inside).isMissing)

    // Found by a rescan, and by a job.
    try library.find("Library/A/New", in: a)
    try library.find("Library/C/New C", in: c)
    try library.find("Library/A/Found", in: a, .indexing)
    #expect(try library.chosen == ["A", "B", "Gone", "Inside", "New", "Found"])
}

@Test(arguments: CatalogKind.allCases)
func queuingWhatRemainsAlsoChoosesFoldersThatAreIndexed(kind: CatalogKind) throws {
    let library = try Library(kind)
    _ = try library.catalog.seedFolder(parentID: 1, path: "Library/Indexed", indexState: .indexed)
    _ = try library.choose.executeRemaining()
    #expect(try library.chosen == ["Library", "Indexed"])
}

@Test(arguments: CatalogKind.allCases)
func choosingASubfolderDoesNotChooseTheFoldersAboveIt(kind: CatalogKind) throws {
    let library = try Library(kind)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    _ = try ChooseIndexSubtrees(store: library.catalog, writer: library.catalog).execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/A/B")),
    ])
    #expect(try library.chosen == ["B"])
}

/// It makes no difference when the folder comes back. During the job, the job
/// indexes it; afterwards, chidori does so by itself.
@Test(arguments: CatalogKind.allCases, [false, true])
func missingFolderInsideAChosenOneIsIndexedOnceItIsBack(kind: CatalogKind, duringTheJob: Bool) throws {
    let library = try Library(kind)
    let a = try library.find("Library/A")
    let gone = try library.find("Library/A/Gone", in: a)
    _ = try library.catalog.markFolderMissing(folderID: gone)
    try library.queue(a)
    if duringTheJob {
        _ = try library.catalog.startNextIndexJob()
        try library.find("Library/A/Gone", in: a, .indexing)
        #expect(try library.names(.indexing) == ["A", "Gone"])
        return
    }
    try library.finishJob()
    #expect(try library.catalog.queueAutomaticIndexJob() == nil)
    try library.find("Library/A/Gone", in: a)
    _ = try #require(try library.catalog.queueAutomaticIndexJob())
    #expect(try library.names(.indexing) == ["Gone"])
}

@Test(arguments: CatalogKind.allCases)
func abandoningKeepsOnlyFinishedFoldersChosen(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let a = try library.find("Library/A")
    let partial = try library.find("Library/A/Partial", in: a)
    let failed = try library.find("Library/A/Failed", in: a)
    let gone = try library.find("Library/A/Gone", in: a)
    try library.find("Library/A/Waiting", in: a)
    let other = try library.find("Library/Other")
    try library.queue(other)
    _ = try catalog.startNextIndexJob()
    _ = try catalog.recordFolderFailure(folderID: other, failure: .timedOut)
    _ = try catalog.completeActiveIndexJob()

    try library.queue(a)
    _ = try catalog.startNextIndexJob()
    _ = try catalog.markFolderIndexed(folderID: a, checkedAt: 1_000)
    try library.addItem(in: partial)
    _ = try catalog.recordFolderFailure(folderID: failed, failure: .unreadable)
    _ = try catalog.markFolderMissing(folderID: gone)
    _ = try catalog.interruptActiveIndexJob()
    // Pausing isn't abandoning.
    #expect(try library.chosen == ["A", "Partial", "Failed", "Gone", "Waiting", "Other"])

    _ = try catalog.abandonActiveIndexJob()
    #expect(try library.chosen == ["A", "Other"])
    #expect(try library.folder(partial).indexState == .stale)

    // Neither these folders nor new ones inside them are indexed again.
    try library.find("Library/A/Gone", in: a)
    try library.find("Library/A/Partial/New", in: partial)
    #expect(try catalog.queueAutomaticIndexJob() == nil)
    #expect(try catalog.activeIndexJob() == nil)
}

@Test(arguments: CatalogKind.allCases)
func automaticJobCoversOnlyFoldersThatStillNeedTheirFirstIndexing(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let a = try library.find("Library/A")
    let outdated = try library.find("Library/A/Outdated", in: a)
    try library.queue(a)
    try library.finishJob()
    _ = try catalog.markFolderStale(folderID: outdated)
    // Never chosen.
    try library.find("Library/Other")
    #expect(try catalog.queueAutomaticIndexJob() == nil)

    let new = try library.find("Library/A/New", in: a)
    try library.find("Library/A/New/Deep", in: new)
    let gone = try library.find("Library/A/Gone", in: a)
    try library.find("Library/A/Gone/Inside", in: gone)
    _ = try catalog.markFolderMissing(folderID: gone)

    let scope = try #require(try catalog.automaticIndexScope())
    let job = try #require(try catalog.queueAutomaticIndexJob())
    #expect(job.scope == scope)
    #expect(job.isAutomatic)
    #expect(job.status == .queued)
    #expect(try catalog.activeIndexJob() == job)
    #expect(try library.names(.indexing) == ["New", "Deep"])

    // It is resumed like any other job, and stays automatic.
    #expect(try catalog.startNextIndexJob()?.isAutomatic == true)
    #expect(try catalog.interruptActiveIndexJob()?.isAutomatic == true)
    #expect(try library.names(.indexing).isEmpty)
    try library.finishJob()
    #expect(try library.names(.indexed) == ["A", "New", "Deep"])
    #expect(try library.names(.stale) == ["Outdated"])
    #expect(try library.names(.notIndexed) == ["Library", "Other", "Gone", "Inside"])
    #expect(try catalog.queueAutomaticIndexJob() == nil)

    // A chosen folder that comes back is indexed then.
    try library.find("Library/A/Gone", in: a)
    #expect(try catalog.queueAutomaticIndexJob()?.isAutomatic == true)
    #expect(try library.names(.indexing) == ["Gone"])
}

@Test(arguments: CatalogKind.allCases)
func nothingInsideAFailedFolderIsQueuedAutomatically(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let a = try library.find("Library/A")
    let bad = try library.find("Library/A/Bad", in: a)
    try library.find("Library/A/Bad/Inside", in: bad)
    try library.queue(a)
    _ = try catalog.startNextIndexJob()
    _ = try catalog.markFolderIndexed(folderID: a, checkedAt: 1_000)
    _ = try catalog.recordFolderFailure(folderID: bad, failure: .permissionDenied)
    _ = try catalog.completeActiveIndexJob()

    #expect(try library.chosen == ["A", "Bad", "Inside"])
    #expect(try catalog.queueAutomaticIndexJob() == nil)

    // Another folder doesn't take them along, and the failure stays.
    try library.find("Library/A/New", in: a)
    _ = try #require(try catalog.queueAutomaticIndexJob())
    try library.finishJob()
    #expect(try library.names(.notIndexed) == ["Library", "Bad", "Inside"])
    #expect(try library.folder(bad).failure == .permissionDenied)
}

/// The user abandoned indexing a folder inside one that chidori still has to
/// index by itself.
@Test(arguments: CatalogKind.allCases)
func automaticJobLeavesOutAbandonedAndFailedFoldersInsideItsOwn(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let a = try library.find("Library/A")
    try library.queue(a)
    try library.finishJob()
    let new = try library.find("Library/A/New", in: a)
    let abandoned = try library.find("Library/A/New/Abandoned", in: new)
    let bad = try library.find("Library/A/New/Bad", in: new)
    try library.find("Library/A/New/Bad/Inside", in: bad)
    try library.queue(bad)
    _ = try catalog.startNextIndexJob()
    _ = try catalog.recordFolderFailure(folderID: bad, failure: .permissionDenied)
    _ = try catalog.completeActiveIndexJob()
    try library.queue(abandoned)
    _ = try catalog.abandonActiveIndexJob()

    _ = try #require(try catalog.queueAutomaticIndexJob())
    #expect(try library.names(.indexing) == ["New"])
    _ = try catalog.startNextIndexJob()
    #expect(try library.names(.indexing) == ["New"])
    _ = try catalog.interruptActiveIndexJob()
    try library.finishJob()
    #expect(try library.names(.notIndexed) == ["Library", "Abandoned", "Bad", "Inside"])
    #expect(try library.folder(bad).failure == .permissionDenied)
}

@Test(arguments: CatalogKind.allCases, [IndexJobStatus.queued, .running, .interrupted])
func automaticJobWaitsForTheUsersJob(kind: CatalogKind, status: IndexJobStatus) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let a = try library.find("Library/A")
    try library.queue(a)
    try library.finishJob()
    let new = try library.find("Library/A/New", in: a)
    try library.queue(try library.find("Library/Other"))
    if status != .queued {
        _ = try catalog.startNextIndexJob()
    }
    if status == .interrupted {
        _ = try catalog.interruptActiveIndexJob()
    }
    let folders = try catalog.folders()
    let job = try #require(try catalog.activeIndexJob())
    #expect(!job.isAutomatic)

    #expect(try catalog.queueAutomaticIndexJob() == nil)
    #expect(try !catalog.discardAutomaticIndexJob())
    #expect(try catalog.activeIndexJob() == job)
    #expect(try catalog.folders() == folders)

    if status == .running {
        _ = try catalog.interruptActiveIndexJob()
    }
    try library.finishJob()
    _ = try #require(try catalog.queueAutomaticIndexJob())
    #expect(try library.folder(new).indexState == .indexing)
}

enum UserChoice: CaseIterable {
    case scope
    case remaining
    case subtree
}

@Test(arguments: CatalogKind.allCases, UserChoice.allCases)
func usersJobReplacesAnAutomaticOne(kind: CatalogKind, choice: UserChoice) throws {
    for isPaused in [false, true] {
        let library = try Library(kind)
        let catalog = library.catalog
        let a = try library.find("Library/A")
        try library.queue(a)
        try library.finishJob()
        let partial = try library.find("Library/A/Partial", in: a)
        let new = try library.find("Library/A/New", in: a)
        let other = try library.find("Library/Other")
        let automatic = try #require(try catalog.queueAutomaticIndexJob())
        if isPaused {
            _ = try catalog.startNextIndexJob()
            try library.addItem(in: partial)
            _ = try catalog.interruptActiveIndexJob()
        }

        switch choice {
        case .scope:
            try library.queue(other)
        case .remaining:
            _ = try #require(try library.choose.executeRemaining())
        case .subtree:
            let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
            _ = try ChooseIndexSubtrees(store: catalog, writer: catalog).execute([
                FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Other")),
            ])
        }

        let job = try #require(try catalog.activeIndexJob())
        #expect(job.id != automatic.id)
        #expect(!job.isAutomatic)
        #expect(try library.folder(partial).isChosen)
        #expect(try library.folder(new).isChosen)
        if choice == .remaining {
            #expect(try library.names(.indexing) == ["Library", "Partial", "New", "Other"])
        } else {
            #expect(try library.names(.indexing) == ["Other"])
            #expect(try library.folder(partial).indexState == (isPaused ? .stale : .notIndexed))
            try library.finishJob()
            // The replaced folders have their turn later.
            #expect(try catalog.queueAutomaticIndexJob()?.isAutomatic == true)
            #expect(try library.names(.indexing) == ["Partial", "New"])
        }
    }
}

@Test(arguments: CatalogKind.allCases)
func automaticJobIsNotReplacedWhileItRunsOrByAnInvalidChoice(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let a = try library.find("Library/A")
    try library.queue(a)
    try library.finishJob()
    try library.find("Library/A/New", in: a)
    let queued = try #require(try catalog.queueAutomaticIndexJob())

    #expect(throws: CatalogError.folderNotFound(999)) { try library.queue(999) }
    #expect(throws: IndexSubtreeError.volumeMismatch) {
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "elsewhere"))
        _ = try ChooseIndexSubtrees(store: catalog, writer: catalog).execute([
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/A")),
        ])
    }
    #expect(try catalog.activeIndexJob() == queued)

    _ = try catalog.startNextIndexJob()
    #expect(throws: CatalogError.indexJobAlreadyActive) { try library.queue(a) }
    #expect(try catalog.activeIndexJob()?.id == queued.id)
    #expect(try catalog.activeIndexJob()?.status == .running)
}

@Test(arguments: CatalogKind.allCases)
func onlyTheUsersOwnJobIsReportedAsTheirs(kind: CatalogKind) throws {
    let library = try Library(kind)
    let coverage = GetIndexCoverage(store: library.catalog)
    let a = try library.find("Library/A")
    #expect(try !coverage.execute().hasUserJob)
    try library.queue(a)
    #expect(try coverage.execute().hasUserJob)
    try library.finishJob()
    try library.find("Library/A/New", in: a)
    _ = try #require(try library.catalog.queueAutomaticIndexJob())
    #expect(try coverage.execute().hasActiveJob)
    #expect(try !coverage.execute().hasUserJob)
}

@Test(arguments: CatalogKind.allCases)
func coverageIsCompleteWhenWhatIChoseIsIndexed(kind: CatalogKind) throws {
    let library = try Library(kind)
    let chosen = try library.find("Library/A")
    let inside = try library.find("Library/A/B", in: chosen)
    try library.find("Library/C")
    let coverage = GetIndexCoverage(store: library.catalog)
    #expect(try library.catalog.chosenFolderIndexStateCounts().isEmpty)
    #expect(try !coverage.execute().isComplete)

    try library.queue(chosen)
    #expect(try library.catalog.chosenFolderIndexStateCounts() == [.indexing: 2])
    try library.finishJob()
    #expect(try library.catalog.chosenFolderIndexStateCounts() == [.indexed: 2])
    // The root folder and "C" aren't indexed.
    #expect(try coverage.execute().isComplete)
    #expect(try coverage.execute().notIndexedFolderCount == 2)

    // A folder found inside a chosen one has yet to be indexed.
    try library.find("Library/A/New", in: chosen)
    #expect(try library.catalog.chosenFolderIndexStateCounts() == [.indexed: 2, .notIndexed: 1])
    #expect(try !coverage.execute().isComplete)

    _ = try library.catalog.markFolderMissing(folderID: inside)
    #expect(try library.catalog.chosenFolderIndexStateCounts() == [.indexed: 1, .notIndexed: 1])
}
