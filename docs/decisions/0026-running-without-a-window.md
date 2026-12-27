# 0026: chidori goes on without its window

- **Status:** Accepted — 2026-12-26. Built.
- **Date:** 2026-12-26
- **Decides:** what closing the window does, and who owns the work that takes hours ([#585](https://github.com/chidori-photo/chidori/issues/585)).

## Context

- Indexing, checks for changes and backups run for hours. Nobody has to watch them.
- macOS quits an app with a single `Window` scene when that window closes. Nobody had decided that; it is the default.
- The work belonged to a view. SwiftUI cancels a view's `.task` when its window closes. Keeping only the app alive would have silently stopped checks and backups.

## Decision

1. **The app owns the work, the window only shows it.** `LibraryAppDelegate` starts `AppModel.work()` once after the launch: opening the library, the loop for due checks and the one for backups. It ends when chidori quits. A view starts only what it needs for showing something.
2. **The window really closes,** and chidori stays in the Dock. ⌘Q quits as before, with the same wait for labels and keywords.
3. **One window.** The Dock, opening chidori again and the Window menu bring it back. It also opens at every launch, whether or not it was closed before.
4. **What the user sees is in the model,** so it comes back: the folder, the filter, the selection, the place in the grid and the filmstrip, a large photo and Undo. macOS remembers the size and the place of the window.
5. **Without the window,** no thumbnails are loaded, and the decoded ones are released. Nor does chidori look for what fits an open smart collection ([decision 0023](0023-smart-collections.md)): it does so once the window is back, if something changed.
6. **Messages wait for the window.** VoiceOver says what is new when the window is back, because only then can the user read it and do something about it. Back Up Now is answered at once, because the user has just asked for it, and so is what the user does in the Settings window. While that is open, it also says at once that the catalog is damaged. The window repeats none of this.
7. **Menu items that need the window are gray.** That is everything about the photos, the selected folders and the panels, and every action that asks a question in the window. Checking for changes, pausing, resuming, stopping, retrying failed folders, looking for the volume and backing up need none.
8. **A folder panel belongs to the window that asked for it.** Folders to index are chosen in the main window, so that item is gray without it. The backup folder is chosen in the settings, which work alone.

## Not chosen

- **Hiding the window** instead of closing it. It needs less at first, but means getting between SwiftUI and its window, and the work would still depend on a view.
- **An item in the menu bar or progress in the Dock icon.** Nobody asked for either.

## What doesn't come back

Views keep these for themselves, and a new window starts with new views, as after opening chidori: which folders are expanded in the tree, whether the sidebar is hidden and how wide it is, and which part of a photo is in view at 100%.

## Open

Without a visible window, macOS may slow chidori down ([#586](https://github.com/chidori-photo/chidori/issues/586)).
