// The list of text sizes in DESIGN.md, under Typography.
import AppKit
import SwiftUI
import Testing
@testable import ChidoriApp

/// Measured, because the names of the text styles don't say how large they are on a Mac.
@MainActor
@Test func eachKindOfTextHasTheSizeInTheListInSwiftUIAndAppKit() {
    let sizes: [TextRole: CGFloat] = [
        .title: 17, .heading: 13, .text: 13, .explanation: 12, .small: 11, .smallest: 10,
    ]
    for role in TextRole.allCases {
        let font = NSFont.role(role)
        #expect(font.pointSize == sizes[role], "\(role)")
        // SwiftUI rounds up to a pixel.
        let text = "The same width in both"
        let inSwiftUI = NSHostingView(rootView: Text(text).font(.role(role)).fixedSize()).fittingSize.width
        let inAppKit = NSAttributedString(string: text, attributes: [.font: font]).size().width
        #expect(abs(inSwiftUI - inAppKit) <= 1, "\(role): \(inSwiftUI), \(inAppKit)")
    }
}
