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
    /// Whether the photo is of a rejected or missing item.
    var isDimmed: Bool {
        get { dimming != nil }
        set {
            guard newValue != isDimmed else {
                return
            }
            if newValue {
                let view = DimmingView(frame: bounds)
                view.wantsLayer = true
                view.autoresizingMask = [.width, .height]
                addBelowBadges(view)
                dimming = view
            } else {
                dimming?.removeFromSuperview()
                dimming = nil
            }
        }
    }

    /// Only there while it is needed, which is seldom.
    private var dimming: DimmingView?

    /// The badges stay as clear as those of other photos.
    private func addBelowBadges(_ view: NSView) {
        if let badge = subviews.first(where: { $0 is ThumbnailBadge }) {
            addSubview(view, positioned: .below, relativeTo: badge)
        } else {
            addSubview(view)
        }
    }

    /// Stays once it is there, because most cells show one before each photo.
    private var loadingArea: LoadingAreaView?

    /// The one in the middle of the plain area. Made when it is needed for the first time, because most
    /// photos are there before.
    private var loadingSymbolView: NSImageView?

    /// Nil if there is none, or no plain area.
    var loadingSymbol: PlaceholderSymbol? {
        didSet {
            guard loadingSymbol != oldValue else {
                return
            }
            if loadingSymbol != nil, loadingSymbolView == nil {
                let view = NSImageView()
                view.contentTintColor = contentTintColor
                // As with the other parts of a cell, its own label says all of it.
                view.cell?.setAccessibilityElement(false)
                addBelowBadges(view)
                loadingSymbolView = view
            }
            loadingSymbolView?.image = loadingSymbol?.image
            loadingSymbolView?.isHidden = loadingSymbol == nil
            needsLayout = true
        }
    }

    /// Shows a plain area without a symbol instead of a photo.
    ///
    /// - Parameter shape: That of the photo that is loading, or nil if nobody knows it.
    func showLoadingArea(_ shape: PixelSize?) {
        endFade()
        image = nil
        isDimmed = false
        let area = loadingArea ?? LoadingAreaView()
        if loadingArea == nil {
            addBelowBadges(area)
            loadingArea = area
        }
        area.isHidden = false
        loadingSymbol = nil
        self.shape = shape
    }

    /// - Parameter fadesIn: Whether it takes the place of the plain area with a short fade.
    func show(photo: NSImage, _ shape: PixelSize, isDimmed: Bool, fadesIn: Bool) {
        if image !== photo {
            fadesIn ? fade() : endFade()
            image = photo
        }
        hideLoadingArea()
        imageScaling = .scaleProportionallyUpOrDown
        self.isDimmed = isDimmed
        self.shape = shape
    }

    /// Symbols keep their own small size in the middle of the square.
    func show(_ symbol: PlaceholderSymbol) {
        endFade()
        hideLoadingArea()
        isDimmed = false
        imageScaling = .scaleNone
        image = symbol.image
        shape = nil
    }

    private func hideLoadingArea() {
        loadingArea?.isHidden = true
        loadingSymbol = nil
    }

    /// Lets go of the picture, so that its memory can be used for others.
    func releasePicture() {
        endFade()
        image = nil
    }

    /// Lets what is shown next take the place of what is there now with a short fade. This is a
    /// *transition*: Core Animation goes from a picture of the layer, with all that lies on it, to the
    /// new one. So the photo, its dimming and the end of the plain area are one change, and a badge
    /// that stays doesn't seem to move.
    private func fade() {
        let duration = Motion.photo * Motion.timeScale.arrival
        guard duration > 0, !Motion.isReduced() else {
            return
        }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = duration
        fade.timingFunction = Motion.timingFunction
        layer?.add(fade, forKey: kCATransition)
    }

    private func endFade() {
        layer?.removeAnimation(forKey: kCATransition)
    }

    /// The badge of a photo with keywords, or nil if this one has none.
    var keywordBadge: KeywordBadge? { madeBadge?.isHidden == false ? madeBadge : nil }

    /// Stays once it is there, because cells are used again for photos with and without keywords.
    private var madeBadge: KeywordBadge?

    /// - Parameter itemID: Nil for a photo without keywords.
    func showKeywordBadge(of itemID: Int64?, namesFrom source: AppModel?) {
        guard let itemID else {
            madeBadge?.isHidden = true
            madeBadge?.itemID = nil
            return
        }
        let badge = madeBadge ?? KeywordBadge()
        madeBadge = badge
        badge.isHidden = false
        badge.source = source
        badge.itemID = itemID
        if badge.superview == nil {
            addSubview(badge)
        }
        needsLayout = true
    }

    /// The badge of a missing photo that still has its thumbnail, or nil if this one has none.
    var missingBadge: ThumbnailBadge? { madeMissingBadge?.isHidden == false ? madeMissingBadge : nil }

    private var madeMissingBadge: ThumbnailBadge?

    func showMissingBadge(_ isShown: Bool) {
        guard isShown != (missingBadge != nil) else {
            return
        }
        let badge = madeMissingBadge ?? Self.makeMissingBadge()
        madeMissingBadge = badge
        badge.isHidden = !isShown
        if badge.superview == nil {
            addSubview(badge)
        }
        needsLayout = true
    }

    private static func makeMissingBadge() -> ThumbnailBadge {
        let badge = ThumbnailBadge(.missingOnBadge)
        // The same word as below the photo. VoiceOver reads it there and doesn't stop at the badge.
        badge.setAccessibilityLabel("Missing")
        return badge
    }

    /// Nil if this isn't a video.
    var videoPill: VideoPill? { madeVideoPill?.isHidden == false ? madeVideoPill : nil }

    /// Made for the first video in this cell, so photos have no view for it.
    private var madeVideoPill: VideoPill?
    /// How large the length is.
    private var lengthRole = TextRole.small

    /// - Parameter length: Nil if nobody knows it.
    func showVideoPill(_ length: VideoLength?, _ role: TextRole) {
        let pill = madeVideoPill ?? VideoPill()
        madeVideoPill = pill
        pill.isHidden = false
        pill.length = length
        lengthRole = role
        if pill.superview == nil {
            addSubview(pill)
        }
        // Also for the next video in the same cell, whose picture can have another shape.
        needsLayout = true
    }

    func hideVideoPill() {
        madeVideoPill?.isHidden = true
    }

    override func layout() {
        super.layout()
        let photo = ThumbnailArea.area(of: shape, in: bounds)
        if let loadingArea, !loadingArea.isHidden {
            // Whole pixels, so that none is only half covered.
            loadingArea.frame = backingAlignedRect(photo, options: .alignAllEdgesNearest)
        }
        layOutBadges(on: photo)
        layOutLoadingSymbol()
    }

    /// In the middle, or above the badges if they are in the way, as on a video in the filmstrip.
    private func layOutLoadingSymbol() {
        guard let view = loadingSymbolView, !view.isHidden, let size = view.image?.size else {
            return
        }
        // Whole points, so that no pixel is only half covered.
        var frame = NSRect(
            x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
            width: size.width, height: size.height)
        if let badge = shownBadges.first(where: { $0.frame.intersects(frame) })?.frame {
            let gap = ThumbnailBadge.gap
            frame.origin.y = isFlipped ? badge.minY - gap - size.height : badge.maxY + gap
        }
        view.frame = frame
    }

    /// From the corner to the left (The Badge Rule).
    private var badgesAtRight: [ThumbnailBadge] {
        [keywordBadge, missingBadge].compactMap(\.self)
    }

    private var shownBadges: [ThumbnailBadge] {
        badgesAtRight + [videoPill].compactMap(\.self)
    }

    private func layOutBadges(on photo: NSRect) {
        let badges = shownBadges
        guard !badges.isEmpty else {
            return
        }
        videoPill?.fit(onPhotoOfWidth: photo.width, badgesAtRight: badgesAtRight.count, lengthRole)
        let (side, inset, gap) = (ThumbnailBadge.side, ThumbnailBadge.inset, ThumbnailBadge.gap)
        let width = badges.reduce(-gap) { $0 + $1.frame.width + gap }
        // Where the photo is too narrow or low for the badges and their margins, as a panorama in the
        // filmstrip, they are one row in the middle and reach as far beyond the photo on both sides.
        let (x, y) = (min(inset, (photo.width - width) / 2), min(inset, (photo.height - side) / 2))
        // Whole points, so that no pixel is only half covered.
        let bottom = (isFlipped ? photo.maxY - side - y : photo.minY + y).rounded()
        videoPill?.setFrameOrigin(NSPoint(x: (photo.minX + x).rounded(), y: bottom))
        for (index, badge) in badgesAtRight.enumerated() {
            badge.setFrameOrigin(NSPoint(
                x: (photo.maxX - side - x).rounded() - (side + gap) * CGFloat(index), y: bottom))
        }
    }

    /// The shape of the photo, also while it is still loading. Nil for a symbol, which stands for a
    /// photo of any shape, and if nobody knows it.
    private var shape: PixelSize? {
        didSet {
            if shape != oldValue {
                needsLayout = true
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
        }
    }
}

