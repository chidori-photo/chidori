import AppKit

/// The badge of a photo that has keywords. No cell shows one yet.
final class KeywordBadge: NSView, NSViewToolTipOwner {
    private(set) var reading: Task<Void, Never>?

    func view(
        _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?
    ) -> String {
        ""
    }
}
