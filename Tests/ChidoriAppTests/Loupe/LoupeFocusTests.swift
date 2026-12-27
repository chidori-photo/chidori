// Scenarios: features/browsing/loupe-view.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// Loupe view beside a text field.
@MainActor
private struct LoupeWindow {
    let model: AppModel
    let window: PretendWindow
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))

    init(photo name: String?) async throws {
        model = try makeLoupeModel(NumberedPhotoLoader())
        let contents = try #require(model.folderContents)
        model.selectItem(contents.items.first { $0.displayName == name }?.id)
        model.loupe = LoupeState()
        window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
            styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isInFront = true
        window.contentView = NSHostingView(rootView: LoupeView(model: model, contents: contents))
        window.contentView?.addSubview(field)
        window.layoutIfNeeded()
        let shown = window
        await waitUntil { Self.photo(in: shown)?.window != nil }
    }

    private static func photo(in window: NSWindow) -> LoupePhotoView? {
        func find(_ view: NSView) -> LoupePhotoView? {
            view as? LoupePhotoView ?? view.subviews.lazy.compactMap(find).first
        }
        return window.contentView.flatMap(find)
    }

    func photo() throws -> LoupePhotoView {
        try #require(Self.photo(in: window))
    }

    /// The view around the photo that has a frame now.
    func framed() throws -> NSView? {
        window.layoutIfNeeded()
        return sequence(first: try photo(), next: \.superview).first { ($0.layer?.borderWidth ?? 0) > 0 }
    }
}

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

    @Test(arguments: ["beach.jpg", "clip.mkv", nil])
    func iSeeWhetherTheLargePhotoHasTheKeyboard(name: String?) async throws {
        let loupe = try await LoupeWindow(photo: name)
        defer { loupe.window.close() }
        let photo = try loupe.photo()
        try #require(loupe.window.firstResponder === photo)
        #expect(try loupe.framed() != nil)
        loupe.window.makeFirstResponder(loupe.field)
        #expect(try loupe.framed() == nil)
        loupe.window.makeFirstResponder(photo)
        #expect(try loupe.framed() != nil)
        // As when the settings are in front.
        loupe.window.isInFront = false
        #expect(try loupe.framed() == nil)
        loupe.window.isInFront = true
        #expect(try loupe.framed() != nil)
        loupe.window.isInFront = false
        loupe.window.makeFirstResponder(loupe.field)
        loupe.window.isInFront = true
        #expect(try loupe.framed() == nil)
    }

    @Test(arguments: [false, true])
    func theFrameCoversNothingOfThePhotoAndMovesNothing(isZoomed: Bool) async throws {
        let loupe = try await LoupeWindow(photo: "beach.jpg")
        defer { loupe.window.close() }
        loupe.model.loupe?.level = isZoomed ? .full : .fit
        let photo = try loupe.photo()
        let area = try #require(photo.enclosingScrollView)
        if isZoomed {
            await waitUntil { photo.frame.width > area.frame.width }
        }
        let framed = try #require(try loupe.framed())
        let width = try #require(framed.layer).borderWidth
        #expect(width >= 2)
        let inside = framed.convert(framed.bounds, to: nil).insetBy(dx: width, dy: width)
        // The scroll view draws nothing outside of itself.
        #expect(area.contentView.clipsToBounds)
        #expect(inside.contains(area.convert(area.bounds, to: nil)))
        let before = photo.convert(photo.bounds, to: nil)
        loupe.window.makeFirstResponder(loupe.field)
        try #require(try loupe.framed() == nil)
        #expect(photo.convert(photo.bounds, to: nil) == before)
    }
}
#endif
