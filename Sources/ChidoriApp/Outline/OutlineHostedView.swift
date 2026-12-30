import AppKit
import SwiftUI

/// Something of SwiftUI's in a list of AppKit's: the heading above the rows, or what is in a row in place of
/// its name. It is as high as its content needs in its width, and tells when that is another height.
@MainActor
final class OutlineHostedView: NSView {
    private(set) var contentHeight: CGFloat = 0
    var onHeight: (() -> Void)?

    /// - Parameter content: Reads by itself whatever can change in it.
    init(_ content: some View) {
        super.init(frame: .zero)
        let host = NSHostingView(rootView: AnyView(
            content
                .fixedSize(horizontal: false, vertical: true)
                // A moment after the layout that finds it out.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] in self?.setHeight($0) }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)))
        // The first height. It is a guess for a text that needs several lines.
        contentHeight = host.fittingSize.height
        // From now on, it is as large as this view, whatever is in it.
        host.sizingOptions = []
        // SwiftUI would keep its text out from under the window's toolbar.
        host.safeAreaRegions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func setHeight(_ height: CGFloat) {
        if height != contentHeight {
            contentHeight = height
            onHeight?()
        }
    }
}

/// What takes the place of a node's name while the user edits it.
struct OutlineRowEditor<ID> {
    let id: ID
    /// Such as a field, and below it what is wrong with its text. The row gets as high as this needs.
    let content: AnyView
    /// A click on the row, but not on a control in it.
    let onClickBeside: @MainActor () -> Void
}
