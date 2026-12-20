import AppKit
import Foundation
import M0Bench
import QuartzCore

private final class UniformGridLayout: NSCollectionViewLayout {
    let itemSize: CGSize
    let spacing: CGFloat
    let insets: NSEdgeInsets

    init(itemSize: CGSize, spacing: CGFloat, insets: NSEdgeInsets) {
        self.itemSize = itemSize
        self.spacing = spacing
        self.insets = insets
        super.init()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var itemCount: Int {
        guard let collectionView else { return 0 }
        return collectionView.numberOfItems(inSection: 0)
    }

    private func columns(for width: CGFloat) -> Int {
        let available = width - insets.left - insets.right
        let stride = itemSize.width + spacing
        return max(1, Int(floor((available + spacing) / max(stride, 1))))
    }

    private func frame(for index: Int, width: CGFloat, columnCount: Int) -> CGRect {
        let row = index / columnCount
        let column = index % columnCount
        let x = insets.left + CGFloat(column) * (itemSize.width + spacing)
        let y = insets.top + CGFloat(row) * (itemSize.height + spacing)
        return CGRect(x: x, y: y, width: itemSize.width, height: itemSize.height)
    }

    override var collectionViewContentSize: NSSize {
        guard let collectionView else { return .zero }
        let width = max(collectionView.bounds.width, insets.left + insets.right + itemSize.width)
        let count = itemCount
        if count == 0 {
            return NSSize(width: width, height: insets.top + insets.bottom)
        }
        let cols = columns(for: width)
        let rows = Int(ceil(Double(count) / Double(cols)))
        let height = insets.top + CGFloat(rows) * itemSize.height + CGFloat(rows - 1) * spacing + insets.bottom
        return NSSize(width: width, height: height)
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard let collectionView else { return [] }
        let count = itemCount
        guard count > 0 else { return [] }
        let width = collectionView.bounds.width
        let cols = columns(for: width)
        let rows = Int(ceil(Double(count) / Double(cols)))
        let strideY = itemSize.height + spacing
        let strideX = itemSize.width + spacing

        let firstRow = max(0, Int(floor((rect.minY - insets.top) / strideY)))
        let lastRow = min(rows - 1, Int(ceil((rect.maxY - insets.top) / strideY)))
        let firstCol = max(0, Int(floor((rect.minX - insets.left) / strideX)))
        let lastCol = min(cols - 1, Int(ceil((rect.maxX - insets.left) / strideX)))
        guard firstRow <= lastRow, firstCol <= lastCol else { return [] }

        var attributes: [NSCollectionViewLayoutAttributes] = []
        attributes.reserveCapacity((lastRow - firstRow + 1) * (lastCol - firstCol + 1))
        for row in firstRow...lastRow {
            for col in firstCol...lastCol {
                let index = row * cols + col
                if index >= count { break }
                let indexPath = IndexPath(item: index, section: 0)
                let attr = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
                attr.frame = frame(for: index, width: width, columnCount: cols)
                attr.zIndex = 0
                attributes.append(attr)
            }
        }
        return attributes
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard let collectionView, indexPath.item < itemCount else { return nil }
        let width = collectionView.bounds.width
        let cols = columns(for: width)
        let attr = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attr.frame = frame(for: indexPath.item, width: width, columnCount: cols)
        return attr
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        false
    }
}

private final class ColorItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ColorItem")
    override func loadView() {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 4
        self.view = view
    }
}

@MainActor
private final class GridBenchmark: NSObject, NSCollectionViewDataSource {
    private let itemCount: Int
    private let window: NSWindow
    private let scrollView: NSScrollView
    private let collectionView: NSCollectionView
    private let layout: UniformGridLayout
    private var displayLink: CADisplayLink?
    private var frameTimestamps: [CFTimeInterval] = []
    private var tickDurationsMs: [Double] = []
    private var phase = 0
    private var phaseStart: CFTimeInterval = 0
    private let scrollStep: CGFloat = 30
    private let scrollSeconds: CFTimeInterval = 3.0
    private let clock = ContinuousClock()

    init(itemCount: Int) {
        self.itemCount = itemCount
        self.window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        self.scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        self.layout = UniformGridLayout(
            itemSize: CGSize(width: 160, height: 160),
            spacing: 8,
            insets: NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        )
        self.collectionView = NSCollectionView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        super.init()
    }

