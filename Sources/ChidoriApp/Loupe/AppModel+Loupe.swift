import AppKit
import ChidoriDomain
import ChidoriServices

/// What Loupe view shows besides the active photo. `AppModel.loupe` is nil while the
/// grid is shown, so there can't be a zoom without a large photo.
struct LoupeState: Equatable {
    /// The level that the user went to. It stays on the way to the next photo, as in Lightroom,
    /// also if a photo in between doesn't have it and is shown whole.
    var level = ZoomLevel.fit
    /// The photo that couldn't be loaded last, so that only its thumbnail is there.
    var failedItem: MediaItem?
    /// Goes up when a photo that couldn't be loaded should be tried again. `LoupeView` does that.
    var retryCount = 0
}

/// Loupe view: the active photo, large, in place of the grid.
extension AppModel {
    /// Whether the switch in the toolbar does something: there is a photo to show large, or one is
    /// shown. It looks at the photos in view, so that it doesn't flicker while another folder opens.
    var canSwitchPhotoView: Bool {
        loupe != nil || shownContents.map(Self.hasPhotosInView) == true
    }

    private static func hasPhotosInView(_ contents: OpenFolderContents) -> Bool {
        !contents.snapshot.isEmpty && FolderContentsView.showsItems(of: contents)
    }

    /// Shows the active photo large. Without one, it begins with the first photo that
    /// the user sees, as the arrow keys do.
    func openLoupe() {
        guard loupe == nil, let contents = openContents, Self.hasPhotosInView(contents) else {
            return
        }
        if selectedItemID == nil {
            selectSeenItem(in: .grid)
        }
        if browserScrollAnchors[.grid] == nil {
            // A grid that nobody scrolled has noted no place and shows the start. If new photos
            // come first meanwhile, these are still the ones to go back to. No bar has come or
            // gone either, or the grid would have noted its place then.
            browserScrollAnchors[.grid] = startAnchor
            barsAtGridAnchor = BarsOverGrid()
        }
        // The large photo gets the keyboard from the grid, wherever the user was before.
        panels?.focusPhotos()
        loupe = LoupeState()
    }

    /// Goes back to the grid. It scrolls to where it was, and from there to the active
    /// photo if that isn't in view.
    func closeLoupe() {
        guard loupe != nil, !isLeavingFolder else {
            return
        }
        // The same the other way round.
        panels?.focusPhotos()
        loupe = nil
        // The grid is a new view now, which knows nothing about the old one.
        if let anchor = browserScrollAnchors[.grid] {
            scrollRestoreToken += 1
            gridScrollRestore = BrowserScrollRestore(anchor: anchor, token: scrollRestoreToken, cause: .loupe)
        }
    }

    /// Tries the photo shown again if it couldn't be loaded. Otherwise, and in the grid, this does nothing.
    func loadLoupePhotoAgain() {
        loupe?.retryCount += 1
    }

    /// Only photos have more pixels to show, and only once they could be loaded. A video
    /// plays in another app.
    var canZoomLoupe: Bool {
        guard let loupe, let item = selectedItem, item.kind == .photo, !item.isMissing else {
            return false
        }
        return loupe.failedItem.map { $0.id == item.id && $0.isSameFile(as: item) } != true
    }

    /// The levels of the active photo.
    private var loupeLevels: ZoomLevels {
        selectedItem.map(loupeZoom.levels) ?? ZoomLevels()
    }

    /// How the photo is shown now. The level chosen stays on the way through photos that have
    /// none, such as videos.
    var loupeLevel: ZoomLevel {
        guard let loupe, loupe.level != .fit, canZoomLoupe else {
            return .fit
        }
        return loupeLevels.shown(for: loupe.level)
    }

    /// Where Space, Z and a click go.
    var otherLoupeLevel: ZoomLevel {
        guard canZoomLoupe else {
            return loupeZoom.lastLevel
        }
        return loupeLevels.other(than: loupeLevel, last: loupeZoom.lastLevel)
    }

    /// Doesn't change the level used last: a photo without that one shows another instead,
    /// which the user didn't choose.
    func toggleLoupeZoom() {
        showLoupe(at: otherLoupeLevel)
    }

