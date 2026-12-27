import AppKit

/// The badge of a photo that has keywords: a white tag on a dark square, over the lower right
/// corner of the photo (The Badge Rule in DESIGN.md).
///
/// It leaves clicks to the collection view behind it, as the rest of the cell does. All badges
/// share one picture, so nothing is drawn while scrolling.
final class KeywordBadge: NSView, NSViewToolTipOwner {
    static let side: CGFloat = 16
    /// How far it is from the edges of the photo. The outline of a selected one is in between.
    static let inset: CGFloat = 4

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
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        // Its size never changes, so neither do these two. The names are read when the mouse
        // comes, because macOS wants the text of a tooltip at once.
        addTrackingArea(NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
        addToolTip(bounds, owner: self, userData: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    // A layer with a picture and not `draw`, which would draw each badge anew.
    override var wantsUpdateLayer: Bool { true }

    /// AppKit calls it again when the appearance changes, also for Increase Contrast.
    override func updateLayer() {
        // Over a white photo, the lighter one still has a contrast of 7:1 to the symbol.
        layer?.backgroundColor = NSColor.black.withAlphaComponent(CountStyle.increasesContrast() ? 1 : 0.65).cgColor
        layer?.contents = Self.symbol
    }

    /// As large as the badge, so that it fits at every resolution.
    private static let symbol: Any? = {
        guard let tag = PlaceholderSymbol.keywordsOnBadge.image else {
            return nil
        }
        let picture = NSImage(size: NSSize(width: side, height: side), flipped: false) { area in
            // Whole points, so that no pixel is only half covered.
            tag.draw(at: NSPoint(
                x: ((area.width - tag.size.width) / 2).rounded(), y: ((area.height - tag.size.height) / 2).rounded()),
                from: .zero, operation: .sourceOver, fraction: 1)
            NSColor.white.set()
            area.fill(using: .sourceAtop)
            return true
        }
        return picture.layerContents(forContentsScale: 2)
    }()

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

    func view(
        _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?
    ) -> String {
        KeywordText.badgeTooltip(names ?? [])
    }
}
