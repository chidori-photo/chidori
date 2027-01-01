// Scenario: The same error again in features/app/voiceover.feature.
#if DEBUG
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

extension WindowTests {
    enum FailingAction: CaseIterable {
        case sort, index
    }

    @Test(arguments: FailingAction.allCases)
    func voiceOverSaysTheSameErrorEachTime(action: FailingAction) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        let model = app.model
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)
        if action == .index {
            model.libraryWork.begin(.rescanningFolder)
        } else {
            // As when another build has changed the catalog.
            let contents = try #require(model.folderContents)
            let folder = try #require(contents.folder)
            model.selectedSource = .folder(999_999)
            model.folderContents = OpenFolderContents(
                folder: try Folder(
                    id: 999_999, volumeID: folder.volumeID, parentID: folder.parentID, path: folder.path,
                    indexState: folder.indexState, lastCheckedAt: folder.lastCheckedAt),
                snapshot: try MediaIDSnapshot(folderID: 999_999, itemIDs: contents.snapshot.itemIDs),
                loadedItems: contents.loadedItems)
        }
        func fail() async -> String? {
            switch action {
            case .sort: await model.setFolderSortOrder(.captureDate)
            case .index: model.perform(.start(.indexEverything), isConfirmed: true)
            }
            return model.sortError?.userMessage ?? model.indexingError?.userMessage
        }
        for _ in 1...2 {
            let error = try #require(await fail())
            #expect(await announcements.said(in: app) == ["Problem: \(error)"])
        }
        app.window.appearance = .init(named: .darkAqua)
        await app.resize(to: .init(width: 1_000, height: 700))
        #expect(await announcements.said(in: app) == [])
    }
}
#endif
