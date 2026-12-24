// Scenario: The same error again in features/app/voiceover.feature.
#if DEBUG
import Testing
@testable import ChidoriApp

extension WindowTests {
    enum FailingAction: CaseIterable {
        case sort, openShuffleSettings, index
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
            model.isRescanning = true
        } else {
            // As when another build has changed the catalog.
            model.selectedFolderID = 999_999
        }
        func fail() async -> String? {
            switch action {
            case .sort: await model.setFolderSortOrder(.captureDate)
            case .openShuffleSettings: _ = await model.makeShuffleSettingsDraft()
            case .index: model.perform(.start(.indexEverything), isConfirmed: true)
            }
            return model.sortError?.userMessage ?? model.indexingError?.userMessage
        }
        for _ in 1...2 {
            let error = try #require(await fail())
            #expect(await announcements.said(in: app) == [error])
        }
        app.window.appearance = .init(named: .darkAqua)
        await app.resize(to: .init(width: 1_000, height: 700))
        #expect(await announcements.said(in: app) == [])
    }
}
#endif
