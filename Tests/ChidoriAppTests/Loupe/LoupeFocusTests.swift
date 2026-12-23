// Scenarios: features/browsing/loupe-view.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// A window that is never shown can't be the one in front, so a test says whether it is.
private final class PretendWindow: NSWindow {
    var isInFront = true {
        didSet {
            NotificationCenter.default.post(
                name: isInFront ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification,
                object: self
            )
        }
    }

    override var isKeyWindow: Bool { isInFront }
}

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
        loupe.model.loupe?.isZoomed = isZoomed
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
