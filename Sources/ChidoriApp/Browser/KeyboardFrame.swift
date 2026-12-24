import AppKit

/// Draws a frame along its edges while the photos in it have the keyboard: the grid, the
/// filmstrip or the large photo.
///
/// AppKit's own focus ring would be drawn around the scrolled content, most of which is
/// out of view.
class KeyboardFrame: NSView {
    nonisolated static let width: CGFloat = 2

    /// Whether keys go to the photos while their window is in front.
    var hasKeyboard = false {
        didSet { showFocus() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var wantsUpdateLayer: Bool { true }

    /// AppKit also calls this when the appearance changes, so the color fits it. The
    /// grid outlines selected photos with the same one.
    override func updateLayer() {
        layer?.borderColor = NSColor.controlAccentColor.cgColor
    }

    private func showFocus() {
        layer?.borderWidth = hasKeyboard && window?.isKeyWindow == true ? Self.width : 0
    }

    // In a corner of the window, the frame has to be as round as that, or the window would
    // cut it off. `containerConcentric` lets macOS work the radius out: 0 elsewhere.

    @available(macOS 27, *)
    override var cornerConfiguration: NSViewCornerConfiguration? {
        .corners(radius: .containerConcentric)
    }

    @available(macOS 27, *)
    override func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        guard let radii = effectiveCornerRadii else {
            return
        }
        let corners: [(CACornerMask, CGFloat)] = [
            (.layerMinXMaxYCorner, radii.topLeft), (.layerMaxXMaxYCorner, radii.topRight),
            (.layerMinXMinYCorner, radii.bottomLeft), (.layerMaxXMinYCorner, radii.bottomRight),
        ]
        layer?.maskedCorners = CACornerMask(corners.filter { $0.1 > 0 }.map(\.0))
        layer?.cornerRadius = corners.map(\.1).max() ?? 0
    }

    /// While another window is in front, that one has the keyboard.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let newWindow {
                center.addObserver(self, selector: #selector(keyWindowDidChange), name: name, object: newWindow)
            }
        }
    }

    /// The photos can have the keyboard before this view is in their window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        showFocus()
    }

    @objc private func keyWindowDidChange(_ notification: Notification) {
        showFocus()
    }
}