/// The plain area that has the place of a photo while it loads.
private final class LoadingAreaView: NSView {
    override var wantsUpdateLayer: Bool { true }

    /// AppKit calls it again when the appearance changes. One step darker or lighter than the square
    /// behind it, which has the same color on the window's background.
    override func updateLayer() {
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }
}

/// Lets a rejected or missing photo recede into the background. Its colors stay, only paler.
private final class DimmingView: NSView {
    // A plain layer and not `draw`, which macOS lets go beyond the view and over other cells.
    override var wantsUpdateLayer: Bool { true }

    /// AppKit calls it again when the appearance changes.
    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.65).cgColor
    }
}

/// The line that fills the space around a selected photo, up to the photo's edge. It is a border and
/// not a filled square behind the photo: the gray beside a photo that isn't square lets through what
/// is below it.
private final class SelectionOutlineView: NSView {
    /// Blue instead of gray.
    var isEmphasized = false {
        didSet {
            if isEmphasized != oldValue {
                needsDisplay = true
            }
        }
    }

    override var wantsUpdateLayer: Bool { true }

    /// AppKit calls it again when the appearance changes. Both colors have a contrast of about 4:1
    /// to the window's background, in light and dark. AppKit's color for a selection without the
    /// keyboard is made for the background of text: a line in it has only 1.4:1.
    override func updateLayer() {
        layer?.borderWidth = ThumbnailGridMetrics.margin
        layer?.borderColor = (isEmphasized ? NSColor.controlAccentColor : .gray).cgColor
    }
}

