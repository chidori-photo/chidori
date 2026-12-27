import AppKit

/// The badge of a photo that has keywords: a white tag on a dark square.
final class KeywordBadge: ThumbnailBadge, NSViewToolTipOwner {
    /// The photo that it belongs to. Nil while the badge is hidden.
    var itemID: Int64? {
        didSet {
            if itemID == nil {
                // A hidden view isn't told that the mouse leaves it.
                isUnderMouse = false
            }
            if itemID != oldValue {
                readNames()
            }
        }
    }
    weak var source: AppModel?
    /// The names of the photo's keywords. Only there while the mouse is on the badge, and nil until
    /// they are known.
    private var names: [String]?
    private(set) var reading: Task<Void, Never>?
    private var isUnderMouse = false
    /// Whether it is waiting for the next change of keywords.
    private var isFollowing = false

    init() {
        super.init(.keywordsOnBadge)
        // Its size never changes, so neither do these two. The names are read when the mouse
        // comes, because macOS wants the text of a tooltip at once.
        addTrackingArea(NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
        addToolTip(bounds, owner: self, userData: nil)
    }

    override func mouseEntered(with event: NSEvent) {
        isUnderMouse = true
        readNames()
    }

    override func mouseExited(with event: NSEvent) {
        isUnderMouse = false
        readNames()
    }

    /// Forgets the names, and reads them again if the mouse is there.
    private func readNames() {
        reading?.cancel()
        reading = nil
        names = nil
        guard isUnderMouse, let itemID, let source else {
            return
        }
        followKeywords(of: source)
        reading = Task { [weak self] in
            let names = await source.keywordPaths(ofItem: itemID)
            if !Task.isCancelled {
                self?.names = names
            }
        }
    }

    /// Reads the names again after the next change of keywords, whichever photos it was for: it can
    /// have renamed one of this photo's. The closure `onChange` is called once and before the change,
    /// hence the task.
    private func followKeywords(of source: AppModel) {
        guard !isFollowing else {
            return
        }
        isFollowing = true
        withObservationTracking {
            _ = source.keywordRevision
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.isFollowing = false
                self?.readNames()
            }
        }
    }

    var tooltipText: String { KeywordText.badgeTooltip(names ?? []) }

    func view(
        _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?
    ) -> String {
        tooltipText
    }
}
