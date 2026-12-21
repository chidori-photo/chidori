import AppKit
import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Recycled AppKit collection-view grid for a folder's media items.
///
/// Cells request visible thumbnails through the model, while the prefetch
/// data source requests a band ahead with lower priority and cancels work for
/// cells that never appear. Cells are recycled by `NSCollectionView`, so the
/// grid only creates views for the visible window.
struct ThumbnailGridView: NSViewRepresentable {
    let model: AppModel
    let items: [MediaItem]
    let states: [Int64: ThumbnailState]
    let accessibilityLabel: String

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 160, height: 190)
        layout.minimumInteritemSpacing = 12
        layout.minimumLineSpacing = 12
        layout.sectionInset = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)

        let collectionView = NSCollectionView()
        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = false
        collectionView.backgroundColors = [.clear]
        collectionView.register(
            ThumbnailCollectionItem.self,
            forItemWithIdentifier: ThumbnailCollectionItem.identifier
        )
        collectionView.dataSource = context.coordinator
        collectionView.delegate = context.coordinator
        collectionView.prefetchDataSource = context.coordinator
        collectionView.setAccessibilityLabel(accessibilityLabel)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.documentView = collectionView
        context.coordinator.collectionView = collectionView
        context.coordinator.update(
            items: items,
            states: states,
            accessibilityLabel: accessibilityLabel
        )
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(
            items: items,
            states: states,
            accessibilityLabel: accessibilityLabel
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewPrefetching {
        private let model: AppModel
        weak var collectionView: NSCollectionView?
        private var items: [MediaItem] = []
        private var states: [Int64: ThumbnailState] = [:]
        private var accessibilityLabel = ""

        init(model: AppModel) {
            self.model = model
        }

        func update(
            items: [MediaItem],
            states: [Int64: ThumbnailState],
            accessibilityLabel: String
        ) {
            let idsChanged = self.items.map(\.id) != items.map(\.id)
            self.items = items
            self.states = states
            self.accessibilityLabel = accessibilityLabel
            guard let collectionView else {
                return
            }
            collectionView.setAccessibilityLabel(accessibilityLabel)
            if idsChanged {
                collectionView.reloadData()
                return
            }
            for indexPath in collectionView.indexPathsForVisibleItems() {
                guard indexPath.item < items.count,
                      let cell = collectionView.item(at: indexPath) as? ThumbnailCollectionItem else {
                    continue
                }
                let item = items[indexPath.item]
                cell.configure(item: item, state: states[item.id])
            }
        }

        func numberOfSections(in collectionView: NSCollectionView) -> Int {
            1
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            numberOfItemsInSection section: Int
        ) -> Int {
            items.count
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            itemForRepresentedObjectAt indexPath: IndexPath
        ) -> NSCollectionViewItem {
            guard let cell = collectionView.makeItem(
                withIdentifier: ThumbnailCollectionItem.identifier,
                for: indexPath
            ) as? ThumbnailCollectionItem,
                  indexPath.item < items.count else {
                return NSCollectionViewItem()
            }
            let item = items[indexPath.item]
            cell.configure(item: item, state: states[item.id])
            requestThumbnail(item, priority: .visible)
            return cell
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            didEndDisplaying item: NSCollectionViewItem,
            forRepresentedObjectAt indexPath: IndexPath
        ) {
            guard indexPath.item < items.count else {
                return
            }
            cancelThumbnail(for: items[indexPath.item].id, priority: .visible)
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            prefetchItemsAt indexPaths: [IndexPath]
        ) {
            for indexPath in indexPaths where indexPath.item < items.count {
                requestThumbnail(items[indexPath.item], priority: .prefetch)
            }
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            cancelPrefetchingForItemsAt indexPaths: [IndexPath]
        ) {
            for indexPath in indexPaths where indexPath.item < items.count {
                cancelThumbnail(for: items[indexPath.item].id, priority: .prefetch)
            }
        }

        /// The collection view may call these from inside a SwiftUI update or
        /// layout pass; hop to the next main-actor turn before mutating
        /// observable model state to avoid modifying state during view update.
        private func requestThumbnail(_ item: MediaItem, priority: ThumbnailPriority) {
            let model = self.model
            Task { @MainActor in
                model.requestThumbnail(for: item, priority: priority)
            }
        }

        private func cancelThumbnail(for itemID: Int64, priority: ThumbnailPriority) {
            let model = self.model
            Task { @MainActor in
                model.cancelThumbnailRequest(for: itemID, priority: priority)
            }
        }
    }
}

/// Recycled grid cell showing one media item's thumbnail or generic tile.
final class ThumbnailCollectionItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ThumbnailCollectionItem")

    private let thumbnailView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")

    override func loadView() {
        let root = NSView()
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 6
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.alignment = .center

        stateLabel.translatesAutoresizingMaskIntoConstraints = false
        stateLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        stateLabel.textColor = .secondaryLabelColor
        stateLabel.alignment = .center

        root.addSubview(thumbnailView)
        root.addSubview(nameLabel)
        root.addSubview(stateLabel)
        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            thumbnailView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            thumbnailView.widthAnchor.constraint(equalToConstant: 152),
            thumbnailView.heightAnchor.constraint(equalToConstant: 152),
            nameLabel.topAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            nameLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
            stateLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            stateLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            stateLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
        ])
        self.view = root
    }

    func configure(item: MediaItem, state: ThumbnailState?) {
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

        if item.isMissing {
            thumbnailView.image = placeholderImage(symbol: "exclamationmark.triangle")
            stateLabel.stringValue = "Missing"
            view.setAccessibilityLabel("\(item.displayName), Missing")
            return
        }
        switch item.kind {
        case .unsupported:
            thumbnailView.image = placeholderImage(symbol: "doc")
            stateLabel.stringValue = "Unsupported"
            view.setAccessibilityLabel("\(item.displayName), Unsupported")
        case .photo, .video:
            switch state {
            case .loaded(let data):
                if let image = NSImage(data: data) {
                    thumbnailView.image = image
                    stateLabel.stringValue = ""
                } else {
                    thumbnailView.image = placeholderImage(symbol: "photo")
                    stateLabel.stringValue = "Unavailable"
                }
            case .unavailable:
                thumbnailView.image = placeholderImage(symbol: "photo")
                stateLabel.stringValue = "Unavailable"
            case .loading, .none:
                thumbnailView.image = placeholderImage(symbol: "photo")
                stateLabel.stringValue = state == .loading ? "Loading" : ""
            }
            let detail = stateLabel.stringValue
            view.setAccessibilityLabel(
                detail.isEmpty ? "\(item.displayName), \(kindText)" : "\(item.displayName), \(kindText), \(detail)"
            )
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