/// The dashed line in the space around a photo while a menu is about it. AppKit draws it
/// again in the right color when the appearance changes.
private final class MenuOutlineView: NSView {
    private static let lineWidth: CGFloat = 2
    /// How far it reaches beyond the photo. A point is left between the two.
    static let reach = lineWidth + 1

    override func draw(_ dirtyRect: NSRect) {
        let line = NSBezierPath(rect: bounds.insetBy(dx: Self.lineWidth / 2, dy: Self.lineWidth / 2))
        line.lineWidth = Self.lineWidth
        line.setLineDash([6, 4], count: 2, phase: 0)
        NSColor.labelColor.setStroke()
        line.stroke()
    }
}

/// The whole cell, as VoiceOver and the mouse see it.
private final class ThumbnailCellView: NSView, NSViewToolTipOwner {
    var onPress: (() -> Void)?
    var makeMenu: (() -> NSMenu?)?
    /// Says what the tooltip has at a place in this view, also for the parts of the cell that make
    /// this view the owner of theirs. Asked only when macOS is about to show it.
    var makeToolTip: ((NSPoint) -> String)?
    /// Says what is wrong with the photo, and what helps.
    var makeHelp: (() -> String?)?
    private var toolTipTag: ToolTipTag?

    /// The area of a tooltip doesn't grow with its view. A cell keeps its size while the photos
    /// scroll, so nothing happens here then.
    override func setFrameSize(_ newSize: NSSize) {
        let isSameSize = newSize == frame.size
        super.setFrameSize(newSize)
        guard toolTipTag == nil || !isSameSize else {
            return
        }
        toolTipTag.map(removeToolTip)
        toolTipTag = addToolTip(bounds, owner: self, userData: nil)
    }

    func view(
        _ view: NSView, stringForToolTip tag: ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?
    ) -> String {
        makeToolTip?(convert(point, from: view)) ?? ""
    }

    // macOS does the same for a plain `toolTip`.
    override func accessibilityHelp() -> String? { makeHelp?() }