    func start() {
        print("chidori M0 grid spike")
        print(EnvironmentInfo.current)
        print("items: \(itemCount), item size: 160x160, spacing: 8, window: 1200x800")

        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.register(ColorItem.self, forItemWithIdentifier: ColorItem.identifier)
        collectionView.backgroundColors = [.black]
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .black
        scrollView.frame = window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        scrollView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(scrollView)
        window.title = "chidori M0 grid spike"
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        collectionView.layoutSubtreeIfNeeded()
        print(String(format: "content size: %.0f x %.0f", layout.collectionViewContentSize.width, layout.collectionViewContentSize.height))
        print(String(format: "initial visible item count: %d", collectionView.visibleItems().count))

        // Measure a set of jump-to-position targets synchronously.
        let targets = [0, 100_000, 1_750_000, 3_499_999]
        for target in targets {
            let indexPath = IndexPath(item: target, section: 0)
            let start = clock.now
            collectionView.scrollToItems(at: [indexPath], scrollPosition: .top)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            collectionView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let elapsed = nanoseconds(start.duration(to: clock.now))
            print(String(format: "jump to item %d: %.2f ms (visible items: %d, origin y: %.0f)", target, Double(elapsed) / 1e6, collectionView.visibleItems().count, scrollView.contentView.bounds.origin.y))
        }

        // Return to the top and run a display-link-driven scroll benchmark.
        collectionView.scrollToItems(at: [IndexPath(item: 0, section: 0)], scrollPosition: .top)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        collectionView.layoutSubtreeIfNeeded()

        let timerTarget = self
        let link = window.displayLink(target: timerTarget, selector: #selector(displayTick(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
        print("scroll benchmark started (3 seconds, 30 px/frame target)")
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        itemCount
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: ColorItem.identifier, for: indexPath)
        if let colorItem = item as? ColorItem {
            let index = indexPath.item
            let hue = CGFloat((index * 2654435761) % 360) / 360.0
            colorItem.view.layer?.backgroundColor = NSColor(calibratedHue: hue, saturation: 0.45, brightness: 0.65, alpha: 1).cgColor
        }
        return item
    }

    @objc private func displayTick(_ link: CADisplayLink) {
        if phase == 0 {
            phase = 1
            phaseStart = link.timestamp
            frameTimestamps.removeAll()
            tickDurationsMs.removeAll()
        }
        let tickStart = clock.now
        let clip = scrollView.contentView
        var origin = clip.bounds.origin
        origin.y += scrollStep
        clip.scroll(to: origin)
        scrollView.reflectScrolledClipView(clip)
        collectionView.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let tickMs = Double(nanoseconds(tickStart.duration(to: clock.now))) / 1e6
        tickDurationsMs.append(tickMs)
        frameTimestamps.append(link.timestamp)

        if link.timestamp - phaseStart >= scrollSeconds {
            link.invalidate()
            displayLink = nil
            reportScroll()
            NSApp.terminate(nil)
        }
    }

    private func reportScroll() {
        guard frameTimestamps.count > 2 else {
            print("no frames recorded")
            return
        }
        let intervals = zip(frameTimestamps.dropFirst(), frameTimestamps).map { $0 - $1 }
        let total = frameTimestamps.last! - frameTimestamps.first!
        let fps = Double(frameTimestamps.count - 1) / total
        let sortedIntervals = intervals.sorted()
        let medianInterval = sortedIntervals[sortedIntervals.count / 2]
        let maxInterval = sortedIntervals.last ?? 0
        let nominal = sortedIntervals.first ?? (1.0 / 60.0)
        let dropped = intervals.filter { $0 > nominal * 1.5 }.count
        let sortedTicks = tickDurationsMs.sorted()
        let medianTick = sortedTicks[sortedTicks.count / 2]
        let maxTick = sortedTicks.last ?? 0
        let finalY = scrollView.contentView.bounds.origin.y
        print(String(format: "scroll frames: %d over %.2f s -> %.1f fps", frameTimestamps.count, total, fps))
        print(String(format: "frame interval: median %.2f ms, max %.2f ms, dropped(>1.5x min interval): %d", medianInterval * 1000, maxInterval * 1000, dropped))
        print(String(format: "main-thread tick work: median %.2f ms, max %.2f ms, visible items after: %d, final origin y: %.0f", medianTick, maxTick, collectionView.visibleItems().count, finalY))
    }

    private func nanoseconds(_ duration: Duration) -> UInt64 {
        let components = duration.components
        let total = components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000
        return UInt64(max(0, total))
    }
}

@main
struct GridSpike {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let count = 3_500_000
        let benchmark = GridBenchmark(itemCount: count)
        benchmark.start()
        app.run()
    }
}
