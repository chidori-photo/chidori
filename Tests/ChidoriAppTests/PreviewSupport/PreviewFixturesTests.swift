#if DEBUG
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
@Test func previewFixturesBuildInMemoryLabeledLibrary() async throws {
    let model = PreviewFixtures.makeModel()
    #expect(model.hasStarted)
    #expect(model.folderRows.count >= 3)
    let contents = try #require(model.folderContents)
    #expect(contents.folder?.displayName == "Photos")
    #expect(contents.folder?.colorLabel == .red)
    #expect(contents.items.contains { $0.colorLabel == .red })
    #expect(contents.items.contains { $0.kind == .video && $0.colorLabel == .purple })
    #expect(contents.items.contains { $0.isMissing })
    #expect(!model.thumbnails.states.isEmpty)

    let partial = PreviewFixtures.makeModel(includePartialFolders: true)
    #expect(partial.folderRows.contains { $0.folder.indexState == .notIndexed })
    #expect(partial.folderRows.contains { $0.folder.indexState == .stale })

    let stale = PreviewFixtures.makeModel(selection: .videos, includePartialFolders: true)
    #expect(stale.folderContents?.folder?.indexState == .stale)
    let archive = PreviewFixtures.makeModel(selection: .archive, includePartialFolders: true)
    #expect(archive.folderContents?.folder?.indexState == .notIndexed)
    let empty = PreviewFixtures.makeModel(selection: .emptyFolder, includePartialFolders: true)
    #expect(empty.folderContents?.folder?.indexState == .indexed)
    #expect(empty.folderContents?.items.isEmpty == true)
    let missing = PreviewFixtures.makeModel(selection: .missingFolder, includePartialFolders: true)
    #expect(missing.folderContents?.folder?.isMissing == true)

    let indexing = PreviewFixtures.makeIndexingModel()
    #expect(indexing.isIndexing)
    #expect(indexing.folderContents?.folder?.indexState == .indexing)
    #expect(indexing.scheduledRescansEnabled == false)

    let disconnected = PreviewFixtures.makeDisconnectedModel()
    #expect(disconnected.indexingError == .volumeDisconnected)
    #expect(disconnected.currentSnapshot?.coverage?.activeJob?.status == .interrupted)

    let failed = PreviewFixtures.makeFailedFoldersModel().currentSnapshot?.coverage
    #expect(failed?.failedFolders.count == 2)
    #expect(failed?.activeJob == nil)

    let conflicts = PreviewFixtures.nameConflicts()
    #expect(conflicts.count == 3)
    #expect(PreviewFixtures.makeFailedFoldersModel(nameConflicts: conflicts)
        .currentSnapshot?.coverage?.nameConflicts == conflicts)

    let errors = PreviewFixtures.makeErrorModel()
    #expect(errors.browserError == .loadFailed)
    #expect(errors.labelError == .failed)
    #expect(errors.scheduledRescansEnabled == false)

    if case .noRootFolder = PreviewFixtures.makeNoRootModel().libraryState {
        // expected onboarding state
    } else {
        Issue.record("expected noRootFolder preview state")
    }
    let environment = try PreviewFixtures.makeEnvironment()
    let root = try #require(try environment.catalogStore.rootFolder())
    #expect(root.id == 1)
    let status = try await environment.getVolumeStatus.execute()
    #expect(status.availability == .available)
}


/// The previews are how somebody looks at a change, so they need the photos that look different.
@MainActor
@Test func previewsShowPhotosLikeThoseOfARealLibrary() throws {
    let items = try #require(PreviewFixtures.makeModel().folderContents).items
    func shapes() -> [Double] {
        items.compactMap { item in
            guard case .photo(let photo) = item.metadata, let width = photo.width, let height = photo.height else { return nil }
            return Double(width) / Double(height)
        }
    }
    #expect(shapes().contains { $0 < 1 } && shapes().contains { $0 > 3 })
    #expect(items.contains { $0.rating == .stars(.four) } && items.contains { $0.rating == .rejected })
    #expect(items.contains { $0.kind == .photo && $0.captureDate == nil })
    #expect(items.contains { $0.displayName.count > 30 && $0.displayName.hasPrefix("京都") })
}

/// The preview is how the maintainer looks at the marks, so it must show them all.
@MainActor
@Test func folderMarksPreviewShowsEveryMark() {
    func texts(_ nodes: [OutlineNodeSnapshot<Int64>]) -> [String] {
        nodes.flatMap { [$0.mark?.text].compactMap { $0 } + texts($0.children) }
    }
    let model = PreviewFixtures.makeFolderMarksModel()
    #expect(Set(texts(model.folderNodes) + model.indexingMarks.values.map(\.text)) == [
        "Not indexed", "Partly indexed", "Indexing", "Indexed",
        "Waiting to be indexed", "Partly indexed, the rest is waiting", "Indexed, waiting to be indexed again",
        "Missing", "Couldn't be read", "May have changed",
    ])
}
#endif
