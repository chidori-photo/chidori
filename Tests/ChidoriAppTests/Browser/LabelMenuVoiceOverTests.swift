// Scenarios: features/labeling/color-labels.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

extension WindowTests {
    /// VoiceOver reads the label of a control, and its title only without one.
    @Test(arguments: [false, true])
    func voiceOverSaysWhatTheLabelMenuIsForAndWhichLabelIsSet(isLoupe: Bool) async throws {
        let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        for (name, label) in [("beach.jpg", "Red label"), ("sunset.jpg", "Yellow label"), ("missing.jpg", "No label")] {
            try await app.select(name)
            if isLoupe { app.model.openLoupe() }
            await waitUntil { (app.largePhoto != nil) == isLoupe }
            await app.settle()
            let menus = try app.controls(["AXMenuButton", "AXPopUpButton"], named: { menu in
                func text(_ key: String) -> String {
                    let value = menu.value(forKey: key)
                    return (value as? NSAttributedString)?.string ?? value as? String ?? ""
                }
                let spoken = text("accessibilityLabel")
                return "\(spoken.isEmpty ? text("accessibilityTitle") : spoken): \(text("accessibilityValue"))"
            }).keys
            #expect(menus.contains("Color label for \(name): \(label)"), "\(menus)")
        }
    }
}
#endif
