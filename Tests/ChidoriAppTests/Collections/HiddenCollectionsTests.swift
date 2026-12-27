// Scenarios: "What is in the hidden list" in features/collections/collections-in-the-sidebar.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The heading of the collections as VoiceOver reads it.
@MainActor
private func heading(_ window: OffscreenWindow) async -> String? {
    // SwiftUI has shown the last change by then.
    for _ in 1...3 { await waitUntilMainThreadIsIdle() }
    return window.spokenNames(NSAccessibility.Role(rawValue: "AXHeading")).first { $0.hasPrefix("Collections") }
}

/// The sidebar with a hidden list of this many smart collections, one of them in a collection folder.
@MainActor
private func openHidden(_ count: Int) async throws -> (model: AppModel, window: OffscreenWindow) {
    let model = PreviewFixtures.makeModel()
    let folder = try model.addCollectionFolder("Trips")
    for number in 0..<count {
        try model.addCollection(number == 0 ? "Italy" : "Trip \(number)", in: number == 0 ? folder : nil)
    }
    await model.readCollections()
    let window = OffscreenWindow(LibrarySidebar(model: model), width: 260, height: 500)
    try #require(window.pressButton("Hide Collections"))
    await waitUntil { window.isButtonEnabled("Show Collections") == true }
    return (model, window)
}

extension WindowTests {
    @Test(arguments: [
        (0, "Collections, 0 smart collections"), (1, "Collections, 1 smart collection"),
        (170, "Collections, 170 smart collections"),
    ])
    func theHiddenListSaysHowManyThereAre(count: Int, expected: String) async throws {
        let (_, window) = try await openHidden(count)
        defer { window.close() }
        #expect(await heading(window) == expected)
        #expect(window.tooltips().contains(String(expected.dropFirst("Collections, ".count))))
        // The list itself says it otherwise.
        try #require(window.pressButton("Show Collections"))
        #expect(await heading(window) == "Collections")
    }

    @Test func theHiddenListNamesTheOpenOne() async throws {
        let (model, window) = try await openHidden(3)
        defer { window.close() }
        let italy = try #require(model.collections.tree?.collections.first { $0.name?.text == "Italy" }).id
        await model.openCollection(italy)
        try #require(model.collections.requested == italy)
        #expect(await heading(window) == "Collections, Italy is open")
        #expect(window.tooltips().contains("Italy"))

        // It also has the new name, and the number is back once a folder is open.
        try model.collectionWriter.renameSmartCollection(italy, to: CollectionName("Rome and Venice"))
        await model.readCollections()
        #expect(await heading(window) == "Collections, Rome and Venice is open")
        await model.selectFolder(try #require(model.folderNodes.first).id)
        #expect(await heading(window) == "Collections, 3 smart collections")
    }

    @Test func theHiddenListGivesNoNumberWhileItCanNotBeRead() async throws {
        let (model, window) = try await openHidden(3)
        defer { window.close() }
        #expect(await heading(window) == "Collections, 3 smart collections")
        model.collections.couldNotRead = true
        #expect(await heading(window) == "Collections")
    }

    /// The + stays in its place, and the heading in one line.
    @Test func aLongNameIsCutOff() async throws {
        let name = String(repeating: "Venice and ", count: 20) + "Rome"
        let model = PreviewFixtures.makeModel()
        let id = try model.addCollection(name)
        model.sidebar.showsCollections = false
        let app = await HostedApp(model)
        defer { app.close() }
        await waitUntil { model.collections.isShown }
        await app.settle()
        func frames() throws -> [NSRect] {
            let heading = try #require(try app.element("AXHeading", hasPrefix: "Collections"))
            return [
                try #require(heading.value(forKey: "accessibilityFrame") as? NSRect),
                try #require(try app.buttons()["New Smart Collection or Collection Folder"]),
            ]
        }
        let before = try frames()
        model.selectedSource = .collection(id)
        await app.settle()
        let after = try frames()
        #expect(try app.element("AXHeading", hasPrefix: "Collections, Venice") != nil)
        #expect(after[1] == before[1])
        #expect(after[0].height == before[0].height)
        #expect(after[0].maxX <= after[1].minX)
    }
}
#endif
