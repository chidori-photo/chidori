// Covers the index actions in the details, from features/indexing/indexing-flow.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

@MainActor
@Test func theDetailsOfferWhatTheToolbarHasNoButtonFor() throws {
    func indexing(_ status: ChangeChecks.Status = .idle) -> AppModel {
        let model = PreviewFixtures.makeIndexingModel()
        model.libraryWork.updateCheck(status)
        return model
    }
    func checking(isLookingForChanges: Bool) -> AppModel {
        let model = PreviewFixtures.makeModel()
        model.libraryWork.updateCheck(.running)
        model.shownCheck.isLookingForChanges = isLookingForChanges
        return model
    }
    func whileAFolderIsChecked(_ model: AppModel) -> AppModel {
        model.libraryWork.begin(.rescanningFolder)
        return model
    }
    let cases: [(String, AppModel, [String])] = [
        ("never indexed", PreviewFixtures.makeNotIndexedModel(), ["Index Everything…"]),
        ("indexing", indexing(), []),
        ("indexing, and a check waits", indexing(.waiting), ["Stop Checking"]),
        ("paused", PreviewFixtures.makeNotIndexedModel(job: .interrupted), ["Resume Indexing", "Abandon Indexing…"]),
        ("paused while a folder is checked",
         whileAFolderIsChecked(PreviewFixtures.makeNotIndexedModel(job: .interrupted)), ["Resume Indexing (gray)", "Abandon Indexing… (gray)"]),
        ("chidori's own job is paused", PreviewFixtures.makeNotIndexedModel(job: .interrupted, isAutomatic: true),
         ["Choose Folders…", "Index Everything…", "Resume Indexing", "Abandon Indexing…"]),
        ("partly indexed", PreviewFixtures.makeModel(),
         ["Check for Changes", "Index Remaining…", "Reindex Everything…"]),
        ("checking", checking(isLookingForChanges: true),
         ["Check for Changes (gray)", "Index Remaining…", "Reindex Everything…", "Stop Checking"]),
        ("reading photos", checking(isLookingForChanges: false),
         ["Check for Changes", "Index Remaining…", "Reindex Everything…", "Stop Reading Photos"]),
        ("all done", PreviewFixtures.makeModel(includePartialFolders: false),
         ["Choose Folders…", "Check for Changes", "Reindex Everything…"]),
        ("NAS away", PreviewFixtures.makeNotIndexedModel(volume: .unavailable), []),
        ("NAS away and paused", PreviewFixtures.makeNotIndexedModel(volume: .unavailable, job: .interrupted),
         ["Abandon Indexing…"]),
    ]
    for (name, model, expected) in cases {
        let details = OffscreenWindow(LibraryDetails(model: model, snapshot: try #require(model.currentSnapshot)) { _ in })
        defer { details.close() }
        // All buttons, so none is there twice.
        let actions = details.spokenNames(.button).filter { $0 != "Show Event Log" }
        #expect(actions.map { details.isButtonEnabled($0) == true ? $0 : "\($0) (gray)" } == expected, "\(name)")
        let menu = model.libraryMenu.joined().map(\.title)
        #expect(actions.allSatisfy(menu.contains), "\(name): the menu bar has them too")
    }
}

extension WindowTests {
    /// The question belongs to the window, so it stays when the popover goes away.
    @Test(arguments: [("Abandon Indexing…", "Abandon Indexing"), ("Index Everything…", "Start Indexing")])
    func aQuestionTakesThePlaceOfTheDetails(action: String, answer: String) async throws {
        let model = PreviewFixtures.makeNotIndexedModel(job: .interrupted, isAutomatic: true)
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        app.window.openForSheets()
        for time in 1...2 {
            model.showDetails()
            await waitUntil { app.window.childWindows?.isEmpty == false }
            await app.settle()
            try press(action, in: try #require(app.window.childWindows?.first))
            await waitUntil { app.window.question != nil && app.window.childWindows?.isEmpty != false }
            await app.settle()
            #expect(model.problems.detailsRequest == nil, "\(time)")
            let question = try #require(app.window.question, "it stays, \(time)")
            let buttons = app.views(NSButton.self, in: question.contentView)
            #expect(buttons.contains { $0.title == answer }, "\(buttons.map(\.title))")
            try #require(buttons.first { $0.title == "Cancel" }).performClick(nil)
            await waitUntil { app.window.question == nil }
            #expect(model.actionToConfirm == nil && !model.isConfirmingAbandon, "\(time)")
        }
    }

    /// What starts or stops at once can be watched there.
    @Test func checkingForChangesLeavesTheDetailsOpen() async throws {
        let model = PreviewFixtures.makeModel()
        model.problems.showDetails()
        model.perform(.start(.checkForChanges))
        #expect(model.problems.detailsRequest != nil)
    }

    /// Presses a button in a popover as VoiceOver does.
    private func press(_ name: String, in popover: NSWindow) throws {
        func search(_ element: NSObject) -> NSObject? {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return nil }
            if element.value(forKey: "accessibilityRole") as? String == "AXButton",
               ["accessibilityLabel", "accessibilityTitle"].contains(where: { element.value(forKey: $0) as? String == name }) {
                return element
            }
            return (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).lazy.compactMap(search).first
        }
        let button = try #require(popover.contentView.flatMap(search), "\(name)")
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
    }
}
#endif
