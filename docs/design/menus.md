# Menus

Part of [DESIGN.md](../../DESIGN.md#layout).

Whatever acts on something without a place in the toolbars is in its context menu and the menu bar: a folder's label, Index Folder, Check Folder for Changes and Reveal in Finder, a photo's label and rating, Add Keywords…, Add Keywords of Active Photo, Go to Folder, Reveal in Finder, Open in External Player and Try Again.
The menu bar has everything that the toolbars have.
Its Photo menu has Color Label and Rating for all selected photos, also in Loupe view.
There as in the context menu, a label or rating has a check mark only if all of them have it.
After that come Go to Folder, Reveal in Finder and Open in External Player for the active one.
Last is Try Again for all selected photos that couldn't be loaded, gray if there are none.
The Keywords menu has three groups: what changes the keywords of the photos, what is about the Keyword List, and the keywords used last.
Rename, Move and Delete are always there.
They name the highlighted keyword, and without one they are gray.

## Context menus

**Every context menu follows these rules:**

- What can never apply to the item isn't there.
  Gray is only for what is off for a moment, and its tooltip says why.
- With several photos, the title has their number: Color Label for 40 Photos.
- It shows no keys, because the menu bar does.
  It has at most three groups, and deleting is last.
- Everything in it is also in the menu bar or a toolbar.
- The key for context menus and VoiceOver open it too.
  The key is about the active photo.

### Photos

A photo or video has the same context menu in the grid, the filmstrip and Loupe view: Color Label, Rating, Add Keywords… and Add Keywords of Active Photo, then Go to Folder, Reveal in Finder, and Open in External Player for a video, and last Try Again if one couldn't be loaded.
The first four are for all selected photos, as their keys are, also in the menu of the large photo, and so is Try Again.
A right-click on a photo that isn't selected is only about that one and changes nothing else: the selection, the active photo and the toolbars stay.
Only the item for keywords and Go to Folder select it, the first because the right panel is about the selection.
The selection never goes without a word, because Undo doesn't bring it back, so for such a photo that item is called Select and Add Keywords….
If the photo that was clicked is gone from the view or is another one by the time of the choice, nothing happens and a message says so.
Reveal in Finder and Open in External Player also end if that happens while they wait for the NAS.
A label is checked only if all of them have it.
The others are about the photo that was clicked, which among several selected ones becomes the active one.
Add Keywords of Active Photo gives the others what they lack of its keywords, at once and with a message like any keyword that is added.
Its number is that of the others that can get keywords: Add Keywords of Active Photo to 11 Others.
It is gray with the reason if only one photo is selected, or if the active photo has no keywords; a photo that isn't selected doesn't have it.
Add Keywords… goes to the field in the right panel.
It isn't there for unsupported files, and its number leaves them out.
The title never has a number that may be wrong: if some of the photos aren't loaded and the right panel hasn't counted these photos, it is Add Keywords… without one.
Go to Folder is there while the photo is from another folder than the open one, and shows it in its own.
Try Again reads each of the photos that couldn't be loaded once more, whatever the reason was, also those out of view, and changes nothing in the catalog ([#1087](https://github.com/chidori-photo/chidori/issues/1087)).
With several selected photos, its title has the number of those that failed: Try Again for 3 Photos.
It isn't there if none failed; a missing photo or an unsupported file doesn't count, because nothing was read for it.
Until the answer is there, a photo looks as before, so nothing flickers if it fails again, and the item is gray for as long as all of them are being read.
If other photos are selected by the time a label is chosen, nothing changes and a message says so.

### Keywords

A keyword has the same context menu in the Keyword List, among the keywords of the photos, in Recent Keywords and in the filter bar with its popover.
It has three groups: filter by it alone or remove it from the filter, and add it or remove it; rename or move it; delete it.
In the Keyword List, Close Other Keywords and Close All Keywords follow Move, because only there something can be closed.
It is about the keyword under the pointer, whichever one is highlighted, and opening it changes nothing.
Adding and removing does what the box in the Keyword List does, and with several photos the title says how many: Add “Rome” to 40 Photos.
If another keyword has the same name, the titles have the path (“Italy > Rome”).
An item only does what its title says: if other photos are selected by the time it is chosen, or it would do the opposite for the same ones, nothing changes and a message says so.
As everywhere, only those that can get keywords count, and videos are called photos here, because a title is short.
What is off for a moment is gray, and its tooltip says why, such as while chidori still reads which photos have the keyword.
Rename “Rome”… and Delete “Rome”… have the same titles as in the Keywords menu.

## Menu bar

The View menu starts with Grid and Loupe, and the one that is shown has a check mark.
After these come going to another photo, which photos are shown and how, the filter, and the panels, each a group of its own.
Panel Sizes, the last of these, has the steps for every edge and line between them that can be dragged.
Beside macOS's own items, the Edit menu has only Repeat and what changes the selection.
Repeat stands below Undo and Redo and says what it gives to the selected photos: Repeat “Set Red Label”, Repeat “Set 3 Stars” or Repeat “Add Rome, Harbor, 2019”.
A name is there alone unless another keyword has the same one, and after 50 letters the rest is cut off.
Without anything to repeat it is a gray Repeat ([keyboard.md](keyboard.md#rules)).
The Library menu ends with the items for the highlighted smart collection, which name the collection folder instead while one is highlighted, and, below a line, Back Up Now, available exactly when the button in the settings is.
The Help menu has Keyboard Shortcuts, which opens the [list of all keys](keyboard.md#the-list-of-all-keys), and macOS's field for searching the menus.
chidori has no help book.

## Closing what is open in a list

The folder tree, the collections and the Keyword List have two items that [close much at once](sidebar.md#what-stays-open): Close Other Folders and Close All Folders, and the same with Collection Folders and Keywords.
They are in the context menu of each list: in a group of their own for folders, and elsewhere right before the line above Delete, because there are three groups already.
In the menu bar, those for folders and collections are in the Library menu, and those for keywords in the Keywords menu.
The titles are the same in both, because Close All alone is what macOS calls closing all windows.
They have no keys.
They are gray if there is nothing to close, or while the list is hidden or narrowed by a text, and their tooltip says which.
An open folder inside a closed one doesn't count for that, because nobody would see a change.

## Items for folders

A context menu has Index Folder only while something in the folder is left to index or to check again.
Reindex Folder is in the Library menu, where it is about the folders selected in the tree.
The items for folders say so there, because the Photo menu has the same for photos: Folder Color Label, or Color Label for 3 Folders, and Reveal Folder in Finder.

New Smart Collection for This Folder… is the last of the items about the folder in its context menu, and follows New Smart Collection… in the Library menu.
With several folders it is gray, and its tooltip says why.
It isn't left out there as Reveal in Finder is, because the user would look for it.

Check Folder for Changes is in both menus, for the selected folders and everything inside them.
The context menu has it only if something there was indexed before, or if the folder is missing and may be back.
While chidori indexes, it isn't gray: it comes next, and its tooltip and the status say so.
Only a second one is gray while the first goes on.
The status names the folder, as in “Checking “Italy” for changes”, and at the end a message says what was found: “Checked “Italy”: 3 new photos, 1 missing. If photos were moved to another folder, check that one too.”
The second sentence is there only if photos went missing and weren't recognized elsewhere, because checking another folder can only help then.
A folder that was chosen and is gone itself doesn't count as checked: ““Italy” is missing.”
The message is a note if nothing changed, and a problem if a folder couldn't be read.
It names that folder if it is only one: “Checked “Italy”: no changes. “Rome” couldn't be read.”
If nothing else was looked at, it says only “Italy” couldn't be read.
A number and what it counts stay on one line.
