import AppKit
import ChidoriDomain

/// Which photos look selected in the window, compared with those that are (system invariant S9).
///
/// `AppModel.selection` changes at once, and the window draws it a moment later. A key or click that
/// comes in between, or that waited while the window was busy drawing, is about the photos that looked
/// selected when the user pressed it. If something other than his own keys and clicks has selected others
/// since, such as a folder that has opened, a refresh or a filter, nothing may change.
///
/// His own changes count at once: whoever types an arrow key and then 8 means the next photo, and doesn't
/// wait until it looks selected.
///
/// `AppModel.photosNow` asks this once for every key, press and menu.
struct SeenSelection {
    /// Set while the user's own key or click changes the selection (`AppModel.changeSelection`). Every other
    /// change counts as one that he hasn't seen yet, also one that nobody thought of here.
    var isByUser = false
    /// `AppModel.selectionRevision` of the last change that the user didn't make himself.
    private var changedByApp = 0
    /// What a label goes to now.
    private var latest = MediaSelection()
    /// The grid or the large photo, whichever came into the window last. Nil while there are no photos, such as
    /// during the progress of a folder that opens.
    private var view: ObjectIdentifier?
    /// Whether that one came after there were none, and hasn't shown anything yet.
    private var isFirstToCome = false
    /// What that view showed last. The filmstrip doesn't count, because in Loupe view a label is only for the
    /// large photo.
    private var shown = MediaSelection()
    /// `AppModel.selectionRevision` of what it showed.
    private var shownRevision = 0
    /// When the window showed a change by the app last, or photos after there were none. In seconds since the
    /// Mac started, as events have it.
    private var appChangeShownAt: TimeInterval = 0

    /// - Parameter selection: What a label goes to from now on.
    mutating func noteChange(to selection: MediaSelection, revision: Int) {
        // Each refresh sets the selection, mostly to what it is already. That makes no difference to him.
        if !isByUser, !Self.looksSame(selection, latest) {
            changedByApp = revision
        }
        latest = selection
    }

    /// If the grid and Loupe view take each other's place, the new one comes before the other one goes.
    mutating func noteComing(of view: ObjectIdentifier) {
        if self.view == nil {
            isFirstToCome = true
        }
        self.view = view
    }

    mutating func noteGoing(of view: ObjectIdentifier) {
        if self.view == view {
            self.view = nil
        }
    }

    mutating func noteShown(
        _ selection: MediaSelection, revision: Int, in view: ObjectIdentifier, at time: TimeInterval
    ) {
        guard view == self.view else {
            return
        }
        let isByApp = shownRevision < changedByApp && revision >= changedByApp && !Self.looksSame(selection, shown)
        if isFirstToCome || isByApp {
            appChangeShownAt = time
        }
        isFirstToCome = false
        shown = selection
        shownRevision = revision
    }

    /// Whether these looked selected to the user, or were selected by himself since.
    ///
    /// - Parameter time: When he pressed the key or the mouse button. Nil if it was neither.
    func looked(_ selection: MediaSelection, at time: TimeInterval?) -> Bool {
        guard view != nil, !isFirstToCome, time.map({ $0 >= appChangeShownAt }) ?? true else {
            return false
        }
        return shownRevision >= changedByApp || Self.looksSame(selection, shown)
    }

    /// Where a range ends can't be seen. Comparing takes no time while both are the same set in memory.
    private static func looksSame(_ one: MediaSelection, _ other: MediaSelection) -> Bool {
        one.activeID == other.activeID && one.itemIDs == other.itemIDs
    }
}

extension AppModel {
    /// The grid or the large photo shows this from now on.
    func windowShows(_ selection: MediaSelection, revision: Int, in view: AnyObject) {
        seenPhotos.selection.noteShown(
            selection, revision: revision, in: ObjectIdentifier(view), at: ProcessInfo.processInfo.systemUptime)
    }

    /// Whether what is selected now looked so when the user pressed the key or the mouse button that the
    /// app is handling.
    var looksSelected: Bool {
        // Without a window, there is nothing to compare. The menu's keys are off then.
        guard let panels, panels.window != nil else {
            return true
        }
        return seenPhotos.selection.looked(itemsToLabel, at: Self.pressTime)
    }

    private static var pressTime: TimeInterval? {
        guard let event = NSApplication.shared.currentEvent,
              [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) else {
            return nil
        }
        return event.timestamp
    }
}
