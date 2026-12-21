import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
@Test func previewFixturesBuildInMemoryLabeledLibrary() throws {
    let model = PreviewFixtures.makeModel()
    #expect(model.hasStarted)
    #expect(model.folderRows.count >= 3)
    let contents = try #require(model.folderContents)
    #expect(contents.folder.displayName == "Photos")
    #expect(contents.folder.colorLabel == .red)
    #expect(contents.items.contains { $0.colorLabel == .red })
    #expect(contents.items.contains { $0.kind == .video && $0.colorLabel == .purple })
    #expect(contents.items.contains { $0.isMissing })
    #expect(!model.thumbnailStates.isEmpty)

    let partial = PreviewFixtures.makeModel(includePartialFolders: true)
    #expect(partial.folderRows.contains { $0.folder.indexState == .notIndexed })
    #expect(partial.folderRows.contains { $0.folder.indexState == .stale })

    let stale = PreviewFixtures.makeModel(selection: .videos, includePartialFolders: true)
    #expect(stale.folderContents?.folder.indexState == .stale)
    let archive = PreviewFixtures.makeModel(selection: .archive, includePartialFolders: true)
    #expect(archive.folderContents?.folder.indexState == .notIndexed)

    if case .noRootFolder = PreviewFixtures.makeNoRootModel().libraryState {
        // expected onboarding state
    } else {
        Issue.record("expected noRootFolder preview state")
    }
    let environment = PreviewFixtures.makeEnvironment()
    let root = try #require(try environment.catalogStore.rootFolder())
    #expect(root.id == 1)
    let status = try environment.getVolumeStatus.execute()
    #expect(status.availability == .available)
}
