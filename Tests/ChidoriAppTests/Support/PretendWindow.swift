import AppKit
import Synchronization
import Testing
import TestSupport
@testable import ChidoriApp

/// A window that is never shown can't be the one in front, so a test says whether it is.
///
/// **Each property that it overrides is `nonisolated`,** so any thread may ask. SwiftUI draws some
/// frames on a thread of its own and asks the window there, which a real one allows. Without the
/// word, an override belongs to the main thread: Swift checks that at each call from macOS, and ends
/// the whole test process if it is another one. So what a test pretends is behind a lock.
final class PretendWindow: NSWindow {
    private struct Pretended {
        var isInFront = false
        var isBehindSheet = false
        var isVisible = false
        var isMinimized = false
        var pointer: NSPoint?
        var pixelsPerPoint: CGFloat?
    }
    private nonisolated let pretended = Mutex(Pretended())

    var isInFront: Bool {
        get { pretended.withLock { $0.isInFront } }
        set {
            pretended.withLock { $0.isInFront = newValue }
            // What macOS calls then. Both tell everyone who observes the window, and the
            // title gets paler or darker.
            newValue ? becomeKey() : resignKey()
        }
    }

    /// Invisible from the start and not only in `openUnseen`: macOS opens a window by itself for
    /// the first sheet over it, such as a question.
    override init(
        contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backing, defer: flag)
        alphaValue = 0
        collectionBehavior = []
    }

    /// Where a test says that the pointer is, in the window. Nil for outside of it: where the user has
    /// the real one must not change a test.
    var pointer: NSPoint? {
        get { pretended.withLock { $0.pointer } }
        set { pretended.withLock { $0.pointer = newValue } }
    }
    override nonisolated var mouseLocationOutsideOfEventStream: NSPoint {
        pretended.withLock { $0.pointer } ?? NSPoint(x: -100, y: -100)
    }

    /// How many pixels a point has: two on the display of a MacBook, one on GitHub's Mac and many
    /// external displays. macOS scrolls to whole pixels and draws letters with them. Nil for what
    /// this Mac's display has. Set it before the window gets its views.
    var pixelsPerPoint: CGFloat? {
        get { pretended.withLock { $0.pixelsPerPoint } }
        set { pretended.withLock { $0.pixelsPerPoint = newValue } }
    }
    override nonisolated var backingScaleFactor: CGFloat {
        pretended.withLock { $0.pixelsPerPoint } ?? answerOfMacOS(#selector(getter: NSWindow.backingScaleFactor))
    }

    /// Whether a sheet over it is the one in front.
    var isBehindSheet: Bool {
        get { pretended.withLock { $0.isBehindSheet } }
        set { pretended.withLock { $0.isBehindSheet = newValue } }
    }

    override nonisolated var isKeyWindow: Bool {
        pretended.withLock { $0.isInFront } || answerOfMacOS(#selector(getter: NSWindow.isKeyWindow))
    }
    override nonisolated var isMainWindow: Bool {
        pretended.withLock { $0.isInFront || $0.isBehindSheet } || answerOfMacOS(#selector(getter: NSWindow.isMainWindow))
    }

    /// Whether macOS shows it. It isn't on any screen, but whoever observes the window learns it.
    var isPretendingVisible: Bool {
        get { pretended.withLock { $0.isVisible } }
        set {
            willChangeValue(for: \.isVisible)
            pretended.withLock { $0.isVisible = newValue }
            didChangeValue(for: \.isVisible)
        }
    }
    override nonisolated var isVisible: Bool {
        pretended.withLock { $0.isVisible } || answerOfMacOS(#selector(getter: NSWindow.isVisible))
    }

    /// Whether it is in the Dock, as far as anybody who asks can tell.
    override nonisolated var isMiniaturized: Bool {
        pretended.withLock { $0.isMinimized } || answerOfMacOS(#selector(getter: NSWindow.isMiniaturized))
    }

    /// Whether the user could see it if it were a real one. macOS says of every window without a
    /// place on a screen that something covers it.
    override nonisolated var occlusionState: NSWindow.OcclusionState { isVisible ? .visible : [] }

    // What `super` says. Swift allows `super` only on the main thread here, so these call the method
    // of `NSWindow` by itself, as Objective-C would.
    private nonisolated func answerOfMacOS(_ name: Selector) -> Bool {
        typealias Getter = @convention(c) (NSWindow, Selector) -> Bool
        return unsafeBitCast(NSWindow.instanceMethod(for: name), to: Getter.self)(self, name)
    }
    private nonisolated func answerOfMacOS(_ name: Selector) -> CGFloat {
        typealias Getter = @convention(c) (NSWindow, Selector) -> CGFloat
        return unsafeBitCast(NSWindow.instanceMethod(for: name), to: Getter.self)(self, name)
    }
    private nonisolated func answerOfMacOS(_ name: Selector) -> UInt {
        typealias Getter = @convention(c) (NSWindow, Selector) -> UInt
        return unsafeBitCast(NSWindow.instanceMethod(for: name), to: Getter.self)(self, name)
    }

    /// Minimizes it as the yellow button does, but without the Dock, where the user would see it.
    /// So nothing here shows what the Dock does, such as how long it takes.
    ///
    /// A real window tells its views nothing about it: SwiftUI runs no `onDisappear`, only the
    /// notifications below come. AppKit takes it off the screen, as here, and then no longer lays
    /// it out. Both is from AppKit's and SwiftUI's code on macOS 27.4, and a trial with a real
    /// window had the same (#1096): cells for new data came only once it was back.
    func minimize() {
        let center = NotificationCenter.default
        center.post(name: NSWindow.willMiniaturizeNotification, object: self)
        pretended.withLock { $0.isMinimized = true }
        orderOut(nil)
        center.post(name: NSWindow.didMiniaturizeNotification, object: self)
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
    }

    /// Brings it back after `minimize`, as a click on it in the Dock does.
    func bringBack() {
        pretended.withLock { $0.isMinimized = false }
        openUnseen()
        let center = NotificationCenter.default
        center.post(name: NSWindow.didDeminiaturizeNotification, object: self)
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
    }

    /// AppKit can keep a closed window for a while. The next test must not find it in front.
    override func close() {
        if isInFront { isInFront = false }
        isBehindSheet = false
        super.close()
    }

    /// Mission Control and the window menus leave it out, wherever and for whatever a test opens
    /// it. SwiftUI sets this too, so it is not enough to do it once.
    override nonisolated var collectionBehavior: NSWindow.CollectionBehavior {
        get { NSWindow.CollectionBehavior(rawValue: answerOfMacOS(#selector(getter: NSWindow.collectionBehavior))) }
        set {
            typealias Setter = @convention(c) (NSWindow, Selector, UInt) -> Void
            let name = #selector(setter: NSWindow.collectionBehavior)
            let hidden = newValue.subtracting([.managed, .stationary]).union([.transient, .ignoresCycle])
            unsafeBitCast(NSWindow.instanceMethod(for: name), to: Setter.self)(self, name, hidden.rawValue)
        }
    }

    /// For tests that need a window on the screen, where the user must not see it.
    func openUnseen() {
        orderFrontRegardless()
    }

    /// Opens it where no screen is. For tests of what macOS does only with an open window: it then
    /// lays out the window by itself, and prepares the photos around those in view for scrolling.
    func openFarAway() {
        setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        openUnseen()
    }

    /// SwiftUI shows a sheet of its own only over an open window. macOS puts that sheet onto the
    /// screen, however far away this window is, so `beginSheet` makes it invisible.
    func openForSheets() { openFarAway() }

    override func beginSheet(_ sheet: NSWindow, completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        sheet.alphaValue = 0
        sheet.ignoresMouseEvents = true
        sheet.collectionBehavior = [.transient, .ignoresCycle]
        super.beginSheet(sheet, completionHandler: completionHandler)
    }

    /// The question that is open over it. `attachedSheet` has it only while this window is open.
    var question: NSWindow? { NSApplication.shared.windows.first { $0.isVisible && $0.sheetParent === self } }

    /// The window of a popover. It grows from its arrow, and nothing of that is to be seen.
    override func addChildWindow(_ child: NSWindow, ordered place: NSWindow.OrderingMode) {
        child.animationBehavior = .none
        child.alphaValue = 0
        super.addChildWindow(child, ordered: place)
        child.alphaValue = 0
    }

    // MARK: - Pictures

    /// Whether macOS draws windows now. It doesn't while the display sleeps.
    nonisolated static var canBePictured: Bool { CGDisplayIsAsleep(CGMainDisplayID()) == 0 }

    /// Whether a mouse wheel moves a list. macOS scrolls it smoothly, step by step with the display,
    /// and not at all while that is asleep.
    nonisolated static var wheelScrolls: Bool { canBePictured }

    /// macOS would move a window back onto the screen.
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }

    /// The window as macOS draws it, with its toolbar and all glass, which only the window
    /// server can draw. For that it has to be open, but it is far away from every screen.
    ///
    /// The function is still in macOS but no longer in the SDK, so it is looked up by its
    /// name. ScreenCaptureKit, which replaces it, asks the user for permission even for a
    /// window of this process.
    ///
    /// - Parameter frames: Where something is to be seen, in the window. A new window is
    ///   empty at first.
    func picture(showing frames: [NSRect]) async throws -> WindowPicture {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        // -2 stands for all libraries that are loaded (`RTLD_DEFAULT`).
        let symbol = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"))
        let createImage = unsafeBitCast(symbol, to: CreateImage.self)
        if !isVisible {
            animationBehavior = .none
            setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            orderBack(nil)
        }
        // The window server moves it on its own time too. Shown before that, it flashes in the corner of
        // the user's screen.
        await waitUntil { self.isFarAway }
        alphaValue = 1
        // The window server draws on its own time and doesn't say when it is done, so this
        // waits until the frames no longer change. Elsewhere, something may move all the time.
        var last: [Double] = []
        let deadline = SuspendingClock.now + hangLimit
        while SuspendingClock.now < deadline {
            layoutIfNeeded()
            displayIfNeeded()
            CATransaction.flush()
            await waitUntilMainThreadIsIdle()
            try await Task.sleep(for: .milliseconds(100))
            // Only this window (1 << 3), without its shadow (1) and with every pixel (1 << 3).
            let image = try #require(createImage(.null, 1 << 3, UInt32(windowNumber), 1 | 1 << 3)).takeRetainedValue()
            let picture = try WindowPicture(image, size: frame.size)
            let contrasts = frames.map(picture.contrast)
            if contrasts == last, contrasts.allSatisfy({ $0 > 1 }) {
                return picture
            }
            last = contrasts
        }
        throw Timeout()
    }

    /// Whether the window server has it away from every screen.
    private var isFarAway: Bool {
        guard let known = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(windowNumber)),
              let info = (known as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let place = CGRect(dictionaryRepresentation: bounds) else { return false }
        return place.maxX < -10_000
    }

    private struct Timeout: Error, CustomStringConvertible {
        let description = "Nothing is to be seen in the window, or it doesn't come to rest"
    }
}

/// Fails the test that opens a window the user can see. He works on the same Mac, and windows
/// that come and go there disturb him.
///
/// The window server has the last word: AppKit makes windows of its own, such as one for the
/// glass of a sheet, which call themselves visible and are on no screen.
@MainActor
func forbidVisibleWindows() {
    for window in NSApplication.shared.windows
    where window.isVisible && window.alphaValue > 0 && window.screen != nil && isOnScreen(window) {
        Issue.record("The user can see \(type(of: window)) \"\(window.title)\". Use a PretendWindow, which nobody sees.")
    }
}

@MainActor
private func isOnScreen(_ window: NSWindow) -> Bool {
    guard window.windowNumber > 0,
          let known = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber)),
          let info = (known as? [[String: Any]])?.first else { return false }
    return info[kCGWindowIsOnscreen as String] as? Bool == true
        && (info[kCGWindowAlpha as String] as? Double ?? 0) > 0
}

/// The pixels of a window. Positions are in points from its lower left corner, as in AppKit.
struct WindowPicture {
    let image: CGImage
    private let pixels: Data
    private let size: NSSize

    init(_ image: CGImage, size: NSSize) throws {
        // Drawn again, so that the order of the bytes and the colors are known.
        let colors = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: colors,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        self.image = try #require(context.makeImage())
        pixels = Data(bytes: try #require(context.data), count: image.width * image.height * 4)
        self.size = size
    }

    /// The contrast between the most frequent color in the frame, which is the background,
    /// and the one that differs most from it. The edges of letters are paler.
    func contrast(in frame: NSRect) -> Double {
        let counts = colors(in: frame)
        guard let background = counts.max(by: { $0.value < $1.value })?.key else { return 1 }
        return counts.keys.map { $0.contrast(to: background) }.max() ?? 1
    }

    /// The contrast between the text in a frame and what differs least from it in another one: behind
    /// text over photos, the background has many colors.
    func leastContrast(ofTextIn frame: NSRect, over background: NSRect) -> Double {
        let around = colors(in: background)
        guard let most = around.max(by: { $0.value < $1.value })?.key,
              let text = colors(in: frame).keys.max(by: { $0.contrast(to: most) < $1.contrast(to: most) }) else { return 1 }
        return around.keys.map { $0.contrast(to: text) }.min() ?? 1
    }

    /// The colors in a frame, with how many pixels have each. A few at least, so that no single one counts.
    private func colors(in frame: NSRect) -> [CellPicture.Pixel: Int] {
        let scale = Double(image.width) / size.width
        let area = frame.intersection(NSRect(origin: .zero, size: size))
        var counts: [CellPicture.Pixel: Int] = [:]
        guard !area.isEmpty else { return counts }
        for y in Int((size.height - area.maxY) * scale)..<Int((size.height - area.minY) * scale) {
            for x in Int(area.minX * scale)..<Int(area.maxX * scale) {
                let start = (y * image.width + x) * 4
                counts[.init(red: pixels[start], green: pixels[start + 1], blue: pixels[start + 2]), default: 0] += 1
            }
        }
        return counts.filter { $0.value >= 4 }
    }

    /// How much a red, green or blue of 0 to 255 differs at most between this picture and
    /// another one of the same window.
    func largestDifference(from other: WindowPicture, in frame: NSRect) -> Int {
        let scale = Double(image.width) / size.width
        var largest = 0
        for y in Int((size.height - frame.maxY) * scale)..<Int((size.height - frame.minY) * scale) {
            for x in Int(frame.minX * scale)..<Int(frame.maxX * scale) {
                let start = (y * image.width + x) * 4
                for index in start..<start + 3 {
                    largest = max(largest, abs(Int(pixels[index]) - Int(other.pixels[index])))
                }
            }
        }
        return largest
    }
}

extension PretendWindow {
    /// Moves the pointer, and tells these areas whether it is over them, as macOS does.
    func movePointer(to point: NSPoint, over areas: [PointerAreaView]) throws {
        pointer = point
        for area in areas {
            let isOver = area.convert(area.bounds, to: nil).contains(point)
            let event = try #require(NSEvent.enterExitEvent(
                with: isOver ? .mouseEntered : .mouseExited, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
            isOver ? area.mouseEntered(with: event) : area.mouseExited(with: event)
        }
    }
}
