// Covers the volume going away while the window is open, in features/indexing/volume-status.feature.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

@MainActor
private extension HostedApp {
    func hasButton(_ name: String, in places: [NSView]? = nil, inside group: String? = nil) throws -> Bool {
        try controls(Self.buttonRoles, in: places, inside: group)[name] != nil
    }

    /// Looks at the toolbar and at the message, for a library with or without an index.
    func expectVolume(isAway: Bool, isIndexed: Bool, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let toolbar = try #require(window.toolbar).items.filter(\.isVisible).compactMap(\.view)
        #expect(try hasButton("Connect", in: toolbar) == isAway, "toolbar", sourceLocation: sourceLocation)
        #expect(
            try hasButton("Choose Folders…", in: toolbar) == (!isAway && !isIndexed),
            "toolbar", sourceLocation: sourceLocation)
        #expect(try hasButton("Connect", inside: "Messages") == isAway, "message", sourceLocation: sourceLocation)
    }
}

extension WindowTests {
    @Test(arguments: [false, true])
    func theOpenWindowFollowsAVolumeThatGoesAndComesBack(isIndexed: Bool) async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = FakeMountResolver(path: "/Volumes/Test")
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: FakeFileSystem([
                "/Volumes/Test/Library": [FileEntry(name: "Photos", kind: .directory)],
                "/Volumes/Test/Library/Photos": [],
            ]),
            mountResolver: resolver
        )
        try addLibraryRoot(to: environment)
        let model = AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)
        await model.start()
        if isIndexed { await model.indexEverything() }
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.closeForGood() }
        try app.expectVolume(isAway: false, isIndexed: isIndexed)

        for path in [nil, "/Volumes/Test"] {
            resolver.setPath(path)
            await model.lookAtVolume()
            await app.settle()
            try app.expectVolume(isAway: path == nil, isIndexed: isIndexed)
        }
    }
}
#endif
