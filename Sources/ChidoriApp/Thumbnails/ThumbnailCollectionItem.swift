import AppKit
import Foundation
import ChidoriDomain
import ChidoriServices

/// Recycled grid cell showing one media item's thumbnail or generic tile.
final class ThumbnailCollectionItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ThumbnailCollectionItem")

    private let thumbnailView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")
    private let labelSwatchView = NSImageView()
    private var configuredItem: MediaItem?
    private var configuredState: ThumbnailState?
    private var configuredSide: Double?
    private var thumbnailWidthConstraint: NSLayoutConstraint?
    private var thumbnailHeightConstraint: NSLayoutConstraint?
    private var configuredPlaceholderID: Int64?
    private var configuredUnavailableID: Int64?
    private(set) var representedItemID: Int64?

    override var isSelected: Bool {
        didSet {
            updateSelectionAppearance()
        }
    }

    private func updateSelectionAppearance() {
        thumbnailView.layer?.borderWidth = isSelected ? 2 : 0
        thumbnailView.layer?.borderColor = isSelected ? NSColor.controlAccentColor.cgColor : nil
        view.setAccessibilitySelected(isSelected)
    }

    override func loadView() {
        let root = NSView()
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 6
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        thumbnailView.setAccessibilityElement(false)

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.alignment = .center
        nameLabel.setAccessibilityElement(false)

        stateLabel.translatesAutoresizingMaskIntoConstraints = false
        stateLabel.font = NSFont.preferredFont(forTextStyle: .caption1)
        stateLabel.textColor = .secondaryLabelColor
        stateLabel.alignment = .center
        stateLabel.setAccessibilityElement(false)

        labelSwatchView.translatesAutoresizingMaskIntoConstraints = false
        labelSwatchView.isHidden = true
        labelSwatchView.setAccessibilityElement(false)
        labelSwatchView.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        labelSwatchView.image?.isTemplate = true
        labelSwatchView.contentTintColor = .secondaryLabelColor

        root.addSubview(thumbnailView)
        root.addSubview(labelSwatchView)
        root.addSubview(nameLabel)
        root.addSubview(stateLabel)
        let widthConstraint = thumbnailView.widthAnchor.constraint(
            equalToConstant: ThumbnailGridMetrics.filmstripSide
        )
        let heightConstraint = thumbnailView.heightAnchor.constraint(
            equalToConstant: ThumbnailGridMetrics.filmstripSide
        )
        thumbnailWidthConstraint = widthConstraint
        thumbnailHeightConstraint = heightConstraint
        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            thumbnailView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            widthConstraint,
            heightConstraint,
            nameLabel.topAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            nameLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
            stateLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            stateLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            stateLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
            labelSwatchView.topAnchor.constraint(equalTo: thumbnailView.topAnchor, constant: 6),
            labelSwatchView.leadingAnchor.constraint(equalTo: thumbnailView.leadingAnchor, constant: 6),
            labelSwatchView.widthAnchor.constraint(equalToConstant: 10),
            labelSwatchView.heightAnchor.constraint(equalToConstant: 10),
        ])
        self.view = root
    }

    /// Cache key includes content identity so a rescan that changes bytes for
    /// the same catalog item ID cannot serve a stale decoded image.
    nonisolated static func imageCacheKey(item: MediaItem, data: Data) -> NSString {
        "\(item.id)|\(item.modifiedAt)|\(item.fileSize)|\(item.path.canonicalKey)|\(data.count)|\(data.hashValue)" as NSString
    }

    /// Shows a lightweight placeholder until the visible snapshot item's
    /// metadata page arrives, while still tracking its ID for cancellation.
    func configurePlaceholder(
        itemID: Int64,
        thumbnailSide: Double = ThumbnailGridMetrics.filmstripSide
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
        configuredSide = thumbnailSide
        labelSwatchView.isHidden = true
        thumbnailWidthConstraint?.constant = CGFloat(thumbnailSide)
        thumbnailHeightConstraint?.constant = CGFloat(thumbnailSide)
        representedItemID = itemID
        thumbnailView.image = placeholderImage(symbol: "photo")
        nameLabel.stringValue = "Loading…"
        stateLabel.stringValue = ""
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        updateSelectionAppearance()
        view.setAccessibilityLabel("Loading media item")
    }

    /// Shows a terminal unavailable tile when metadata cannot be loaded for a
    /// snapshot ID (catalog read failure or a vanished row).
    func configureUnavailable(
        itemID: Int64,
        thumbnailSide: Double = ThumbnailGridMetrics.filmstripSide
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
        configuredSide = thumbnailSide
        labelSwatchView.isHidden = true
        thumbnailWidthConstraint?.constant = CGFloat(thumbnailSide)
        thumbnailHeightConstraint?.constant = CGFloat(thumbnailSide)
        representedItemID = itemID
        thumbnailView.image = placeholderImage(symbol: "exclamationmark.triangle")
        nameLabel.stringValue = "Unavailable"
        stateLabel.stringValue = ""
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        updateSelectionAppearance()
        view.setAccessibilityLabel("Unavailable media item")
    }

    func configure(
        item: MediaItem,
        state: ThumbnailState?,
        imageCache: NSCache<NSString, NSImage>? = nil,
        thumbnailSide: Double = ThumbnailGridMetrics.filmstripSide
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
        configuredSide = thumbnailSide
        thumbnailWidthConstraint?.constant = CGFloat(thumbnailSide)
        thumbnailHeightConstraint?.constant = CGFloat(thumbnailSide)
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
            thumbnailView.image = placeholderImage(symbol: "exclamationmark.triangle")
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
            thumbnailView.image = placeholderImage(symbol: "doc")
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
                    thumbnailView.image = cached
                    detail = ""
                } else if let image = NSImage(data: data) {
                    imageCache?.setObject(image, forKey: cacheKey, cost: data.count)
                    thumbnailView.image = image
                    detail = ""
                } else {
                    thumbnailView.image = placeholderImage(symbol: "photo")
                    detail = "Unavailable"
                }
            case .unavailable:
                thumbnailView.image = placeholderImage(symbol: "photo")
                detail = "Unavailable"
            case .loading, .none:
                thumbnailView.image = placeholderImage(symbol: "photo")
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

    /// Caption line shows a grid state/detail plus the label name; when only a
    /// label is present, its name is tinted with the label color but never
    /// conveyed by color alone.
    private func setCaption(detail: String, label: Label?) {
        stateLabel.stringValue = ColorLabelText.caption(detail: detail, label: label)
        // Keep caption text at the system secondary label color so small text
        // meets WCAG AA contrast in both appearances; the color label's tint
        // is shown by a separate swatch while the name carries the meaning.
        stateLabel.textColor = .secondaryLabelColor
        if let label {
            labelSwatchView.contentTintColor = label.nsColor
            labelSwatchView.isHidden = false
        } else {
            labelSwatchView.isHidden = true
        }
    }

    private func placeholderImage(symbol: String) -> NSImage? {
        let image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: nil
        )
        image?.isTemplate = true
        return image
    }
}
