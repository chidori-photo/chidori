import AppKit
import Foundation
import ChidoriDomain
import ChidoriServices

/// The square with the thumbnail or symbol.
///
/// A layer keeps plain colors that were worked out once, while an `NSColor` such
/// as `quaternaryLabelColor` differs between light and dark mode. So the view
/// sets them again when AppKit reports a new appearance, which it doesn't do for
/// cells that only scroll.
private final class ThumbnailSquareView: NSImageView {
    var isOutlined = false {
        didSet {
            if isOutlined != oldValue {
                updateLayerColors()
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
    }

    func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.borderWidth = isOutlined ? 2 : 0
        }
    }
}

/// The whole cell, as VoiceOver sees it.
private final class ThumbnailCellView: NSView {
    var onPress: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return onPress != nil
    }
}

/// Recycled grid cell showing one media item's thumbnail or generic tile.
final class ThumbnailCollectionItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ThumbnailCollectionItem")

    private let thumbnailView = ThumbnailSquareView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")
    private var configuredItem: MediaItem?
    private var configuredState: ThumbnailState?
    private var configuredSide: Double?
    private var nameHeightConstraint: NSLayoutConstraint?
    private var captionHeightConstraint: NSLayoutConstraint?
    /// What the line below the photo says.
    private var captionDetail = ""
    private var captionLabel: Label?
    private var configuredPlaceholderID: Int64?
    private var configuredUnavailableID: Int64?
    private(set) var representedItemID: Int64?
    /// Selects the item for VoiceOver, like a click with these keys held down.
    var onAccessibilityClick: ((Int64, NSEvent.ModifierFlags) -> Void)?

    enum SelectionState {
        case none
        case selected
        /// The one of several selected items that Loupe view and the details show.
        case active
    }

    /// Set instead of `isSelected`, which belongs to the collection view's own
    /// selection (`ThumbnailCollectionView`).
    var selectionState = SelectionState.none {
        didSet {
            if selectionState != oldValue {
                updateSelectionAppearance()
                updateCaption()
            }
        }
    }

    private func updateSelectionAppearance() {
        let isSelected = selectionState != .none
        let isActive = selectionState == .active
        thumbnailView.isOutlined = isSelected
        // The active one also has a filled name, as selected files do in Finder. So
        // it differs by more than color, and nothing covers the photo. The filmstrip
        // has no names and fills its only line.
        nameLabel.drawsBackground = isActive
        nameLabel.backgroundColor = .selectedContentBackgroundColor
        stateLabel.drawsBackground = isActive && !showsName
        stateLabel.backgroundColor = .selectedContentBackgroundColor
        nameLabel.textColor = isActive ? .alternateSelectedControlTextColor : .labelColor
        view.setAccessibilitySelected(isSelected)
        view.setAccessibilityValue(isActive ? "Active" : nil)
        view.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: isSelected ? "Remove from Selection" : "Add to Selection") { [weak self] in
                self?.clickForAccessibility(.command) ?? false
            },
        ])
    }

    private func clickForAccessibility(_ modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let representedItemID, let onAccessibilityClick else {
            return false
        }
        onAccessibilityClick(representedItemID, modifiers)
        return true
    }

    override func loadView() {
        let root = ThumbnailCellView()
        root.onPress = { [weak self] in
            _ = self?.clickForAccessibility([])
        }
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.wantsLayer = true
        thumbnailView.updateLayerColors()
        // Fills symbols, which are template images. Photos keep their colors.
        thumbnailView.contentTintColor = .secondaryLabelColor

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.alignment = .center

        stateLabel.translatesAutoresizingMaskIntoConstraints = false

        // The photo's own label says all of it. VoiceOver doesn't read these views but the
        // cell inside each.
        for part in [thumbnailView, nameLabel, stateLabel] {
            part.cell?.setAccessibilityElement(false)
        }

        root.addSubview(thumbnailView)
        root.addSubview(nameLabel)
        root.addSubview(stateLabel)
        // The thumbnail grows and shrinks with the cell, so nothing else has to know
        // its size while the window is resized. Almost required: a new cell has no
        // width yet, but the size of the picture in it must not count.
        let widthConstraint = thumbnailView.widthAnchor.constraint(
            equalTo: root.widthAnchor, constant: -2 * ThumbnailGridMetrics.margin)
        widthConstraint.priority = NSLayoutConstraint.Priority(999)
        // Fixed heights, because some scripts and emoji make a line taller.
        let nameHeight = nameLabel.heightAnchor.constraint(
            equalToConstant: ThumbnailGridMetrics.nameHeight)
        let captionHeight = stateLabel.heightAnchor.constraint(
            equalToConstant: ThumbnailGridMetrics.captionHeight)
        nameHeightConstraint = nameHeight
        captionHeightConstraint = captionHeight
        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(
                equalTo: root.topAnchor, constant: ThumbnailGridMetrics.margin),
            thumbnailView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            widthConstraint,
            thumbnailView.heightAnchor.constraint(equalTo: thumbnailView.widthAnchor),
            nameLabel.topAnchor.constraint(
                equalTo: thumbnailView.bottomAnchor, constant: ThumbnailGridMetrics.margin),
            nameLabel.leadingAnchor.constraint(equalTo: thumbnailView.leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: thumbnailView.trailingAnchor),
            nameHeight,
            stateLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor),
            stateLabel.leadingAnchor.constraint(equalTo: thumbnailView.leadingAnchor),
            stateLabel.trailingAnchor.constraint(equalTo: thumbnailView.trailingAnchor),
            captionHeight,
        ])
        self.view = root
    }

    /// Cache key includes content identity so a rescan that changes bytes for
    /// the same catalog item ID cannot serve a stale decoded image.
    nonisolated static func imageCacheKey(item: MediaItem, data: Data) -> NSString {
        "\(item.id)|\(item.modifiedAt)|\(item.fileSize)|\(item.path.canonicalKey)|\(data.count)|\(data.hashValue)" as NSString
    }

    private var showsName: Bool {
        ThumbnailGridMetrics.showsName(side: configuredSide ?? ThumbnailGridMetrics.filmstripSide)
    }

    /// Remembers the size, which comes from the cell's width. In the filmstrip's
    /// size, the line with label and state takes the place of the name.
    private func use(side: Double) {
        guard configuredSide != side else {
            return
        }
        configuredSide = side
        nameLabel.isHidden = !showsName
        nameHeightConstraint?.constant = showsName ? ThumbnailGridMetrics.nameHeight : 0
        captionHeightConstraint?.constant = showsName
            ? ThumbnailGridMetrics.captionHeight
            : ThumbnailGridMetrics.filmstripCaptionHeight
    }

    /// Shows a lightweight placeholder until the visible snapshot item's
    /// metadata page arrives, while still tracking its ID for cancellation.
    func configurePlaceholder(
        itemID: Int64,
        thumbnailSide: Double = ThumbnailGridMetrics.defaultSide
    ) {
        if configuredPlaceholderID == itemID,
           configuredItem == nil,
           configuredSide == thumbnailSide {
            return
        }
        configuredPlaceholderID = itemID
        configuredUnavailableID = nil
        configuredItem = nil
        configuredState = nil
        use(side: thumbnailSide)
        representedItemID = itemID
        show(PlaceholderSymbol.photo)
        nameLabel.stringValue = "Loading…"
        setCaption(detail: showsName ? "" : "Loading", label: nil)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        updateSelectionAppearance()
        view.setAccessibilityLabel("Loading media item")
    }

    /// Shows a terminal unavailable tile when metadata cannot be loaded for a
    /// snapshot ID (catalog read failure or a vanished row).
    func configureUnavailable(
        itemID: Int64,
        thumbnailSide: Double = ThumbnailGridMetrics.defaultSide
    ) {
        if configuredUnavailableID == itemID,
           configuredItem == nil,
           configuredSide == thumbnailSide {
            return
        }
        configuredUnavailableID = itemID
        configuredPlaceholderID = nil
        configuredItem = nil
        configuredState = nil
        use(side: thumbnailSide)
        representedItemID = itemID
        show(PlaceholderSymbol.warning)
        nameLabel.stringValue = "Unavailable"
        setCaption(detail: showsName ? "" : "Unavailable", label: nil)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        updateSelectionAppearance()
        view.setAccessibilityLabel("Unavailable media item")
    }

    func configure(
        item: MediaItem,
        state: ThumbnailState?,
        imageCache: NSCache<NSString, NSImage>? = nil,
        thumbnailSide: Double = ThumbnailGridMetrics.defaultSide
    ) {
        if configuredItem == item,
           configuredState == state,
           configuredPlaceholderID == nil,
           configuredUnavailableID == nil,
           configuredSide == thumbnailSide {
            return
        }
        configuredItem = item
        configuredState = state
        configuredPlaceholderID = nil
        configuredUnavailableID = nil
        use(side: thumbnailSide)
        representedItemID = item.id
        nameLabel.stringValue = item.displayName
        let kindText: String
        switch item.kind {
        case .photo:
            kindText = "Photo"
        case .video:
            kindText = "Video"
        case .unsupported:
            kindText = "Unsupported"
        }
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        updateSelectionAppearance()

        if item.isMissing {
            show(PlaceholderSymbol.warning)
            setCaption(detail: "Missing", label: item.colorLabel)
            view.setAccessibilityLabel(
                ColorLabelText.accessibilityLabel(
                    parts: [item.displayName, "Missing"],
                    label: item.colorLabel
                )
            )
            return
        }
        switch item.kind {
        case .unsupported:
            show(PlaceholderSymbol.document)
            setCaption(detail: "Unsupported", label: item.colorLabel)
            view.setAccessibilityLabel(
                ColorLabelText.accessibilityLabel(
                    parts: [item.displayName, "Unsupported"],
                    label: item.colorLabel
                )
            )
        case .photo, .video:
            let detail: String
            switch state {
            case .loaded(let data):
                let cacheKey = Self.imageCacheKey(item: item, data: data)
                if let cached = imageCache?.object(forKey: cacheKey) {
                    show(photo: cached)
                    detail = ""
                } else if let image = NSImage(data: data) {
                    imageCache?.setObject(image, forKey: cacheKey, cost: data.count)
                    show(photo: image)
                    detail = ""
                } else {
                    show(PlaceholderSymbol.photo)
                    detail = "Unavailable"
                }
            case .unavailable:
                show(PlaceholderSymbol.photo)
                detail = "Unavailable"
            case .loading, .none:
                show(PlaceholderSymbol.photo)
                detail = state == .loading ? "Loading" : ""
            }
            setCaption(detail: detail, label: item.colorLabel)
            var parts = [item.displayName, kindText]
            if !detail.isEmpty {
                parts.append(detail)
            }
            view.setAccessibilityLabel(
                ColorLabelText.accessibilityLabel(parts: parts, label: item.colorLabel)
            )
        }
    }

    private func show(photo: NSImage) {
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.image = photo
    }

    /// Symbols keep their own small size in the middle of the square.
    private func show(_ symbol: PlaceholderSymbol) {
        thumbnailView.imageScaling = .scaleNone
        thumbnailView.image = symbol.image
    }

    private func setCaption(detail: String, label: Label?) {
        captionDetail = detail
        captionLabel = label
        updateCaption()
    }

    private func updateCaption() {
        stateLabel.attributedStringValue = showsName
            ? CellCaption.text(detail: captionDetail, label: captionLabel)
            : FilmstripCaption.text(
                detail: captionDetail,
                label: captionLabel,
                isVideo: configuredItem?.kind == .video,
                isActive: selectionState == .active
            )
    }
}
