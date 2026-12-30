// Scenarios: features/labeling/keyword-list.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let toList = "More Room for Keyword List"
private let toKeywording = "More Room for Keywording"
private let equally = "Share Right Panel Equally"

@MainActor
private func openApp(size: NSSize = HostedApp.smallest, defaults: UserDefaults? = nil) async throws -> HostedApp {
    let model = try PreviewFixtures.makeModel(using: PreviewFixtures.makeEnvironment(), loupeDefaults: defaults)
    try model.createKeywords((100...160).map { "K\($0)" }.joined(separator: ","))
    model.showsRightPanel = true
    let app = await HostedApp(model, size: size)
    try await app.select("beach.jpg")
    await waitUntil { app.hasKeywordBox("K100") && model.shownKeywords?.entries?.count == 2 }
    await app.settle()
    return app
}

@MainActor
private extension HostedApp {
    var edge: PaneEdgeView? { views(PaneEdgeView.self).first { $0.accessibilityLabel() == "Keyword List size" } }

    /// The height of the line above the window's lower edge.
    func line() throws -> CGFloat {
        let edge = try #require(edge)
        return edge.convert(edge.bounds, to: nil).minY + 5
    }

    func mouse(_ type: NSEvent.EventType, y: CGFloat, clicks: Int = 1) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: NSPoint(x: window.frame.width - 100, y: y), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
    }

    func dragLine(by distance: CGFloat) async throws {
        let start = try line()
        let view = try #require(
            try viewUnderMouse(at: NSPoint(x: window.frame.width - 100, y: start)) as? PaneEdgeView)
        view.mouseDown(with: try mouse(.leftMouseDown, y: start))
        view.mouseDragged(with: try mouse(.leftMouseDragged, y: start + distance))
        view.mouseUp(with: try mouse(.leftMouseUp, y: start + distance))
        await settle()
    }

    func isEnabled(_ title: String) throws -> Bool {
        let menu = NSHostingMenu(rootView: PanelSizeMenuItems(model: model))
        menu.update()
        return try #require(menu.items.first { $0.title == title }, "\(title)").isEnabled
    }

    func chooseSize(_ title: String) async throws {
        try #require(try isEnabled(title), "\(title)")
        chooseItem(title, in: PanelSizeMenuItems(model: model))
        await settle()
    }
}

extension WindowTests {
    @Test func theLineInTheRightPanelIsWhereIDragIt() async throws {
        let app = try await openApp()
        defer { app.close() }
        #expect(try app.line() == 250)
        #expect(try !app.isEnabled(equally))
        try await app.dragLine(by: 60)
        #expect(try app.line() == 310)
        // Each half keeps its headings, the field and three rows.
        try await app.dragLine(by: -1_000)
        #expect(try app.line() == SectionShare.keywordList.leastHeight)
        #expect(try app.isInView("Find Keywords") && app.isInView("K100"))
        #expect(try !app.isEnabled(toKeywording))
        try await app.dragLine(by: 1_000)
        #expect(try app.line() == 500 - SectionShare.keywording.leastHeight)
        #expect(try app.isInView("Keywording") && app.isInView("Add Keywords") && app.isInView("Italy > Rome"))
        #expect(try !app.isEnabled(toList))

        try await app.chooseSize(toKeywording)
        #expect(try app.line() == 500 - SectionShare.keywording.leastHeight - 24)
        let edge = try #require(app.edge)
        for clicks in 1...2 {
            edge.mouseDown(with: try app.mouse(.leftMouseDown, y: app.line(), clicks: clicks))
            edge.mouseUp(with: try app.mouse(.leftMouseUp, y: app.line(), clicks: clicks))
        }
        await app.settle()
        #expect(try app.line() == 250)
        try await app.chooseSize(toList)
        #expect(try app.line() == 274)
        try await app.chooseSize(equally)
        #expect(try app.line() == 250)
    }

    /// Neither a keyword more nor other photos, whether the user moved the line or not.
    @Test(arguments: [0.0, 50]) func theLineInTheRightPanelNeverMovesByItself(distance: CGFloat) async throws {
        let app = try await openApp()
        defer { app.close() }
        if distance != 0 { try await app.dragLine(by: distance) }
        let box = try app.keywordBox("K101").frame
        await app.model.addKeywords("K110, K111, K112, K113, K114")
        await waitUntil { app.model.shownKeywords?.entries?.count == 7 }
        await app.settle()
        #expect(try app.line() == 250 + distance)
        #expect(try app.keywordBox("K101").frame == box, "the row under the pointer")
        try await app.select("harbor.jpg")
        await waitUntil { app.model.shownKeywords?.entries?.isEmpty == true }
        await app.settle()
        #expect(try app.line() == 250 + distance)
        #expect(try app.keywordBox("K101").frame == box)
    }

    @Test func thePlaceInTheRightPanelIsRemembered() async throws {
        let name = "chidori-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let size = NSSize(width: 960, height: 900)
        let app = try await openApp(size: size, defaults: defaults)
        try await app.dragLine(by: 150)
        #expect(try app.line() == 600)

        app.model.expandsKeywordList = false
        await app.settle()
        #expect(app.edge == nil)
        for title in [toList, toKeywording, equally] { #expect(try !app.isEnabled(title), "\(title)") }
        app.model.expandsKeywordList = true
        await app.settle()
        #expect(try app.line() == 600)
        // With one of the two, there is still something to share with.
        app.model.expandsKeywording = false
        await app.settle()
        #expect(try app.line() == 600)
        app.model.expandsRecentKeywords = false
        await app.settle()
        #expect(app.edge == nil)
        (app.model.expandsKeywording, app.model.expandsRecentKeywords) = (true, true)
        app.model.toggleRightPanel()
        await app.settle()
        for title in [toList, toKeywording, equally] { #expect(try !app.isEnabled(title), "\(title)") }
        app.model.toggleRightPanel()
        await app.settle()
        #expect(try app.line() == 600)

        await app.resize(to: HostedApp.smallest)
        #expect(try app.line() == 500 - SectionShare.keywording.leastHeight)
        await app.resize(to: size)
        #expect(try app.line() == 600)
        app.close()

        let next = try await openApp(size: size, defaults: defaults)
        defer { next.close() }
        #expect(try next.line() == 600)
        #expect(next.model.sections.sidebar.chosen.isEmpty, "the other side has a line of its own")
    }
}
#endif
