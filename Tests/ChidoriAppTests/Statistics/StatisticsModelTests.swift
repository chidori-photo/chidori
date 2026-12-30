#if DEBUG
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
@Test func theWindowShowsTheReportThatWasRead() async {
    let model = StatisticsModel()
    let report = PreviewFixtures.statisticsReport()
    await model.load { report }
    #expect(model.phase == .ready(report))
}

@MainActor
@Test func statisticsCanBeTriedAgainAfterAFailedRead() async {
    let model = StatisticsModel()
    await model.load { throw CatalogError.storageFailure }
    #expect(model.phase == .unreadable)
    await model.load { PreviewFixtures.statisticsReport() }
    guard case .ready = model.phase else {
        Issue.record("Expected a ready report")
        return
    }
}

/// The window closes so late that the read still ends with a report.
@MainActor
@Test func statisticsThatAreCanceledShowNothing() async {
    let model = StatisticsModel()
    let report = PreviewFixtures.statisticsReport()
    let task = Task {
        await model.load {
            withUnsafeCurrentTask { $0?.cancel() }
            return report
        }
    }
    await task.value
    #expect(model.phase == .loading)
}

@MainActor
@Test func theWindowOpensAFolderFromABar() async throws {
    let model = PreviewFixtures.makeModel()
    await waitUntil { model.openContents != nil }
    let folder = try #require(model.folderRows.first { $0.folder.path.displayPath == "Library/Videos" }?.folder)
    var openedWindow = false
    #expect(model.showStatisticsFolder(folder.id, showWindow: { openedWindow = true }) == nil)
    #expect(openedWindow)
    await waitUntil { model.openContents?.folder?.id == folder.id }

    #expect(model.showStatisticsFolder(999_999, showWindow: {}) == .folderGone)
    let startupFailure = PreviewFixtures.makeStartupFailureModel()
    #expect(startupFailure.showStatisticsFolder(folder.id, showWindow: {}) == .noLibrary)
}

@MainActor
@Test func theWindowShowsAKeywordInTheKeywordListFromABar() async throws {
    let model = PreviewFixtures.makeModel()
    await model.readKeywordTree()
    let keyword = try #require(model.keywordTree?.keywords.first)
    var openedWindow = false
    #expect(model.showStatisticsKeyword(keyword.id, showWindow: { openedWindow = true }) == nil)
    #expect(openedWindow)
    #expect(model.showsRightPanel)
    #expect(model.expandsKeywordList)
    #expect(model.keywordList.highlighted == keyword.id)
    #expect(model.keywordList.rows.contains { $0.keywordID == keyword.id })
    #expect(model.showStatisticsKeyword(999_999, showWindow: {}) == .keywordGone)
}
#endif