    override func accessibilityPerformShowMenu() -> Bool {
        // As after a right-click, the collection view learns that it opens and closes.
        openForVoiceOver(makeMenu?(), tellingTo: superview)
    }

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
    private var configuredFailure: ThumbnailFailure?
    /// Where the cell is. A new one has the lines of the grid.
    private var configuredLayout = ThumbnailGridViewLayout.grid
    private var nameHeightConstraint: NSLayoutConstraint?
    private var captionHeightConstraint: NSLayoutConstraint?
    private var captionLeading: NSLayoutConstraint?
    private var captionTrailing: NSLayoutConstraint?
    /// What the line below the photo says.
    private var captionDetail = ""
    private var captionLabel: Label?
    private var captionRating = Rating.unrated
    /// What the labels are called.
    private var configuredLabels = ColorLabelText.colors
    /// How wide the line below the photo was when it was put together.
    private var captionWidth: CGFloat = 0
    /// Where the line below the photo has a tooltip of its own.
    private var captionToolTip: (tag: NSView.ToolTipTag, area: NSRect)?
    private var configuredPlaceholderID: Int64?
    private var configuredUnavailableID: Int64?
    /// Nil if the item has no keywords.
    var keywordBadge: KeywordBadge? { thumbnailView.keywordBadge }

    /// Nil if the item isn't missing, or if its symbol already says so in place of the photo.
    var missingBadge: ThumbnailBadge? { thumbnailView.missingBadge }

    /// Nil if the item isn't a video.
    var videoPill: VideoPill? { thumbnailView.videoPill }

    /// Whether this place in the window is on the badge for keywords.
    func isOnKeywordBadge(_ point: NSPoint) -> Bool {
        keywordBadge.map { $0.bounds.contains($0.convert(point, from: nil)) } == true
    }

    /// The item that the cell shows, or nil while AppKit keeps it to use it again.
    private(set) var representedItemID: Int64?
    /// Selects the item for VoiceOver, like a click with these keys held down.
    var onAccessibilityClick: ((Int64, NSEvent.ModifierFlags) -> Void)?
    /// Makes the item's context menu for VoiceOver, like a right-click.
    var onAccessibilityMenu: ((Int64) -> NSMenu?)?
    /// Knows the names of the item's keywords, for the tooltip of their badge.
    weak var model: AppModel?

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

    /// Whether the selection is blue, because the keys go to the photos in this view, or gray.
    /// AppKit calls it that in the rows of its lists.
    var isEmphasized = false {
        didSet {
            if isEmphasized != oldValue, selectionState != .none {
                showSelection()
                updateCaption()
            }
        }
    }

    /// Stays once it is there, because cells are used again for photos that are selected or not.
    private var selectionOutline: SelectionOutlineView?

    /// Whether an open menu is about this photo although it isn't selected.
    var isOutlinedForMenu: Bool {
        get { menuOutline != nil }
        set {
            guard newValue != isOutlinedForMenu else {
                return
            }
            if newValue {
                showMenuOutline()
            } else {
                menuOutline?.removeFromSuperview()
                menuOutline = nil
            }
        }
    }

    /// Only there while it is shown, which is seldom.
    private var menuOutline: MenuOutlineView?

    private func showMenuOutline() {
        let outline = MenuOutlineView()
        view.addSubview(outline)
        surroundPhoto(with: outline, reach: MenuOutlineView.reach)
        menuOutline = outline
    }

