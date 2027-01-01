// Scenarios: features/browsing/loupe-view.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private func openLoupe(_ loader: NumberedPhotoLoader, at number: Int) async throws -> HostedApp {
    let app = await HostedApp(try makeLoupeModel(loader), size: NSSize(width: 760, height: 700))
    try await app.showNumberedPhotos(20)
    app.model.selectItem(Int64(10_000 + number))
    app.model.openLoupe()
    await waitUntil { app.largePhoto != nil }
    return app
}

@MainActor
private extension HostedApp {
    /// Whether the button for zooming can be pressed. Nil without one.
    var isZoomButtonEnabled: Bool? {
        let names = try? controls(["AXButton"], named: { button in
            let label = button.value(forKey: "accessibilityLabel") as? String ?? ""
            let isEnabled = button.value(forKey: "accessibilityEnabled") as? Bool == true
            return "\(label) \(isEnabled)"
        }).keys
        return names?.first { $0.hasPrefix("Zoom to ") }?.hasSuffix("true")
    }
}

extension WindowTests {
    @Test func theZoomButtonFitsAPhotoThatCouldNotBeLoaded() async throws {
        let loader = NumberedPhotoLoader()
        loader.fail("photo-2.jpg", with: .damaged)
        let app = try await openLoupe(loader, at: 1)
        defer { app.close() }
        await waitUntil { app.sharpNumber == 1 }
        app.model.toggleLoupeZoom()
        #expect(app.model.loupeLevel == .full)
        try await app.press(.right)
        await waitUntil { app.isZoomButtonEnabled == false }
        #expect(app.model.loupeLevel == .fit, "it is shown whole")
        try await app.press(.right)
        await waitUntil { app.sharpNumber == 3 }
        #expect(app.model.loupeLevel == .full, "the zoom stays for the next photo")
    }

    @Test(arguments: [LargePhotoError.damaged, .tooSlow])
    func aPhotoThatCouldNotBeLoadedCannotBeZoomed(error: LargePhotoError) async throws {
        let loader = NumberedPhotoLoader()
        loader.fail("photo-2.jpg", with: error)
        let app = try await openLoupe(loader, at: 2)
        defer { app.close() }
        let message = try #require(LoupeText.messageBelowPhoto(for: error))
        await waitUntil { (try? app.texts().contains(message)) == true }
        // The toolbar is drawn separately, so it can still show the state before.
        await waitUntil { app.isZoomButtonEnabled == false && app.largePhoto?.cursor == .arrow }
        try await app.press(.space)
        #expect(app.model.loupe?.level == .fit, "or the next photo would open at 100%")

        try await app.press(.right)
        await waitUntil { app.sharpNumber == 3 && app.isZoomButtonEnabled == true }
        #expect(app.largePhoto?.cursor != .arrow)

        guard error == .tooSlow else { return }
        try await app.press(.left)
        await waitUntil { app.isZoomButtonEnabled == false }
        // One that is still loading isn't the one that failed.
        let gate = AppTestGate()
        defer { gate.open() }
        loader.block(with: gate)
        app.model.selectItem(10_010)
        await waitUntil {
            app.largePhoto?.accessibilityLabel()?.hasPrefix("photo-10.jpg") == true && app.isZoomButtonEnabled == true
        }
        #expect(app.sharpNumber != 10)
        gate.open()

        app.model.selectItem(10_002)
        await waitUntil { app.isZoomButtonEnabled == false }
        loader.fail("photo-2.jpg", with: nil)
        try await app.pressButton("Try Again")
        await waitUntil { app.sharpNumber == 2 && app.isZoomButtonEnabled == true }
    }

    /// The photo is there, but not every pixel of it.
    @Test func iCanLeave100PercentWhenThatFailed() async throws {
        let loader = NumberedPhotoLoader()
        let app = try await openLoupe(loader, at: 2)
        defer { app.close() }
        await waitUntil { app.sharpNumber == 2 }
        loader.fail("photo-2.jpg", with: .tooSlow)
        try await app.press(.space)
        await waitUntil { (try? app.buttons().keys.contains("Try Again")) == true }
        #expect(app.isZoomButtonEnabled == true)
        try await app.press(.space)
        #expect(app.model.loupe?.level == .fit)
    }

    @Test func holdingSpaceZoomsOnce() async throws {
        let app = try await openLoupe(NumberedPhotoLoader(), at: 1)
        defer { app.close() }
        for isRepeat in [false, true, true] {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: app.window.windowNumber, context: nil, characters: " ",
                charactersIgnoringModifiers: " ", isARepeat: isRepeat, keyCode: 49))
            app.largePhoto?.keyDown(with: event)
            #expect(app.model.loupe?.level == .full)
        }
    }
}
#endif