    /// Whether there is a larger (1) or a smaller (-1) level.
    func canStepLoupeZoom(_ step: Int) -> Bool {
        canZoomLoupe && loupeLevels.next(after: loupeLevel, step: step) != nil
    }

    /// Goes one level larger (1) or smaller (-1).
    func stepLoupeZoom(_ step: Int) {
        if canZoomLoupe, !isLeavingFolder, let level = loupeLevels.next(after: loupeLevel, step: step) {
            loupeZoom.use(level)
            showLoupe(at: level)
        }
    }

    private func showLoupe(at level: ZoomLevel) {
        if canZoomLoupe, !isLeavingFolder {
            loupe?.level = level
            say(LoupeText.zoom(level))
        }
    }

    /// Goes to the next or the previous photo in the order of the view. In Loupe view
    /// it stays within several selected photos, as in Lightroom Classic.
    ///
    /// - Parameter leavingSelection: Goes to the photo after the active one and selects only that, as in the
    ///   grid. For a key with Shift: if all stayed selected, the next key would replace what this one gave them.
    ///   Where no photo follows, only the active one stays selected.
    func stepToPhoto(forward: Bool, leavingSelection: Bool = false) {
        guard selectedItemID != nil else {
            selectSeenItem(in: loupe == nil ? .grid : .filmstrip)
            return
        }
        let staysWithin = loupe != nil && selection.count > 1 && !leavingSelection
        changeSelection(staysWithin: staysWithin) { selection, order in
            let neighbors = selection.neighbors(in: order, withinSelection: staysWithin)
            if let itemID = forward ? neighbors.next : neighbors.previous {
                // Keeps the others only if this one is selected as well.
                staysWithin ? selection.choose(itemID) : (selection = MediaSelection(itemID))
            } else if leavingSelection {
                selection = MediaSelection(selection.activeID)
            }
        }
    }

    private func selectSeenItem(in layout: ThumbnailGridViewLayout) {
        guard let order = openContents?.snapshot.itemIDs else {
            return
        }
        let seen = browserScrollAnchors[layout]?.itemID
        selectItem(order.first { $0 == seen } ?? order.first)
    }

    /// Handles the keys without ⌘ that the views with photos share.
    ///
    /// The menu has most of them too, but that isn't enough: in the released app, E only made the
    /// error sound in the grid, although the item Loupe has it. A key that the menu takes never gets
    /// here, so none works twice. Only the menu has F6 to F8 and the keys for keywords. The grid
    /// handles the arrow keys itself.
    ///
    /// - Returns: Whether the key was one of them.
    func performPhotoKey(_ event: NSEvent) -> Bool {
        if let key = AnnotationKey(event) {
            // The menu has these keys, but doesn't know all of them on every keyboard.
            perform(key)
            return true
        }
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else {
            return false
        }
        // With Caps Lock, the letters are capital ones.
        switch (event.specialKey, event.charactersIgnoringModifiers?.lowercased()) {
        case (_, " "):
            // Holding the key down would go back and forth.
            if !event.isARepeat {
                loupe == nil ? openLoupe() : toggleLoupeZoom()
            }
        case (.carriageReturn, _), (.enter, _), (_, "e"):
            openLoupe()
        case (_, "g"):
            closeLoupe()
        case (_, "z"):
            if !event.isARepeat {
                toggleLoupeZoom()
            }
        case (_, "/"):
            if !event.isARepeat {
                selectedItemID.map(toggleItem)
            }
        case (_, "\\"):
            if !event.isARepeat {
                toggleFilterBar()
            }
        case (.home, _):
            selectFirstItem()
        case (.end, _):
            selectLastItem()
        case (_, "="):
            loupe == nil ? stepThumbnailSize(1) : stepLoupeZoom(1)
        case (_, "-"):
            loupe == nil ? stepThumbnailSize(-1) : stepLoupeZoom(-1)
        case (_, "\u{1b}") where loupe != nil:
            closeLoupe()
        case (.leftArrow, _) where loupe != nil:
            stepToPhoto(forward: false)
        case (.rightArrow, _) where loupe != nil:
            stepToPhoto(forward: true)
        default:
            return false
        }
        return true
    }
}
