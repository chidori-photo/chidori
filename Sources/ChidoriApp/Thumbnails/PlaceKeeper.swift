import AppKit
import ChidoriDomain

/// Keeps the photos of the grid or the filmstrip where they are, and scrolls to where they go.
///
/// `PlaceAfterChange` decides where that is, and `ScrollLimits` how far the grid may be scrolled.
/// Neither knows a view. This type measures the view for them, scrolls it, and tells the model
/// which place the user scrolled to.
///
/// It is a class and not a `struct`, because AppKit tells it when the user scrolls or the view gets
/// another size. `NotificationCenter` does that by calling a method by its name, a *selector*, which
/// comes from Objective-C. So those methods are `@objc`, and the class inherits from `NSObject`,
/// from which all classes of AppKit descend.
///
/// It doesn't know the coordinator, only the scroll view and a closure that tells its photos. So a
/// test needs a scroll view with a list, but no window.
@MainActor
final class PlaceKeeper: NSObject {
    /// What it has to know about the photos in the view.
    struct Photos {
        /// All of them in their order.
        var itemIDs: [Int64] = []
        /// The details of those that were read.
        var loadedItems: LoadedMediaItems?
        var activeID: Int64?
        /// Where the active one is. Nil also if it isn't among them.
        var selectedIndexPath: IndexPath?
    }

    private let model: AppModel
    private let layout: ThumbnailGridViewLayout
    /// The photos in the view now. It asks each time and keeps no copy, which could be out of date
    /// when AppKit scrolls in the middle of an update.
    var photos: () -> Photos = { Photos() }
    /// The time. A variable, so that a test can have a clock of its own.
    var now: () -> ContinuousClock.Instant = { .now }
    /// `weak`, because the scroll view belongs to its window.
    private weak var scrollView: NSScrollView?
    private var collectionView: NSCollectionView? { scrollView?.documentView as? NSCollectionView }
    /// When the user scrolled last.
    private var lastScrolled: ContinuousClock.Instant?
    /// Whether the app scrolls or lays out the grid, which isn't the user's scrolling. In a
    /// wider window a message has fewer lines, and while `cover` lays the grid out for that,
    /// `keepPhotosInView` scrolls it for the new width. So that one puts back the value that it
    /// found.
    private var isApplyingScrollRestore = false
    /// How far down the grid was scrolled when it was last scrolled in any direction.
    private var lastScrollHeight: CGFloat?
    /// The noted place that the model wants shown.
    var scrollRestore: BrowserScrollRestore? {
        didSet {
            // Used while the window was closed, when the model keeps it for a view that may be new.
            if let scrollRestore, scrollRestore.token == lastScrollRestoreToken {
                consumeRestoreInModel(token: scrollRestore.token)
            }
        }
    }
    /// The last one that this view showed.
    private var lastScrollRestoreToken: Int?
    /// How wide the rows were (`rowWidth`) when the last scroll anchor was noted or
    /// applied. With another width, the photos are in other rows.
    private var anchoredWidth: CGFloat = 0
    /// Where the noted photo was found last.
    private var lastNotedIndex: Int?
    /// A new view has no size yet and can't scroll to the selection.
    private var revealsSelectionOnceSized = false
    /// How much the window's toolbar covers. All that is noted about the bars leaves it out:
    /// the photos move along with it.
    private var windowToolbar = 0.0
    /// How much taller the grid is, because the filmstrip gave way to the bars.
    private var gainedAtBottom = 0.0
    /// The same after the next layout.
    private var nextGainedAtBottom = 0.0
    /// Set if bars came or went while the grid couldn't show the noted place, such as with
    /// smaller thumbnails that all fit. The photos stay there too, and the place stays noted.
    private var barsAtOtherPlace: BarsOverGrid?
    /// The view has just returned to a noted place, and goes on to the active photo if that isn't
    /// in view there (`ReturnCause.showsActivePhoto`).
    private var showsActiveItemOnceCovered = false
    /// Where the last session ended, until something moves the photos or others come, and the size
    /// of the view when it went there. macOS gives the window and the sidebar their former sizes in
    /// steps, also after the photos are there (`returnToPlaceAtLaunch`).
    private var placeAtLaunch: (anchor: BrowserScrollAnchor, size: CGSize)?

    init(model: AppModel, layout: ThumbnailGridViewLayout) {
        self.model = model
        self.layout = layout
    }

    /// Hears nothing about the view anymore.
    func stop() {
        NotificationCenter.default.removeObserver(self)
    }

    /// Whether the user is scrolling. A wheel or a held key does it in steps, and it goes on between
    /// them.
    var isScrolling: Bool {
        lastScrolled.map { now() - $0 < .milliseconds(200) } ?? false
    }

