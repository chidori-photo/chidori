#if DEBUG
import ChidoriDomain
import ChidoriServices

/// Models and data for indexing, and for the folders it couldn't read.
extension PreviewFixtures {
    @MainActor
    static func makeIndexingModel() -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: true)
            let model = try makeModel(using: environment, selection: .photos)
            guard let contents = model.folderContents, let folder = contents.folder,
                  let snapshot = model.currentSnapshot,
                  let root = snapshot.rootFolder,
                  let volumeStatus = snapshot.volumeStatus else {
                throw PreviewFixtureError.missingFolder("Photos")
            }
            let indexingFolder = try Folder(
                id: folder.id,
                volumeID: folder.volumeID,
                parentID: folder.parentID,
                path: folder.path,
                indexState: .indexing,
                colorLabel: folder.colorLabel
            )
            model.folderContents = OpenFolderContents(
                folder: indexingFolder,
                snapshot: contents.snapshot,
                loadedItems: contents.loadedItems
            )
            model.folderList = FolderList(rows: model.folderRows.map { row in
                row.folder.id == indexingFolder.id
                    ? LibraryFolderRow(folder: indexingFolder, depth: row.depth)
                    : row
            })
            let coverage = try IndexCoverage(
                rootID: root.id,
                indexedFolderCount: 2,
                indexingFolderCount: 1,
                staleFolderCount: 1,
                notIndexedFolderCount: 1,
                activeJob: try IndexJob(
                    id: 1,
                    rootID: root.id,
                    scope: .everything,
                    status: .running
                ),
                chosenFolderCounts: [.indexed: 2, .indexing: 1, .stale: 1, .notIndexed: 1]
            )
            let snapshotWithJob = LibrarySnapshot(
                rootFolder: root,
                coverage: coverage,
                volumeStatus: volumeStatus
            )
            model.currentSnapshot = snapshotWithJob
            model.libraryState = .ready(snapshotWithJob)
            model.libraryWork.begin(.indexing)
            model.indexProgress = IndexProgress(
                finishedFolderCount: 2,
                foundFolderCount: 5,
                mediaCount: 8_200,
                readingFolderIDs: [indexingFolder.id, root.id]
            )
            model.readingFolderIDs = [indexingFolder.id, root.id]
            return model
        } catch {
            return makeFailureModel()
        }
    }

    /// A check of all folders runs, and so does a backup.
    @MainActor
    static func makeCheckingModel() -> AppModel {
        let model = makeModel()
        model.libraryWork.updateCheck(.running)
        model.isBackingUpCatalog = true
        model.catalogBackupStatus = CatalogBackupStatus(folder: backupFolder, lastBackup: .now)
        return model
    }

    /// A disconnect interrupted indexing and the volume is already back.
    @MainActor
    static func makeDisconnectedModel() -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: true)
            let model = try makeModel(using: environment, selection: .photos)
            guard let snapshot = model.currentSnapshot, let root = snapshot.rootFolder else {
                throw PreviewFixtureError.missingFolder("Photos")
            }
            let interrupted = LibrarySnapshot(
                rootFolder: root,
                coverage: try IndexCoverage(
                    rootID: root.id,
                    indexedFolderCount: 2,
                    indexingFolderCount: 0,
                    staleFolderCount: 2,
                    notIndexedFolderCount: 1,
                    activeJob: try IndexJob(
                        id: 1,
                        rootID: root.id,
                        scope: .everything,
                        status: .interrupted
                    ),
                    chosenFolderCounts: [.indexed: 2, .stale: 2, .notIndexed: 1]
                ),
                volumeStatus: snapshot.volumeStatus
            )
            model.currentSnapshot = interrupted
            model.libraryState = .ready(interrupted)
            model.indexingError = .volumeDisconnected
            return model
        } catch {
            return makeFailureModel()
        }
    }

    /// The root folder was just added and nothing is indexed.
    @MainActor
    static func makeNotIndexedModel(
        volume: VolumeAvailability = .available,
        job: IndexJobStatus? = nil,
        isAutomatic: Bool = false
    ) -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: false)
            let model = try makeModel(using: environment, selection: .emptyFolder)
            guard let snapshot = model.currentSnapshot,
                  let root = snapshot.rootFolder,
                  let status = snapshot.volumeStatus,
                  let contents = model.folderContents else {
                throw PreviewFixtureError.missingFolder("Library")
            }
            let folder = try Folder(
                id: root.id,
                volumeID: root.volumeID,
                parentID: nil,
                path: root.path,
                indexState: .notIndexed
            )
            let notIndexed = LibrarySnapshot(
                rootFolder: root,
                coverage: try IndexCoverage(
                    rootID: root.id,
                    indexedFolderCount: 0,
                    indexingFolderCount: 0,
                    staleFolderCount: 0,
                    notIndexedFolderCount: 1,
                    activeJob: try job.map {
                        let scope: IndexScope = isAutomatic ? try .folders([root.id]) : .everything
                        return try IndexJob(
                            id: 1, rootID: root.id, scope: scope, status: $0,
                            isAutomatic: isAutomatic
                        )
                    },
                    chosenFolderCounts: job == nil ? [:] : [.notIndexed: 1]
                ),
                volumeStatus: VolumeStatus(
                    volumeID: status.volumeID,
                    identity: status.identity,
                    availability: volume
                )
            )
            model.currentSnapshot = notIndexed
            model.libraryState = .ready(notIndexed)
            model.folderList = FolderList(rows: [LibraryFolderRow(folder: folder, depth: 0)])
            model.selectedSource = .folder(root.id)
            model.folderContents = OpenFolderContents(
                folder: folder,
                snapshot: contents.snapshot,
                loadedItems: LoadedMediaItems()
            )
            return model
        } catch {
            return makeFailureModel()
        }
    }

    /// A folder tree with every mark, a color label and a folder that nobody has
    /// looked into.
    @MainActor
    static func makeFolderMarksModel() -> AppModel {
        let model = makeNotIndexedModel()
        do {
            func row(
                _ id: Int64,
                _ path: String,
                in parentID: Int64? = 1,
                _ state: IndexState,
                label: ChidoriDomain.Label? = nil,
                wasIndexed: Bool = false,
                failure: FolderFailure? = nil,
                isMissing: Bool = false
            ) throws -> LibraryFolderRow {
                LibraryFolderRow(
                    folder: try Folder(
                        id: id,
                        volumeID: 1,
                        parentID: parentID,
                        path: try RelativePath(path),
                        indexState: state,
                        colorLabel: label,
                        lastCheckedAt: wasIndexed || state == .indexed || state == .stale ? 1_700_000_000_000 : nil,
                        failure: failure,
                        isMissing: isMissing,
                        subfoldersKnown: state != .notIndexed
                    ),
                    depth: path.split(separator: "/").count - 1
                )
            }
            model.folderList = FolderList(rows: [
                try row(1, "Library", in: nil, .indexed),
                try row(2, "Library/Archive", .notIndexed),
                try row(3, "Library/Changed", .stale),
                try row(4, "Library/Deleted", .stale, label: .red, isMissing: true),
                try row(5, "Library/Family holidays at the lake 2024", .indexed, label: .green),
                try row(6, "Library/Locked", .notIndexed, failure: .permissionDenied),
                try row(7, "Library/Trips", .indexing),
                try row(8, "Library/Work", .indexed),
                try row(9, "Library/Work/New", in: 8, .notIndexed),
                try row(10, "Library/Zoo", .indexing),
                try row(11, "Library/Zoo again", .indexing, wasIndexed: true),
                try row(12, "Library/Zoo and more", .indexed),
                try row(13, "Library/Zoo and more/New", in: 12, .indexing),
            ])
            model.readingFolderIDs = [7, 1]
        } catch {
            return makeFailureModel()
        }
        return model
    }

    /// Indexing finished, but some folders couldn't be read. Some names may also
    /// exist in two spellings.
    @MainActor
    /// With a `failure`, the selected folder is one that couldn't be read.
    static func makeFailedFoldersModel(
        nameConflicts: [NameConflict] = [],
        folderCount: Int = 2,
        selection: FolderChoice = .photos,
        failure: FolderFailure? = nil
    ) -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: true)
            let model = try makeModel(using: environment, selection: selection)
            if let failure, let contents = model.folderContents, let folder = contents.folder {
                model.folderContents = OpenFolderContents(
                    folder: try Folder(
                        id: folder.id,
                        volumeID: folder.volumeID,
                        parentID: folder.parentID,
                        path: folder.path,
                        indexState: folder.indexState == .indexed ? .stale : folder.indexState,
                        failure: failure
                    ),
                    snapshot: contents.snapshot,
                    loadedItems: contents.loadedItems
                )
            }
            guard let snapshot = model.currentSnapshot, let root = snapshot.rootFolder else {
                throw PreviewFixtureError.missingFolder("Photos")
            }
            let failed = LibrarySnapshot(
                rootFolder: root,
                coverage: try IndexCoverage(
                    rootID: root.id,
                    indexedFolderCount: 3,
                    indexingFolderCount: 0,
                    staleFolderCount: 1,
                    notIndexedFolderCount: 1,
                    activeJob: nil,
                    failedFolders: failedFolders(count: folderCount),
                    nameConflicts: nameConflicts,
                    chosenFolderCounts: [.indexed: 3, .stale: 1]
                ),
                volumeStatus: snapshot.volumeStatus
            )
            model.currentSnapshot = failed
            model.libraryState = .ready(failed)
            return model
        } catch {
            return makeFailureModel()
        }
    }

    static func failedFolders(count: Int = 2) -> [Folder] {
        let named: [(String, IndexState, FolderFailure)] = [
            ("Library/Archive", .notIndexed, .permissionDenied),
            ("Library/Videos", .stale, .unreadable),
        ]
        let failures = named.prefix(count) + (0..<max(0, count - named.count)).map {
            ("Library/Trips/Roll \($0 + 1)", .notIndexed, .timedOut)
        }
        // `try?` turns an error into nil, and `compactMap` leaves nil out.
        return failures.enumerated().compactMap { index, entry in
            guard let path = try? RelativePath(entry.0) else {
                return nil
            }
            return try? Folder(
                id: Int64(index) + 100,
                volumeID: 1,
                parentID: 1,
                path: path,
                indexState: entry.1,
                failure: entry.2
            )
        }
    }

    static func nameConflicts() -> [NameConflict] {
        let pairs: [(NameConflict.Kind, String, String)] = [
            (.folder, "Library/Photos/Trip", "trip"),
            (.file, "Library/Photos/IMG_0001.JPG", "img_0001.jpg"),
            // The same name with "é" as one character and as "e" plus an accent.
            (.file, "Library/Photos/Caf\u{00E9}.jpg", "Cafe\u{0301}.jpg"),
        ]
        return pairs.compactMap { kind, path, otherName in
            guard let path = try? RelativePath(path) else {
                return nil
            }
            return NameConflict(kind: kind, path: path, otherName: otherName)
        }
    }
}
#endif
