#if DEBUG
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let noon = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
@Test func theWindowShowsTheReportThatWasRead() async {
    let model = StatisticsModel()
    let report = PreviewFixtures.statisticsReport()
    await model.load(at: noon) { report }
    #expect(model.phase == .ready(report, asOf: noon))
}

@MainActor
@Test func statisticsCanBeTriedAgainAfterAFailedRead() async {
    let model = StatisticsModel()
    await model.load(at: noon) { throw CatalogError.storageFailure }
    #expect(model.phase == .unreadable)
    await model.load(at: noon) { PreviewFixtures.statisticsReport() }
    guard case .ready = model.phase else {
        Issue.record("Expected a ready report")
        return
    }
}

@MainActor
@Test func oldNumbersStayUntilNewOnesAreThere() async {
    let model = StatisticsModel()
    let report = PreviewFixtures.statisticsReport()
    await model.load(at: noon) { report }
    #expect(!model.isUpdating)

    await model.load(at: noon + 60) {
        await MainActor.run {
            #expect(model.isUpdating)
            #expect(model.phase == .ready(report, asOf: noon))
        }
        throw CatalogError.storageFailure
    }
    #expect(model.phase == .ready(report, asOf: noon))
    #expect(model.couldNotUpdate)
    #expect(!model.isUpdating)

    await model.load(at: noon + 120) { report }
    #expect(model.phase == .ready(report, asOf: noon + 120))
    #expect(!model.couldNotUpdate)
}

@Test func numbersOfAnotherDaySayWhichOne() {
    let today = StatisticsText.asOf(noon, now: noon + 60)
    let later = StatisticsText.asOf(noon, now: noon + 2 * 86_400)
    #expect(later != today)
    #expect(later.contains(noon.formatted(date: .abbreviated, time: .omitted)))
}

/// The window closes so late that the read still ends with a report.
@MainActor
@Test func statisticsThatAreCanceledShowNothing() async {
    let model = StatisticsModel()
    let report = PreviewFixtures.statisticsReport()
    let task = Task {
        await model.load(at: noon) {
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