    /// The trackpad, the mouse and the scroll bar come here, also while a flick runs out.
    @objc func userDidScroll() {
        lastScrolled = now()
    }

    /// Starts observing bounds and frame changes so user scrolling reports
    /// the visible anchor and scroll restores retry once geometry exists.
    func observeScroll(in scrollView: NSScrollView) {
        self.scrollView = scrollView
        (scrollView.contentView as? ThumbnailClipView)?.limits = { [weak self] in self?.gridLimits(height: $0) }
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.postsFrameChangedNotifications = true
        observeScrollAfterList()
        // Unlike the first one, this isn't about what the app scrolls or AppKit lays out.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(userDidScroll),
            name: NSScrollView.didLiveScrollNotification,
            object: scrollView
        )
        // Its width also changes without the scroll view's, for a scroll bar.
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipViewFrameDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: scrollView.contentView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollViewFrameDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: scrollView
        )
    }

    /// Hears of each scroll only once the list has heard of it. Call it when the list has come to
    /// another window, because it then asks anew to be told.
    ///
    /// macOS tells observers in the order in which they came. What happens here can lay out the list, and
    /// a list that doesn't know yet where it is makes the cells for the place before. `NSCollectionView`
    /// then makes none for the new place either, nor for others nearby, because it takes the photos
    /// around it for prepared. So the filmstrip was empty after photos had gone (#1096).
    func observeScrollAfterList() {
        guard let clip = scrollView?.contentView else {
            return
        }
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(
            self, selector: #selector(clipViewBoundsDidChange(_:)), name: NSView.boundsDidChangeNotification,
            object: clip)
    }

    /// Bars cover so much of the grid's upper edge from now on. No photo moves: a message
    /// covers a part of the first row until the user scrolls there.
    ///
    /// - Parameters:
    ///   - windowToolbar: What the window's toolbar covers above them. When it comes, goes or
    ///     gets another height, the photos move along with its lower edge.
    ///   - gainedAtBottom: How much taller the grid gets in the layout that follows, because
    ///     the filmstrip gives way to them.
    func cover(_ top: Double, below windowToolbar: Double = 0, gainedAtBottom: Double = 0) {
        nextGainedAtBottom = gainedAtBottom
        // Until the grid has its new height, the photos may be where either one allows.
        self.gainedAtBottom = max(self.gainedAtBottom, gainedAtBottom)
        let covered = windowToolbar + top
        guard let scrollView,
              scrollView.contentInsets.top != covered || self.windowToolbar != windowToolbar else {
            return
        }
        let clip = scrollView.contentView
        guard clip.bounds.height > 0, !hasPendingScrollRestore else {
            // A new view, which begins below them, or goes to the noted place as soon as
            // there is room for them.
            self.windowToolbar = windowToolbar
            scrollView.contentInsets.top = covered
            return
        }
        // A view that nobody scrolled has noted no place yet. This is the last chance to
        // tell where it was.
        if model.browserScrollAnchors[.grid] == nil {
            noteScrollAnchor(isScrolled: false)
        }
        if gridLimits?.wasAllowed(at: clip.bounds.minY) == false {
            barsAtOtherPlace = bars
        }
        var origin = clip.bounds.origin
        origin.y -= windowToolbar - self.windowToolbar
        let width = rowWidth
        // What AppKit scrolls on the way isn't the user's doing.
        isApplyingScrollRestore = true
        defer { isApplyingScrollRestore = false }
        self.windowToolbar = windowToolbar
        scrollView.contentInsets.top = covered
        // AppKit scrolls along with the space that it makes for the bars.
        scrollView.layoutSubtreeIfNeeded()
        if rowWidth != width {
            // The window has another width too. So the photos are in other rows, and the
            // former place would show photos far away.
            goToNotedPhoto()
        } else if clip.bounds.origin != origin {
            clip.setBoundsOrigin(origin)
            scrollView.reflectScrolledClipView(clip)
        }
    }

    /// How much the bars cover below the window's toolbar.
    private var coveredAtTop: Double {
        scrollView.map { Double($0.contentInsets.top) - windowToolbar } ?? 0
    }

    private var bars: BarsOverGrid { BarsOverGrid(covered: coveredAtTop, gained: gainedAtBottom) }

    /// The bars when the user scrolled to the place of the grid. A view that has no place
    /// yet, or gets the one from the last session, begins below those of now.
    private var barsAtPlace: BarsOverGrid {
        let isNew = model.browserScrollAnchors[.grid] == nil
            || hasPendingScrollRestore && scrollRestore?.cause.countsFromBarsOfNow == true
        return isNew ? bars : model.barsAtGridAnchor
    }

    /// The noted place of the grid, measured from what the bars leave now. They may have
    /// come or gone since the user scrolled there, and the photos stayed where they were.
    private func inPlace(_ anchor: BrowserScrollAnchor) -> BrowserScrollAnchor {
        layout == .grid ? anchor.moved(by: barsAtPlace.covered - coveredAtTop) : anchor
    }

    /// How far the grid may be scrolled now.
    private var gridLimits: ScrollLimits? {
        scrollView.flatMap { gridLimits(height: $0.contentView.bounds.height) }
    }

    /// The same if the grid has another height, with what is covered.
    private func gridLimits(height: CGFloat) -> ScrollLimits? {
        guard layout == .grid, let scrollView, let collectionView else {
            return nil
        }
        let insets = scrollView.contentInsets
        let now = ScrollLimits.Room(covered: insets.top, length: height)
        let before = barsAtOtherPlace ?? barsAtPlace
        return ScrollLimits(
            contentLength: Self.contentSize(of: collectionView).height,
            coveredAfter: insets.bottom,
            now: now,
            atPlace: ScrollLimits.Room(
                covered: now.covered + before.covered - bars.covered,
                length: now.length + before.gained - bars.gained))
    }

    @objc private func clipViewBoundsDidChange(_ notification: Notification) {
        (collectionView as? ThumbnailCollectionView)?.cellsInView.checkSoon()
        // While the sidebar comes, AppKit scrolls the grid sideways and back. The user can't do that.
        let height = scrollView?.contentView.bounds.minY
        let isSideways = layout == .grid && height == lastScrollHeight
        lastScrollHeight = height
        if hasPendingScrollRestore {
            attemptPendingScrollRestore()
        } else if !isApplyingScrollRestore, !isSideways {
            // In another size, AppKit scrolls by itself, before `returnToPlaceAtLaunch`.
            if placeAtLaunch?.size == scrollView?.contentView.bounds.size {
                placeAtLaunch = nil
            }
            noteScrollAnchor(isScrolled: true)
            seeNewPhotos(isScrolled: true)
        }
    }

    @objc private func clipViewFrameDidChange(_ notification: Notification) {
        keepPhotosInView()
        returnToPlaceAtLaunch()
    }

    /// In another size, more or fewer photos have room. So the view goes back to the place of the
    /// last session, and on to the active photo only if that isn't in view there now either.
    private func returnToPlaceAtLaunch() {
        guard let place = placeAtLaunch, !hasPendingScrollRestore, let scrollView, let collectionView else {
            return
        }
        let size = scrollView.contentView.bounds.size
        guard size != place.size, size.width > 0, size.height > 0,
              let index = notedIndex(of: place.anchor.itemID) else {
            return
        }
        placeAtLaunch?.size = size
        func goThere() {
            _ = scroll(to: inPlace(place.anchor), ofItem: index, in: collectionView, scrollView)
            noteScrollAnchor(isScrolled: true)
            showsActiveItemOnceCovered = true
            scrollViewDidTile()
        }
        if let grid = collectionView.collectionViewLayout as? ThumbnailGridLayout {
            // As in `keepPhotosInView`.
            grid.hold(width: size.width, while: goThere)
        } else {
            goThere()
        }
    }

    private var hasPendingScrollRestore: Bool {
        scrollRestore.map { $0.token != lastScrollRestoreToken } ?? false
    }

    /// How wide the rows of the grid are, or the view of the filmstrip. A permanent scroll bar
    /// that comes or goes changes the width of the view but not of the rows, which always
    /// leave room for one. So the photos stay in their rows and needn't go anywhere.
    private var rowWidth: CGFloat {
        let width = scrollView?.contentView.bounds.width ?? 0
        return (collectionView?.collectionViewLayout as? ThumbnailGridLayout)?.rowWidth(in: width) ?? width
    }

    /// Remembers which photo is at the top, unless the width just changed. Then
    /// `keepPhotosInView` still needs the photo from before.
    ///
    /// - Parameter isScrolled: Whether this is another place, and not only other photos in
    ///   the same one. The next time that chidori opens, a message that came meanwhile is
    ///   gone. So the place counts from what was covered when the user scrolled there.
    private func noteScrollAnchor(isScrolled: Bool) {
        guard !hasPendingScrollRestore, !photos().itemIDs.isEmpty, let scrollView else {
            return
        }
        let width = rowWidth
        var before = barsAtPlace
        if let limits = gridLimits,
           isScrolled || barsAtOtherPlace != nil || !limits.wasAllowed(at: scrollView.contentView.bounds.minY) {
            let room = limits.room(at: scrollView.contentView.bounds.minY)
            before.covered = bars.covered + Double(room.covered - limits.now.covered)
            before.gained = bars.gained + Double(room.length - limits.now.length)
        }
        guard layout == .filmstrip || anchoredWidth == 0 || anchoredWidth == width,
              let anchor = currentScrollAnchor(below: before.covered)?.anchor else {
            return
        }
        anchoredWidth = width
        if layout == .grid {
            model.barsAtGridAnchor = before
            barsAtOtherPlace = nil
        }
        model.recordScrollAnchor(anchor, for: layout)
    }

    /// With another width, the grid has more or fewer photos in a row, but macOS
    /// keeps the scroll position. Far down in a large folder, that would show
    /// photos hundreds away. This scrolls to the last noted photo instead.
    ///
    /// The noted photo stays the same until the user scrolls. So hiding the
    /// sidebar and showing it again ends where it began, and scrolling while it
    /// slides isn't undone by its next step. The same goes for the size slider.
    private func keepPhotosInView() {
        guard !hasPendingScrollRestore, let scrollView,
              let grid = collectionView?.collectionViewLayout as? ThumbnailGridLayout else {
            return
        }
        let width = rowWidth
        guard width > 0, width != anchoredWidth else {
            return
        }
        let isFirstWidth = anchoredWidth == 0
        // Set first, because scrolling can change the width of the view and come back here.
        anchoredWidth = width
        // The first width of a new view moves nothing.
        guard !isFirstWidth else {
            return
        }
        // What AppKit scrolls on the way isn't the user's doing.
        let wasApplying = isApplyingScrollRestore
        isApplyingScrollRestore = true
        // The layout goes by the width of the collection view, which AppKit changes only later. While
        // the sidebar comes, it even makes that narrower for a moment than the grid is in the end,
        // and then the noted photo would be in a row far below.
        grid.hold(width: scrollView.contentView.bounds.width) { goToNotedPhoto() }
        isApplyingScrollRestore = wasApplying
    }

    /// Shows the photo again that was at the top when the user scrolled last. With another
    /// width it is in another row.
    private func goToNotedPhoto() {
        let change = PlaceChange(isAnotherSize: true)
        go(to: PlaceAfterChange.place(after: change, from: before(change), to: placeNow))
    }

    // MARK: - Where the photos are after a change

    // `PlaceAfterChange` decides that. Here is only what it needs to know about the view,
    // and how to scroll there.

    /// What is in view, as far as it matters for this change.
    func before(_ change: PlaceChange) -> PlaceAfterChange.Before {
        let photos = photos()
        var before = PlaceAfterChange.Before(layout: layout, order: photos.itemIDs, activeID: photos.activeID)
        guard PlaceAfterChange.keepsPhotos(after: change, in: layout) else {
            return before
        }
        if layout == .grid, change.photos == nil {
            // Only this one counts, and every step of resizing the window comes here.
            before.notedIndex = model.browserScrollAnchors[.grid].flatMap { notedIndex(of: $0.itemID) }
            return before
        }
        before.middle = Double((scrollView?.contentView.bounds.width ?? 0) / 2)
        before.photos = layout == .filmstrip ? filmstripPhotosInView() : gridPhotosInView()
        before.isAtStart = isAtStart
        return before
    }

    private var placeNow: PlaceAfterChange.Now {
        let photos = photos()
        return PlaceAfterChange.Now(
            order: photos.itemIDs, activeID: photos.activeID, activeIndex: photos.selectedIndexPath?.item,
            isLoupeOpen: model.loupe != nil, isReturning: hasPendingScrollRestore)
    }

    /// Goes to where the photos are after a change, once the view has the new ones.
    ///
    /// - Parameter before: What `before(_:)` returned, called while the view still had the former ones.
    func goOn(after change: PlaceChange, from before: PlaceAfterChange.Before) {
        if change.photos != nil || change.activePhoto != nil {
            placeAtLaunch = nil
        }
        if hasPendingScrollRestore, let restore = scrollRestore, restore.cause.givesWayToActivePhoto,
           PlaceAfterChange.placeOfActivePhoto(after: change, from: before, to: placeNow) != nil {
            // Before anything scrolls, because each step of that would go to the noted place.
            lastScrollRestoreToken = restore.token
            consumeRestoreInModel(token: restore.token)
        }
        let place = PlaceAfterChange.place(after: change, from: before, to: placeNow)
        if place == .stay, photos().itemIDs.count < before.order.count {
            stayAsFarAsPossible()
        }
        go(to: place, showingWhole: change.isAnotherSize)
        attemptPendingScrollRestore()
        if change.photos != nil {
            // The photos on screen can be others now, without any scrolling.
            noteScrollAnchor(isScrolled: false)
        }
    }

    /// - Parameter showingWhole: Moves a photo in the filmstrip that would be cut off where
    ///   it is kept. Another size moves the photos anyway, but a refresh doesn't.
    private func go(to place: PlaceAfterChange.Place, showingWhole: Bool = false) {
        guard let scrollView, let collectionView else {
            return
        }
        // The layout is brought up to date first. After `reloadData` it knows no items until then.
        switch place {
        case .stay:
            break
        case let .keep(index, distance) where layout == .filmstrip:
            collectionView.layoutSubtreeIfNeeded()
            keepInFilmstrip(index, at: distance, showingWhole: showingWhole, collectionView, scrollView)
        case let .keep(index, distance):
            keepInGrid(index, at: distance, below: coveredAtTop, collectionView, scrollView)
        case let .noted(index):
            if let anchor = model.browserScrollAnchors[layout] {
                barsAtOtherPlace = nil
                keepInGrid(index, at: anchor.offsetY, below: barsAtPlace.covered, collectionView, scrollView)
            }
        case .show:
            collectionView.layoutSubtreeIfNeeded()
            // Always the active photo. A view without a size remembers to show it.
            revealSelection()
        }
        seeNewPhotos(isScrolled: false)
    }

    // MARK: - New photos above

    /// Tells which photos the user sees now, and with that how many new ones are above.
    ///
    /// - Parameter isScrolled: Whether the user went there.
    private func seeNewPhotos(isScrolled: Bool) {
        // On the way to another place, nobody has seen these yet.
        guard layout == .grid, model.newPhotos.hasNews, !hasPendingScrollRestore, !showsActiveItemOnceCovered else {
            return
        }
        let inView = gridPhotosInView().map(\.index)
        // In a low window, all can be less than half in view.
        guard let first = inView.min() ?? currentScrollAnchor()?.index else {
            return
        }
        model.newPhotos.see(first...(inView.max() ?? first), isScrolled: isScrolled)
    }

    /// Leaves the grid where it is after photos went, or brings it to its start or end if
    /// too few are left. AppKit alone would take that for photos that bounce, and
    /// leave a space there that belonged to others.
    private func stayAsFarAsPossible() {
        guard layout == .grid, !hasPendingScrollRestore, let scrollView, let collectionView,
              scrollView.contentView.bounds.height > 0 else {
            return
        }
        let clip = scrollView.contentView
        let origin = clip.bounds.origin
        // What AppKit scrolls on the way isn't the user's doing.
        isApplyingScrollRestore = true
        defer { isApplyingScrollRestore = false }
        collectionView.layoutSubtreeIfNeeded()
        let y = gridLimits?.nearest(to: origin.y) ?? origin.y
        if clip.bounds.minY != y {
            clip.scroll(to: NSPoint(x: origin.x, y: y))
            scrollView.reflectScrolledClipView(clip)
        }
    }

    /// Puts a photo where it was, this far below the bars when they covered so much. It was
    /// at least half in view then, whatever covers it now.
    private func keepInGrid(
        _ index: Int, at distance: Double, below covered: Double,
        _ collectionView: NSCollectionView, _ scrollView: NSScrollView
    ) {
        // What AppKit scrolls on the way isn't the user's doing.
        isApplyingScrollRestore = true
        defer { isApplyingScrollRestore = false }
        collectionView.layoutSubtreeIfNeeded()
        guard let cell = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else {
            return
        }
        let place = BrowserScrollAnchor(
            itemID: photos().itemIDs[index],
            // Photos move to other columns, but the grid doesn't scroll sideways.
            offsetX: Double(cell.minX - Self.uncoveredRect(of: scrollView).minX),
            // In a smaller cell, the same distance could put it out of view.
            offsetY: max(distance, -Double(cell.height) / 2) + covered - coveredAtTop)
        _ = scroll(to: place, ofItem: index, in: collectionView, scrollView)
    }

    /// Puts the middle of a photo this far from the left edge of the view.
    private func keepInFilmstrip(
        _ index: Int, at distance: Double, showingWhole: Bool,
        _ collectionView: NSCollectionView, _ scrollView: NSScrollView
    ) {
        guard let filmstrip = collectionView.collectionViewLayout as? FilmstripLayout,
              let cell = filmstrip.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else {
            return
        }
        let clip = scrollView.contentView
        Self.growToContent(collectionView, in: clip)
        let x = cell.midX - distance
        clip.scroll(to: Self.clampedScrollOrigin(
            NSPoint(
                x: showingWhole ? max(min(x, cell.minX), cell.maxX - clip.bounds.width) : x,
                y: clip.bounds.minY),
            clipSize: clip.bounds.size,
            documentSize: filmstrip.collectionViewContentSize,
            insets: NSEdgeInsets()
        ))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Whether the user is at the start. That isn't at zero where a toolbar covers the photos.
    private var isAtStart: Bool {
        guard let scrollView else {
            return false
        }
        let origin = scrollView.contentView.bounds.origin
        return gridLimits?.isAtStart(origin.y) ?? (origin.x <= 0.5 - scrollView.contentInsets.left)
    }

    private func filmstripPhotosInView() -> [PlaceAfterChange.Before.Photo] {
        guard let filmstrip = collectionView?.collectionViewLayout as? FilmstripLayout,
              let bounds = scrollView?.contentView.bounds else {
            return []
        }
        let itemIDs = photos().itemIDs
        return filmstrip.layoutAttributesForElements(in: bounds).compactMap { cell in
            cell.indexPath.flatMap { path in
                path.item < itemIDs.count ? PlaceAfterChange.Before.Photo(
                    itemID: itemIDs[path.item], index: path.item,
                    distance: Double(cell.frame.midX - bounds.minX)) : nil
            }
        }
    }

    /// The photos that are at least half in the part that no toolbar covers.
    private func gridPhotosInView() -> [PlaceAfterChange.Before.Photo] {
        guard let scrollView, let collectionView else {
            return []
        }
        let itemIDs = photos().itemIDs
        let uncovered = Self.uncoveredRect(of: scrollView)
        return (collectionView.collectionViewLayout?.layoutAttributesForElements(in: uncovered) ?? [])
            .compactMap { cell in
                guard let index = cell.indexPath?.item, index < itemIDs.count,
                      uncovered.contains(NSPoint(x: cell.frame.midX, y: cell.frame.midY)) else {
                    return nil
                }
                return PlaceAfterChange.Before.Photo(
                    itemID: itemIDs[index], index: index,
                    distance: Double(cell.frame.minY - uncovered.minY))
            }
    }

    /// Looks through all photos only once for each noted one, and not again at
    /// every step while the window is resized.
    private func notedIndex(of itemID: Int64) -> Int? {
        let itemIDs = photos().itemIDs
        if let lastNotedIndex, lastNotedIndex < itemIDs.count, itemIDs[lastNotedIndex] == itemID {
            return lastNotedIndex
        }
        lastNotedIndex = itemIDs.firstIndex(of: itemID)
        return lastNotedIndex
    }

    @objc private func scrollViewFrameDidChange(_ notification: Notification) {
        gainedAtBottom = nextGainedAtBottom
        attemptPendingScrollRestore()
        if revealsSelectionOnceSized, let collectionView {
            // Stays at the top if the selection is in view there.
            let cell = photos().selectedIndexPath.flatMap(collectionView.layoutAttributesForItem(at:))
            if let cell, let scrollView, Self.uncoveredRect(of: scrollView).contains(cell.frame) {
                revealsSelectionOnceSized = false
            } else {
                revealSelection()
            }
        }
    }

    /// macOS has laid out the view, and has scrolled for the bars as far as it wanted.
    func scrollViewDidLayOut() {
        attemptPendingScrollRestore()
    }

    /// Shows the active photo after a launch or Loupe view, if it isn't in view. That can only
    /// be told in a window.
    func scrollViewDidTile() {
        guard showsActiveItemOnceCovered, let scrollView, let collectionView, scrollView.window != nil else {
            return
        }
        showsActiveItemOnceCovered = false
        if let cell = photos().selectedIndexPath.flatMap(collectionView.layoutAttributesForItem(at:)),
           !Self.uncoveredRect(of: scrollView).contains(cell.frame) {
            // On the way, a scroll bar can appear. Nobody has seen the photos at the noted
            // place yet, so that doesn't count as scrolling there.
            let wasApplying = isApplyingScrollRestore
            isApplyingScrollRestore = true
            revealSelection()
            isApplyingScrollRestore = wasApplying
            noteScrollAnchor(isScrolled: true)
        }
        seeNewPhotos(isScrolled: true)
    }

    /// The part of the content that is in view and not under a bar.
    ///
    /// The grid scrolls under the window's toolbar, the messages, the filter row and its own
    /// toolbar. `contentInsets` says how much is covered, and macOS lets the content scroll that
    /// much further.
    static func uncoveredRect(of scrollView: NSScrollView) -> NSRect {
        let bounds = scrollView.contentView.bounds
        let insets = scrollView.contentInsets
        return NSRect(
            x: bounds.minX + insets.left,
            y: bounds.minY + insets.top,
            width: max(0, bounds.width - insets.left - insets.right),
            height: max(0, bounds.height - insets.top - insets.bottom)
        )
    }

    /// Returns the first item that nothing covers and its offset from the
    /// uncovered part, which is stable across window resizes and item
    /// insertions.
    ///
    /// - Parameter covered: How much the bars covered when the user scrolled here, if that
    ///   counts and not what they cover now.
    func currentScrollAnchor(below covered: Double? = nil) -> (index: Int, anchor: BrowserScrollAnchor)? {
        guard let scrollView, let collectionView else {
            return nil
        }
        let photos = photos()
        let itemIDs = photos.itemIDs
        // Asks the layout, because right after `reloadData` there are no cells.
        var uncovered = Self.uncoveredRect(of: scrollView)
        if let covered {
            let end = uncovered.maxY
            uncovered.origin.y += covered - coveredAtTop
            uncovered.size.height = max(0, end - uncovered.minY)
        }
        let cells = (collectionView.collectionViewLayout?.layoutAttributesForElements(in: uncovered) ?? [])
            .compactMap { cell in cell.indexPath.map { (index: $0.item, frame: cell.frame) } }
            .filter { $0.index < itemIDs.count && $0.frame.intersects(uncovered) }
            .sorted { $0.index < $1.index }
        // Of a row that is mostly covered, the user rather sees the next one.
        guard let first = cells.first(where: {
            uncovered.contains(NSPoint(x: $0.frame.midX, y: $0.frame.midY))
        }) ?? cells.first else {
            return nil
        }
        let itemID = itemIDs[first.index]
        let itemKey = photos.loadedItems?[itemID]?.path.canonicalKey
        let anchor = BrowserScrollAnchor(
            itemID: itemID,
            itemCanonicalKey: itemKey,
            offsetX: Double(first.frame.minX - uncovered.minX),
            offsetY: Double(first.frame.minY - uncovered.minY)
        )
        return anchor.isValid ? (first.index, anchor) : nil
    }

    /// Applies the pending one-shot scroll restore once the grid has
    /// non-zero geometry and layout attributes. Returns false to retry on
    /// a later frame or bounds change; the token is consumed only after a
    /// successful scroll.
    private func attemptPendingScrollRestore() {
        guard hasPendingScrollRestore, let restore = scrollRestore else {
            return
        }
        guard let scrollView, let collectionView,
              collectionView.frame.width > 0,
              collectionView.frame.height > 0,
              scrollView.contentView.bounds.width > 0,
              scrollView.contentView.bounds.height > 0,
              // Until its first layout, messages can still come to a new view, and it has to
              // begin below them. `scrollViewDidLayOut` comes after that.
              (scrollView as? ThumbnailScrollView)?.isLaidOut != false else {
            return
        }
        let place = PlaceAfterChange.place(
            returningTo: restore.anchor.itemID, because: restore.cause, in: placeNow)
        if layout == .grid {
            // The bars from before are none of the business of a new view.
            model.barsAtGridAnchor = barsAtPlace
        }
        if case let .noted(index) = place {
            guard scroll(to: inPlace(restore.anchor), ofItem: index, in: collectionView, scrollView) else {
                return
            }
            anchoredWidth = rowWidth
        }
        lastScrollRestoreToken = restore.token
        placeAtLaunch = restore.cause == .launch ? (restore.anchor, scrollView.contentView.bounds.size) : nil
        consumeRestoreInModel(token: restore.token)
        if case .noted = place {
            if restore.cause.showsActivePhoto {
                showsActiveItemOnceCovered = true
                scrollViewDidTile()
            }
            seeNewPhotos(isScrolled: true)
        } else {
            go(to: place)
        }
    }

    /// Puts an item where the anchor has it, or as near as the content allows.
    /// Returns whether the scroll landed there.
    private func scroll(
        to anchor: BrowserScrollAnchor, ofItem index: Int,
        in collectionView: NSCollectionView, _ scrollView: NSScrollView
    ) -> Bool {
        collectionView.layoutSubtreeIfNeeded()
        let indexPath = IndexPath(item: index, section: 0)
        guard let attributes = collectionView.layoutAttributesForItem(at: indexPath) else {
            return false
        }
        let clip = scrollView.contentView
        var origin = Self.clampedScrollOrigin(
            anchor: anchor,
            itemFrame: attributes.frame,
            clipSize: clip.bounds.size,
            documentSize: Self.contentSize(of: collectionView),
            insets: scrollView.contentInsets,
            gridLimits: gridLimits
        )
        origin.y = Self.wholePixel(origin.y, in: scrollView)
        isApplyingScrollRestore = true
        Self.growToContent(collectionView, in: clip)
        clip.scroll(to: origin)
        scrollView.reflectScrolledClipView(clip)
        isApplyingScrollRestore = false
        // The clip view can clamp against a document view whose frame has
        // not caught up with the collection layout yet. A restore only consumes
        // its token once the scroll actually landed; otherwise it retries when
        // the frame or bounds change again.
        return abs(clip.bounds.origin.x - origin.x) < 0.5
            && abs(clip.bounds.origin.y - origin.y) < 0.5
    }

    /// macOS would scroll to a whole pixel itself, but only in its next layout, and then it looks
    /// as if the user had scrolled. Down, so that a photo that is exactly half in view stays that.
    private static func wholePixel(_ position: CGFloat, in scrollView: NSScrollView) -> CGFloat {
        guard let scale = scrollView.window?.backingScaleFactor else { return position }
        return (position * scale).rounded(.down) / scale
    }

    private static func contentSize(of collectionView: NSCollectionView) -> CGSize {
        let size = collectionView.collectionViewLayout?.collectionViewContentSize ?? .zero
        return size.width > 0 && size.height > 0 ? size : collectionView.frame.size
    }

    /// Pure clamping used by scroll restore and its unit tests.
    static func clampedScrollOrigin(
        anchor: BrowserScrollAnchor,
        itemFrame: CGRect,
        clipSize: CGSize,
        documentSize: CGSize,
        insets: NSEdgeInsets = NSEdgeInsets(),
        gridLimits: ScrollLimits? = nil
    ) -> CGPoint {
        clampedScrollOrigin(
            CGPoint(
                x: itemFrame.minX - CGFloat(anchor.offsetX) - insets.left,
                y: itemFrame.minY - CGFloat(anchor.offsetY) - insets.top
            ),
            clipSize: clipSize,
            documentSize: documentSize,
            insets: insets,
            gridLimits: gridLimits
        )
    }

    /// The nearest origin that `ScrollLimits` allow.
    ///
    /// - Parameter gridLimits: Set to return to where the user was, and not when they go to
    ///   another photo.
    private static func clampedScrollOrigin(
        _ origin: CGPoint, clipSize: CGSize, documentSize: CGSize, insets: NSEdgeInsets,
        gridLimits: ScrollLimits? = nil
    ) -> CGPoint {
        let width = ScrollLimits.Room(covered: insets.left, length: clipSize.width)
        let height = ScrollLimits.Room(covered: insets.top, length: clipSize.height)
        return CGPoint(
            x: ScrollLimits(
                contentLength: documentSize.width, coveredAfter: insets.right, now: width, atPlace: width
            ).nearest(to: origin.x),
            y: (gridLimits ?? ScrollLimits(
                contentLength: documentSize.height, coveredAfter: insets.bottom, now: height, atPlace: height
            )).nearest(to: origin.y)
        )
    }

    private func consumeRestoreInModel(token: Int) {
        let model = self.model
        let layout = self.layout
        Task { @MainActor in
            model.consumeScrollRestore(token: token, for: layout)
        }
    }

    /// In a view that just got its size, the collection view is still as small as
    /// its scroll view. That has nothing to scroll then, and goes back to the
    /// start as soon as macOS makes room for a toolbar.
    private static func growToContent(_ collectionView: NSCollectionView, in clip: NSClipView) {
        guard let content = collectionView.collectionViewLayout?.collectionViewContentSize else {
            return
        }
        collectionView.setFrameSize(NSSize(
            width: max(content.width, clip.bounds.width),
            height: max(content.height, clip.bounds.height)
        ))
    }

    /// Centers the selected item in the part that nothing covers.
    private func revealSelection() {
        guard let scrollView, let collectionView else {
            return
        }
        let clip = scrollView.contentView
        let size = clip.bounds.size
        revealsSelectionOnceSized = size.width <= 0 || size.height <= 0
        guard !revealsSelectionOnceSized, let selectedIndexPath = photos().selectedIndexPath,
              let layout = collectionView.collectionViewLayout,
              let cell = layout.layoutAttributesForItem(at: selectedIndexPath)?.frame else {
            return
        }
        Self.growToContent(collectionView, in: clip)
        let uncovered = Self.uncoveredRect(of: scrollView)
        var origin = clip.bounds.origin
        if self.layout == .filmstrip {
            origin.x += cell.midX - uncovered.midX
        } else {
            // If it doesn't fit, its upper edge is what counts. In a low window, that is so
            // until the filmstrip has given way to a new message.
            origin.y += min(cell.midY - uncovered.midY, cell.minY - uncovered.minY)
        }
        origin = Self.clampedScrollOrigin(
            origin,
            clipSize: size,
            documentSize: collectionView.frame.size,
            insets: scrollView.contentInsets
        )
        clip.scroll(to: NSPoint(
            x: Self.wholePixel(origin.x, in: scrollView), y: Self.wholePixel(origin.y, in: scrollView)))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Scrolls the grid by what the bars leave of it, less one row, so that a row that was cut
    /// off is whole then. Does nothing in the filmstrip.
    ///
    /// At once and not in an animation, which a held key would start again and again. For
    /// AppKit it is the user's scrolling like any other: that notes the place and counts the
    /// new photos above.
    func scrollByPage(down: Bool) {
        guard let scrollView, let grid = collectionView?.collectionViewLayout as? ThumbnailGridLayout else {
            return
        }
        let height = Self.uncoveredRect(of: scrollView).height
        // Where less than two rows have room, it goes on by one, but never past a photo.
        let page = max(height - grid.rowHeight, min(height, grid.rowHeight))
        let clip = scrollView.contentView
        userDidScroll()
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: down ? page : -page)).origin)
        scrollView.reflectScrolledClipView(clip)
    }
}
