// Scenarios: features/browsing/loupe-view.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

extension WindowTests {
    /// SwiftUI decides when a view that it has replaced leaves the window, and that differs
    /// between versions of macOS. This puts the old one back, in front of the new one.
    @Test(arguments: [true, false])
    func photosThatAreGoneDoNotGetTheKeyboard(opensLoupe: Bool) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        try await app.showPhotos(20)
        app.model.selectItem(10_002)
        if !opensLoupe { app.model.openLoupe() }
        await app.settle()
        func photos(inLoupe: Bool) throws -> NSView { try inLoupe ? #require(app.largePhoto) : app.grid() }
        // SwiftUI puts each AppKit view into one of its own.
        let old = try #require(sequence(first: photos(inLoupe: !opensLoupe), next: \.superview).first {
            "\(type(of: $0))".contains("PlatformViewHost")
        })
        let parent = try #require(old.superview)
        opensLoupe ? app.model.openLoupe() : app.model.closeLoupe()
        await app.settle()
        parent.addSubview(old, positioned: .below, relativeTo: nil)
        let new = try #require(opensLoupe ? app.largePhoto : app.grid())

        app.window.makeFirstResponder(nil)
        app.model.panels?.focusPhotos()
        #expect(app.window.firstResponder === new)
    }

    /// SwiftUI leaves what it replaces in the window while that is animated, and shows the same
    /// view again if it comes back meanwhile. The old grid was in the way then, and once it was
    /// back, nothing gave it the keyboard. On GitHub's Mac this happened without an animation.
    @Test func thePhotosThatOthersReplaceAreGoneAtOnce() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        try await app.showPhotos(20)
        app.model.selectItem(10_002)
        await app.settle()
        // It would take hours.
        let animation = Animation.linear(duration: 10_000)
        withAnimation(animation) { app.model.openLoupe() }
        await app.settle()
        let collections = app.views(ThumbnailCollectionView.self).map { $0.accessibilityLabel() }
        #expect(collections == ["Filmstrip"])
        app.expectKeyboard(in: try #require(app.largePhoto))
        withAnimation(animation) { app.model.closeLoupe() }
        await app.settle()
        #expect(app.largePhoto == nil)
        app.expectKeyboard(in: try app.grid(), "after Loupe view")
    }
}
#endif