    /// - Parameter reach: How far the outline goes beyond the photo.
    private func surroundPhoto(with outline: NSView, reach: CGFloat) {
        outline.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            outline.centerXAnchor.constraint(equalTo: thumbnailView.centerXAnchor),
            outline.centerYAnchor.constraint(equalTo: thumbnailView.centerYAnchor),
            outline.widthAnchor.constraint(equalTo: thumbnailView.widthAnchor, constant: 2 * reach),
            outline.heightAnchor.constraint(equalTo: thumbnailView.heightAnchor, constant: 2 * reach),
        ])
    }

    private func showSelectionOutline() {
        guard selectionState != .none else {
            selectionOutline?.isHidden = true
            return
        }
        let outline = selectionOutline ?? SelectionOutlineView()
        outline.isHidden = false
        outline.isEmphasized = isEmphasized
        if selectionOutline == nil {
            outline.wantsLayer = true
            view.addSubview(outline, positioned: .below, relativeTo: thumbnailView)
            surroundPhoto(with: outline, reach: ThumbnailGridMetrics.margin)
            selectionOutline = outline
        }
    }

    /// The active one of several also has a filled name, as selected files do in Finder. So it differs
    /// by more than color, and nothing covers the photo. The filmstrip has no names and fills its only
    /// line.
    private func showSelection() {
        showSelectionOutline()
        let isActive = selectionState == .active
        let fill = isEmphasized ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
        nameLabel.drawsBackground = isActive
        nameLabel.backgroundColor = fill
        stateLabel.drawsBackground = isActive && !showsName
        stateLabel.backgroundColor = fill
        nameLabel.textColor = isActive && isEmphasized ? .alternateSelectedControlTextColor : .labelColor
    }

    private func updateSelectionAppearance() {
        showSelection()
        let isSelected = selectionState != .none
        view.setAccessibilitySelected(isSelected)
        view.setAccessibilityValue(selectionState == .active ? "Active" : nil)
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
        root.makeMenu = { [weak self] in
            self.flatMap { cell in cell.representedItemID.flatMap { cell.onAccessibilityMenu?($0) } }
        }
        root.makeToolTip = { [weak self] in self?.tooltip(at: $0) ?? "" }
        root.makeHelp = { [weak self] in self?.problem }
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
        // As wide as the cell and not only as the photo: below the smallest photo, "Purple" and
        // "Missing" have no room beside each other otherwise.
        let captionLeading = stateLabel.leadingAnchor.constraint(
            equalTo: thumbnailView.leadingAnchor, constant: -captionBeyondPhoto)
        let captionTrailing = stateLabel.trailingAnchor.constraint(
            equalTo: thumbnailView.trailingAnchor, constant: captionBeyondPhoto)
        self.captionLeading = captionLeading
        self.captionTrailing = captionTrailing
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
            captionLeading,
            captionTrailing,
            captionHeight,
        ])
        self.view = root
    }

    /// Why the photo can't be shown, and what helps, or that it takes long. Nil if nothing is wrong.
    private var problem: String? {
        if configuredUnavailableID != nil {
            return ThumbnailTooltip.detailsUnavailable
        }
        let problem = configuredItem.flatMap {
            ThumbnailTooltip.problem(with: $0, configuredState, failure: configuredFailure)
        }
        return problem ?? (showsLoadingSymbol ? ThumbnailTooltip.stillLoading(configuredItem?.kind) : nil)
    }

    /// What the tooltip says at a place in the cell's view.
    func tooltip(at point: NSPoint) -> String {
        func contains(_ part: NSView) -> Bool { part.bounds.contains(part.convert(point, from: view)) }
        // These three have tooltips of their own, and the badge for missing none. They say the same whichever one macOS asks.
        if let keywordBadge, contains(keywordBadge) {
            return keywordBadge.tooltipText
        }
        if let videoPill, contains(videoPill) {
            return videoPill.tooltipText
        }
        if let labelTooltip, captionToolTipArea.contains(stateLabel.convert(point, from: view)) {
            return labelTooltip
        }
        guard let configuredItem else {
            // Without the details, there is no name.
            return problem ?? ""
        }
        return ThumbnailTooltip.text(
            name: configuredItem.displayName, isNameShown: showsName && !isNameCutOff, problem: problem)
    }

    /// The whole name of the label, if it is one of the user's own or if the line has no room for it.
    private var labelTooltip: String? {
        guard let captionLabel else {
            return nil
        }
        let isShown = stateLabel.stringValue.contains(configuredLabels.name(for: captionLabel))
        return isShown ? configuredLabels.tooltip(for: captionLabel) : configuredLabels.labelText(for: captionLabel)
    }

    /// The part of the line that is below the photo, in the grid as in the filmstrip. Beside it, the
    /// tooltip is that of the photo.
    private var captionToolTipArea: NSRect { stateLabel.bounds.insetBy(dx: captionBeyondPhoto, dy: 0) }

    /// AppKit offers a larger frame for a text that it cuts off. This measures the name, so it is
    /// only for when the mouse rests on the photo.
    private var isNameCutOff: Bool {
        nameLabel.cell?.expansionFrame(withFrame: nameLabel.bounds, in: nameLabel) != .zero
    }

    /// The filmstrip has no names at any size.
    private var showsName: Bool { configuredLayout == .grid }

    /// In the filmstrip, the line with label and state takes the place of the name.
    private func use(_ layout: ThumbnailGridViewLayout) {
        guard configuredLayout != layout else {
            return
        }
        configuredLayout = layout
        nameLabel.isHidden = !showsName
        nameHeightConstraint?.constant = showsName ? ThumbnailGridMetrics.nameHeight : 0
        captionHeightConstraint?.constant = showsName
            ? ThumbnailGridMetrics.captionHeight
            : ThumbnailGridMetrics.filmstripCaptionHeight
        captionLeading?.constant = -captionBeyondPhoto
        captionTrailing?.constant = captionBeyondPhoto
    }

    /// How far the line below the photo goes beyond the photo on both sides: to the edges of the
    /// cell. A text field is a little wider than its constraints say. In the filmstrip, the line
    /// is filled below the active photo, and stays as wide as the photo.
    private var captionBeyondPhoto: CGFloat {
        showsName ? ThumbnailGridMetrics.margin - stateLabel.alignmentRectInsets.left : 0
    }

    /// Whether the user waits for the photo: a plain area is in its place.
    private(set) var isWaiting = false

    /// Whether that area has a symbol, because the user has waited for long. Off again with each photo
    /// that the cell gets.
    var showsLoadingSymbol: Bool {
        get { thumbnailView.loadingSymbol != nil }
        set {
            if isWaiting {
                thumbnailView.loadingSymbol = newValue ? .loading(configuredItem?.kind) : nil
            }
        }
    }

    /// Shows a plain square until the item's details arrive, and says nothing about it. Remembers its
    /// ID all the same.
    func configurePlaceholder(
        itemID: Int64,
        layout: ThumbnailGridViewLayout = .grid
    ) {
        if configuredPlaceholderID == itemID,
           configuredItem == nil,
           configuredLayout == layout {
            return
        }
        configuredPlaceholderID = itemID
        configuredUnavailableID = nil
        configuredItem = nil
        configuredState = nil
        use(layout)
        representedItemID = itemID
        isWaiting = true
        thumbnailView.showLoadingArea(nil)
        thumbnailView.showMissingBadge(false)
        thumbnailView.showKeywordBadge(of: nil, namesFrom: nil)
        thumbnailView.hideVideoPill()
        nameLabel.stringValue = ""
        setCaption(detail: "", label: nil)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        updateSelectionAppearance()
        view.setAccessibilityLabel("Loading media item")
    }

    /// Shows a terminal unavailable tile when metadata cannot be loaded for a
    /// snapshot ID (catalog read failure or a vanished row).
    func configureUnavailable(
        itemID: Int64,
        layout: ThumbnailGridViewLayout = .grid
    ) {
        if configuredUnavailableID == itemID,
           configuredItem == nil,
           configuredLayout == layout {
            return
        }
        configuredUnavailableID = itemID
        configuredPlaceholderID = nil
        configuredItem = nil
        configuredState = nil
        use(layout)
        representedItemID = itemID
        isWaiting = false
        thumbnailView.show(.failed)
        thumbnailView.showMissingBadge(false)
        thumbnailView.showKeywordBadge(of: nil, namesFrom: nil)
        thumbnailView.hideVideoPill()
        nameLabel.stringValue = LoupeText.unavailable
        setCaption(detail: showsName ? "" : LoupeText.unavailable, label: nil)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        updateSelectionAppearance()
        view.setAccessibilityLabel("Unavailable media item")
    }

    /// - Parameters:
    ///   - failure: Why the thumbnail couldn't be loaded. Nil if it could, or if nobody knows.
    ///   - fadesIn: Whether the photo may fade in, if this cell showed that it was loading. Not
    ///     while the user scrolls, nor in a cell that the collection view has just handed out.
    func configure(
        item: MediaItem,
        state: ThumbnailState?,
        failure: ThumbnailFailure? = nil,
        labels: ColorLabelText,
        layout: ThumbnailGridViewLayout = .grid,
        fadesIn: Bool = false
    ) {
        if configuredItem == item,
           configuredLabels == labels,
           configuredState == state,
           configuredFailure == failure,
           configuredPlaceholderID == nil,
           configuredUnavailableID == nil,
           configuredLayout == layout {
            return
        }
        let wasWaiting = isWaiting && representedItemID == item.id
        configuredItem = item
        configuredLabels = labels
        configuredState = state
        configuredFailure = failure
        configuredPlaceholderID = nil
        configuredUnavailableID = nil
        use(layout)
        representedItemID = item.id
        nameLabel.stringValue = item.displayName
        updateSelectionAppearance()
        showPicture(of: item, state, fadesIn: fadesIn && wasWaiting)
        thumbnailView.showKeywordBadge(of: item.hasKeywords ? item.id : nil, namesFrom: model)
        if case .video(let video) = item.metadata {
            thumbnailView.showVideoPill(
                VideoLength(milliseconds: video.durationMilliseconds), showsName ? .small : .smallest)
        } else {
            thumbnailView.hideVideoPill()
        }

        // Nothing about loading, which would come and go below every photo.
        let detail = if item.isMissing {
            LoupeText.state(for: .photo(.missing))
        } else if item.kind == .unsupported {
            LoupeText.state(for: .photo(.unsupported))
        } else if state == .unavailable {
            failure.map(LoupeText.state) ?? LoupeText.unavailable
        } else {
            ""
        }
        setCaption(detail: detail, label: item.colorLabel, rating: item.rating)

        var parts = [item.displayName]
        switch item.kind {
        case .video: parts.append("Video")
        case .photo where !item.isMissing: parts.append("Photo")
        case .photo, .unsupported: break
        }
        if !detail.isEmpty {
            parts.append(detail)
        } else if state == .loading {
            parts.append("Loading")
        }
        if let rating = RatingText.spoken(item.rating) {
            parts.append(rating)
        }
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        view.setAccessibilityLabel(
            labels.accessibilityLabel(parts: parts, label: item.colorLabel, hasKeywords: item.hasKeywords))
    }

    private func showPicture(of item: MediaItem, _ state: ThumbnailState?, fadesIn: Bool) {
        isWaiting = false
        var hasSymbol = false
        switch state {
        case _ where item.kind == .unsupported, .unavailable:
            hasSymbol = true
            thumbnailView.show(.standIn(for: item, hasFailed: true))
        case .loaded(let thumbnail):
            thumbnailView.show(
                photo: thumbnail.image,
                ThumbnailArea.shape(ofThumbnail: thumbnail.photo.size, photo: LoupeLayout.fullSize(of: item)),
                isDimmed: item.isMissing || item.rating == .rejected, fadesIn: fadesIn)
        case .loading, .none:
            isWaiting = true
            thumbnailView.showLoadingArea(LoupeLayout.fullSize(of: item))
        }
        // A missing one from the cache has it, also while it is looked up there. Without one, the symbol
        // in place of the photo says it.
        thumbnailView.showMissingBadge(item.isMissing && !hasSymbol)
    }

    /// Lets go of the picture when the cell is out of view. AppKit keeps such cells to use
    /// them again, and `AppModel` could otherwise not free the pictures in them.
    ///
    /// Not in `prepareForReuse`: AppKit calls that only when it takes the cell out again.
    /// Then it also asks for the cell's new content, before anything is drawn. So the cell
    /// forgets what it showed, or it would stay empty if it gets the same photo.
    func releasePicture() {
        representedItemID = nil
        configuredItem = nil
        configuredState = nil
        configuredPlaceholderID = nil
        configuredUnavailableID = nil
        isWaiting = false
        thumbnailView.releasePicture()
    }

    private func setCaption(detail: String, label: Label?, rating: Rating = .unrated) {
        captionDetail = detail
        captionLabel = label
        captionRating = rating
        updateCaption()
    }

    /// A line that is wider or narrower has room for more or fewer stars, or more or less of a
    /// name.
    override func viewDidLayout() {
        super.viewDidLayout()
        if captionLabel != nil || captionRating != .unrated, stateLabel.bounds.width != captionWidth {
            updateCaption()
        }
        // A tooltip changes on the way from the photo to the line only if the line has one of its
        // own. AppKit keeps its area when the line gets another size.
        let area = captionToolTipArea
        if captionToolTip?.area != area {
            (captionToolTip?.tag).map(stateLabel.removeToolTip)
            captionToolTip = (stateLabel.addToolTip(area, owner: view, userData: nil), area)
        }
    }

    private func updateCaption() {
        captionWidth = stateLabel.bounds.width
        // A text field keeps 4 points free at either end. That of a new cell is as wide as an empty
        // text, and gets its line again as soon as it is laid out.
        let room = captionWidth - 8
        let lineWidth = room > 0 ? room : .infinity
        let label = captionLabel.map { LabelInCaption($0, configuredLabels) }
        stateLabel.attributedStringValue = showsName
            ? CellCaption.text(detail: captionDetail, label: label, rating: captionRating, lineWidth: lineWidth)
            : FilmstripCaption.text(
                detail: captionDetail,
                label: label,
                rating: captionRating,
                fill: selectionState != .active ? .none : isEmphasized ? .blue : .gray,
                lineWidth: lineWidth
            )
    }
}
