import AppKit

/// One node of the outline: its symbol, which is the same for all of its kind but can be filled,
/// a truncating title, and then an optional mark, dot and number.
///
/// The number is last, so that all of them end at the same edge, whatever else a row has. Without
/// one, the dot or else the mark is at that edge. "Loading…" comes right after the title, so that
/// only the title makes room for it.
///
/// The title keeps room for three letters. With less than that, what is after it follows it out of view.
///
/// In a list with checkboxes, one takes the place of the symbol. It stays in view, and the title scrolls on
/// behind it.
@MainActor
final class OutlineRowCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("OutlineRowCell")
    static let checkboxReuseIdentifier = NSUserInterfaceItemIdentifier("OutlineCheckboxRowCell")

    private struct Content: Equatable {
        let iconName: String
        let title: String
        let count: OutlineCount?
        let mark: OutlineMark?
        let detail: OutlineDetail?
        let isLoading: Bool
        let toolTip: String?
    }

    private let iconView = NSImageView()
    /// In place of the symbol, if the list has checkboxes.
    let checkbox: OutlineCheckboxView?
    /// Cuts off what is scrolled out of view of the title. Only beside a checkbox: otherwise the row does.
    private let titleArea = NSView()
    private let markView = NSImageView()
    /// What the row shows now. Updates of the tree configure all rows in view,
    /// and most of them don't change.
    private var content: Content?
    private let titleField = NSTextField(labelWithString: "")
    private let loadingField = NSTextField(labelWithString: "")
    private let countField = NSTextField(labelWithString: "")
    private let dotView = OutlineDotView()
    // All of these are 0 for what a row doesn't have, so that the title gets the space. A field
    // without a text takes none by itself.
    private lazy var loadingGap = markView.leadingAnchor.constraint(equalTo: loadingField.trailingAnchor)
    private lazy var markWidth = markView.widthAnchor.constraint(equalToConstant: 0)
    private lazy var markGap = dotView.leadingAnchor.constraint(equalTo: markView.trailingAnchor)
    private lazy var dotWidth = dotView.widthAnchor.constraint(equalToConstant: 0)
    private lazy var countGap = countField.leadingAnchor.constraint(equalTo: dotView.trailingAnchor)
    private lazy var iconStart = iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.spaceBeforeIcon)
    private lazy var titleStart = titleField.leadingAnchor.constraint(equalTo: titleArea.leadingAnchor)

    private static let spaceBeforeIcon: CGFloat = 2
    private static let gapAfterCheckbox: CGFloat = 2
    /// Enough for three letters, or for two Japanese ones and the dots between them.
    static let leastNameWidth: CGFloat = 40
    /// Everything in a row but the title and `OutlinePresentationMetrics.roomAtEnd`: the space before the
    /// symbol, the symbol, the gaps before and after the title, and the space after the number. And 2
    /// points more, because the widths of names are only added up.
    static func spaceBesideName(hasCheckbox: Bool) -> CGFloat {
        spaceBeforeIcon + (hasCheckbox ? OutlineCheckboxView.side + gapAfterCheckbox : OutlinePresentationMetrics.symbolSize + 4)
            + 6 + 4 + 2
    }

    init(frame frameRect: NSRect, hasCheckbox: Bool = false) {
        checkbox = hasCheckbox ? OutlineCheckboxView() : nil
        super.init(frame: frameRect)
        configureSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func configureSubviews() {
        identifier = checkbox == nil ? Self.reuseIdentifier : Self.checkboxReuseIdentifier
        // What is scrolled out of view at either side must not lie beside the highlight.
        clipsToBounds = true
        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.maximumNumberOfLines = 1
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        loadingField.translatesAutoresizingMaskIntoConstraints = false
        loadingField.font = .role(.small)
        // The secondary color would be too pale for small text on the sidebar's gray.
        loadingField.textColor = .labelColor
        loadingField.maximumNumberOfLines = 1
        loadingField.lineBreakMode = .byTruncatingTail
        // The title is cut off first, and this before the number.
        loadingField.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        loadingField.setContentHuggingPriority(.required, for: .horizontal)
        countField.translatesAutoresizingMaskIntoConstraints = false
        countField.font = CountStyle.font
        countField.alignment = .right
        countField.maximumNumberOfLines = 1
        // The title is cut off first.
        countField.setContentCompressionResistancePriority(.required, for: .horizontal)
        countField.setContentHuggingPriority(.required, for: .horizontal)

        dotView.translatesAutoresizingMaskIntoConstraints = false
        for symbolView in [iconView, markView] {
            symbolView.translatesAutoresizingMaskIntoConstraints = false
            symbolView.symbolConfiguration = .init(textStyle: .body, scale: .small)
        }
        // The row's own label says all of it in words, "Red label" instead of "Red".
        // VoiceOver doesn't read these views but the cell inside each.
        for part in [iconView, titleField, loadingField, markView, countField] {
            part.cell?.setAccessibilityElement(false)
        }

        if let checkbox {
            titleArea.clipsToBounds = true
            titleArea.addSubview(titleField)
            addSubview(titleArea)
            addSubview(checkbox)
        } else {
            addSubview(iconView)
            addSubview(titleField)
        }
        addSubview(loadingField)
        addSubview(markView)
        addSubview(dotView)
        addSubview(countField)
        // Weaker than the least width of the title, and stronger than all texts that can be cut off.
        let end = countField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        end.priority = .init(499)
        if let checkbox { place(checkbox) } else { placeIcon() }
        NSLayoutConstraint.activate([
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
            loadingField.centerYAnchor.constraint(equalTo: centerYAnchor),
            loadingGap,
            dotWidth,
            dotView.heightAnchor.constraint(equalToConstant: OutlinePresentationMetrics.dotSize),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),
            markWidth,
            markView.heightAnchor.constraint(equalToConstant: OutlinePresentationMetrics.symbolSize),
            markView.centerYAnchor.constraint(equalTo: centerYAnchor),
            markGap,
            countField.centerYAnchor.constraint(equalTo: centerYAnchor),
            countGap,
            end,
        ])
    }

    private func placeIcon() {
        NSLayoutConstraint.activate([
            iconStart,
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: OutlinePresentationMetrics.symbolSize),
            iconView.heightAnchor.constraint(equalToConstant: OutlinePresentationMetrics.symbolSize),
            titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            titleField.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.leastNameWidth),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: loadingField.leadingAnchor, constant: -6),
        ])
    }

    private func place(_ checkbox: OutlineCheckboxView) {
        checkbox.translatesAutoresizingMaskIntoConstraints = false
        titleArea.translatesAutoresizingMaskIntoConstraints = false
        titleField.lineBreakMode = .byTruncatingTail
        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.spaceBeforeIcon),
            // Also in a row that is higher because its name is edited.
            checkbox.centerYAnchor.constraint(equalTo: topAnchor, constant: OutlinePresentationMetrics.rowHeight / 2),
            checkbox.widthAnchor.constraint(equalToConstant: OutlineCheckboxView.side),
            checkbox.heightAnchor.constraint(equalToConstant: OutlineCheckboxView.side),
            titleArea.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: Self.gapAfterCheckbox),
            titleArea.trailingAnchor.constraint(equalTo: loadingField.leadingAnchor, constant: -6),
            titleArea.topAnchor.constraint(equalTo: topAnchor),
            titleArea.bottomAnchor.constraint(equalTo: bottomAnchor),
            titleArea.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.leastNameWidth),
            titleStart,
            titleField.trailingAnchor.constraint(equalTo: titleArea.trailingAnchor),
        ])
    }

    /// Stands in place of the title and the number while the user edits the title. Only beside a checkbox.
    var editor: NSView? {
        didSet {
            // By now, another cell can have it, or can have had it while this one waited to be used again.
            guard editor !== oldValue || editor.map({ $0.superview !== self }) == true else {
                return
            }
            if oldValue?.superview === self { oldValue?.removeFromSuperview() }
            titleArea.isHidden = editor != nil
            countField.alphaValue = editor == nil ? 1 : 0
            if let editor, let checkbox {
                editor.translatesAutoresizingMaskIntoConstraints = false
                addSubview(editor)
                NSLayoutConstraint.activate([
                    editor.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: Self.gapAfterCheckbox),
                    editor.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                    editor.topAnchor.constraint(equalTo: topAnchor),
                    editor.bottomAnchor.constraint(equalTo: bottomAnchor),
                ])
            }
        }
    }

    /// Shows what is left of the row while the list is scrolled sideways.
    ///
    /// - Parameters:
    ///   - covered: How much of its start is out of view.
    ///   - isScrolled: Whether the list is scrolled at all. Then a name is cut off at its end, because
    ///     letters would jump around with a gap in the middle that gets smaller.
    func scrollSideways(covered: CGFloat, isScrolled: Bool) {
        guard checkbox == nil else {
            if titleStart.constant != -covered { titleStart.constant = -covered }
            return
        }
        if iconStart.constant != Self.spaceBeforeIcon - covered {
            iconStart.constant = Self.spaceBeforeIcon - covered
        }
        let lineBreakMode: NSLineBreakMode = isScrolled ? .byTruncatingTail : .byTruncatingMiddle
        if titleField.lineBreakMode != lineBreakMode {
            titleField.lineBreakMode = lineBreakMode
        }
    }

    var titleText: String {
        titleField.stringValue
    }

    /// The name of the shown symbol, or nil if there is none.
    private(set) var symbolName: String?

    var countText: String? {
        countField.isHidden ? nil : countField.stringValue
    }

    /// - Parameters:
    ///   - isLoading: Whether the row's children are being looked for.
    ///   - toolTip: Nil for one that says what the row shows.
    func configure(
        symbolName iconName: String = "folder",
        title: String,
        count: OutlineCount? = nil,
        mark: OutlineMark? = nil,
        detail: OutlineDetail?,
        isLoading: Bool = false,
        toolTip: String? = nil
    ) {
        let content = Content(
            iconName: iconName, title: title, count: count, mark: mark, detail: detail, isLoading: isLoading,
            toolTip: toolTip)
        guard content != self.content else {
            return
        }
        if iconName != self.content?.iconName {
            iconView.image = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)
        }
        self.content = content
        titleField.stringValue = title
        symbolName = mark?.symbolName
        markView.image = symbolName.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        loadingField.stringValue = isLoading ? "Loading…" : ""
        countField.stringValue = count.map { $0.number.formatted() } ?? ""
        countField.isHidden = count == nil
        dotView.color = detail?.dotColor
        updateColors()

        let (hasMark, hasDot) = (symbolName != nil, detail != nil)
        markWidth.constant = hasMark ? OutlinePresentationMetrics.symbolSize : 0
        dotWidth.constant = hasDot ? OutlinePresentationMetrics.dotSize : 0
        let gap = OutlinePresentationMetrics.gapBeforeNumber
        loadingGap.constant = isLoading && (hasMark || hasDot) ? gap : 0
        markGap.constant = hasMark && hasDot ? gap : 0
        countGap.constant = count != nil && (isLoading || hasMark || hasDot) ? gap : 0
        // The whole name too, because a narrow row cuts it off.
        self.toolTip = toolTip
            ?? [title, count?.spokenText, mark?.text, detail?.text].compactMap { $0 }.joined(separator: "\n")
        // A checkbox says all of it by itself.
        setAccessibilityLabel(checkbox != nil ? nil : OutlineNodeSnapshot<Int>.accessibilityLabel(of: [
            title, count?.spokenText, mark?.text, detail?.text, isLoading ? "loading subfolders" : nil,
        ]))
    }

    /// AppKit sets it when the row is selected or not anymore. It changes the colors of texts
    /// and plain symbols by itself, but not one that was chosen.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColors() }
    }

    /// AppKit calls it when the user turns Increase Contrast on or off, too.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        dotView.hasRing = backgroundStyle == .emphasized
        checkbox?.setColor(backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor)
        // AppKit tells only the views right in the cell.
        if checkbox != nil { titleField.cell?.backgroundStyle = backgroundStyle }
        countField.textColor = CountStyle.color(isHighlighted: backgroundStyle == .emphasized)
        // Without a color, macOS draws a symbol in gray.
        markView.contentTintColor = if content?.mark?.isProblem == true {
            backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
        } else {
            nil
        }
    }
}

/// The dot in the color of a label, or nothing without one.
///
/// Not a symbol in an `NSImageView` like the mark: macOS draws those in white in a highlighted row,
/// and the dot has nothing but its color to say which label it is.
@MainActor
private final class OutlineDotView: NSView {
    var color: NSColor? {
        didSet { needsDisplay = true }
    }
    /// Whether a white ring keeps it apart from what is behind it, which can have the same color.
    var hasRing = false {
        didSet { needsDisplay = true }
    }

    private static let ringWidth = OutlinePresentationMetrics.dotRingWidth

    /// The part of the view that the layout doesn't count, so that a ring moves nothing.
    override var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: Self.ringWidth, left: Self.ringWidth, bottom: Self.ringWidth, right: Self.ringWidth)
    }

    /// AppKit calls it again when light changes to dark or back, for which the colors differ.
    override func draw(_ dirtyRect: NSRect) {
        guard let color else {
            return
        }
        if hasRing {
            NSColor.alternateSelectedControlTextColor.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
        color.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: Self.ringWidth, dy: Self.ringWidth)).fill()
    }
}
