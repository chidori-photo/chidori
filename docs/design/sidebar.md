# Sidebar and collections

Part of [DESIGN.md](../../DESIGN.md#layout).

## Folder tree

**Sidebar:** the folder tree in a system sidebar that can be hidden, 260 points wide until the user [drags its edge](window.md#width-of-both-sides).
Every name follows the same folder symbol, which never changes.
A neutral mark near the end of the row, before the color label, shows what is left to do: an empty or half circle, arrows in a circle, a dashed circle for a folder that may have changed, or a triangle for one that is missing or couldn't be read.
The triangle has the color of all text and the others are gray, and an indexed folder has no mark, so that a problem stands out among many finished folders.
Only the folder being read and those above it have the arrows, which don't move; what waits for indexing keeps its mark, if it has one, and says so in words.
The words are in the tooltip, in VoiceOver and, for the open folder, in the subtitle.
A folder's color label comes after that, as a dot in its color without its name, which is in the tooltip.
In a selected row with the keyboard, the dot keeps its color, unlike the symbols, and has a white ring, because the highlight can have the same color.
At the very end of the row stands how many photos and videos are in the folder and all its subfolders, so that all numbers are in one column and sizes are easy to compare.
Neither a mark nor a label moves a number, and no name gives up room for a column that its own row doesn't need: without a number, the dot or else the mark is at that edge.
While chidori looks for the subfolders of a folder, “Loading…” stands before all of these, and only the name makes room for it.
The number is small, in gray that keeps a contrast of 4.5:1, and in the color of the name in a selected row with the keyboard or with Increase Contrast.
Where chidori doesn't know, there is no number: in a folder that nobody has indexed, or that may have changed and has no photo at the moment.
0 stands only for an indexed folder without photos.
The numbers follow a change within about 5 seconds.
In a narrow sidebar the name is cut off first, and the tooltip has all of it.

## Deep folders

Most folders of a real library are 7 to 10 levels deep.
So where the deepest row that is open is more than 3 levels down and has less than about 80 points for its name, all rows are indented less, in steps of 12, 10, 8, 6 and at least 5 points for each level.
Names that are cut off can be read to their end by scrolling sideways, up to 600 points.
Only the names, their symbols and the triangles scroll then: marks, dots, numbers and the highlight stay at the edge, and a name ends before them.
Where three letters have no room, what is after the name follows it out of view.
The list never scrolls sideways by itself, except that a row chosen with the keys or shown by chidori has the start of its name in view.
The collections and the choice of a folder for a rule do the same, and so does the [Keyword List](right-panel.md#keyword-list) with its boxes.

## What stays open

The folder tree, the list of collections and the [Keyword List](right-panel.md#keyword-list) stay as the user left them.
What is open and closed is the same after the list was hidden, the window was closed, chidori was quit or a new version was installed.
If everything was closed, everything is.

- **The open folder:** when chidori opens, so do the folders above the open one.
  The user can close them again, and then they stay closed until the next time.
- **The first time,** the root folder and the collection folders at the top level are open, and all keywords are closed.
  That is also so after a backup has taken the place of the catalog, because nothing says that its folders are the same ones.
- **Something new** is closed.
  A folder that is missing for now is open again when it is back, if it was open.
- **Option-click** on a triangle closes everything inside for good.
  After an ordinary click, what was open inside is open again with it.
- **Close Other Folders** closes everything but the open folder and those it is in, and **Close All Folders** everything but the root folder, without which there would be one row.
  Both also close what is open inside a closed folder, or is missing for now.
  The collections and the keywords have the same two, Close All down to their top level, because they have no root.
  Where nothing in the list is open, as with keywords, Close Other leaves the way to the row that was right-clicked, or else to the highlighted one.
  The row that was right-clicked, or else the open one, keeps its place on the screen; if it has no row anymore, the closest one around it that has one takes the place.
  What is open and selected stays so, and nothing else is highlighted.
- **What opens only for a moment** isn't remembered: a collection folder under a drag that ends elsewhere, and a folder whose subfolders weren't found.

Nothing is looked for on the NAS because it was open.

## List of collections

**Collections:** below the folder tree in the sidebar, with a hairline between them, a heading and scrolling of their own, because an expanded folder tree would push them out of reach.
Before the first one is saved, there is “No collections yet.” with a button for a new one.
A + beside the heading makes one or a collection folder.
The heading hides the list, and chidori remembers that.
When it comes back, [the same collection folders are open](#what-stays-open).
Collection folders come first, with `archivebox` as their symbol, because `folder` already stands for one on the NAS; a smart collection has `gearshape`, which is filled while it is open.
One that couldn't be opened has the triangle until it can.
Both are in the order of their names.
Only one row can be highlighted.
Going to a smart collection opens it, as in the folder tree, and the tree then has no highlight but stays expanded and scrolled.
A collection folder is only highlighted.
Something new, whichever way it was made, comes into view in its folder without a highlight, so that only what the user chose looks chosen; what is open stays open, and the keyboard stays where it was.
VoiceOver says what was saved and where.

- **Numbers:** a smart collection has the number of its photos and videos at the end of its row, which looks and stands like that of a folder; its tooltip says the same.
  Missing photos and unsupported files don't count.
  Collection folders have none for now.
  Each is counted in the background, one after the other: the open one first, then those in view, then the others.
  Opening something, indexing and hiding the list end a count, and that one goes behind the others; labeling doesn't, so the numbers follow while the user labels.
  Until it is counted, or if it can't be, there is no number, and an old one stays until the new one is there.
  The open one has the number of the photos that are shown, so it changes with Update Photos and not with each label.

- **Headings at both sides of the window:** “Folders” and “Collections” are the same component as the [headings of the right panel](right-panel.md#panel) (`SectionHeading`), 26 points high, with the name in the same place, 13 points and semibold, nearer to what is below it than to what is above, with room for a triangle before it and for a button at its end.
  Only the collections can be hidden, so only they have the triangle.
  While they are hidden, their heading names the open one after a dot (“Collections · Italy”), cut off at its end if needed with the whole name in the tooltip, or else says how many smart collections there are (“Collections · 95”), without their folders.
  VoiceOver reads both with the heading.
  The heading of the folders scrolls away with the first row, because the tree goes on under the window's toolbar; the one of the collections stays above its list.
- **Height of the two lists:** each may use what the other leaves free.
  If both need more than there is, the folders get 60 percent and the collections 40.
  Each keeps room for its heading and three rows, and has 10 points of space below the last one.
  The user can drag the line between them, or move it by one row with More Room for Collections and More Room for Folders in View > Panel Sizes.
  chidori remembers the place, and a double-click or Share Sidebar Automatically there goes back to sharing.
  A window that is too low for it moves the line for the time being.
  The collections stay at the lower edge and don't follow the folder tree, so that they keep their place while folders are opened in a sidebar with room for both.
  When the line moves, by itself or because the user drags it, the rows of both lists stay where they are on the screen: it only covers some or shows more.
  What is open or highlighted stays in view if it was, and at the start and the end of a list the rows move no further than they have to.
  So lowering the line can cover the first collections, and raising it brings them back.
  From when the pointer comes to the collections or the line until it leaves the sidebar, the line doesn't move by itself, because that would put something else under it, also while a menu, a sheet or a drag that began there takes the pointer elsewhere.

## Open smart collection

**Open smart collection:** the same views as for a folder.
The title is its name, and the subtitle says “Not everything is indexed” while that is so, before the number of photos.
The details have the collection folders that it is in.
Which photos it shows changes as The Update Rule says.
Update Photos is in the place of Show Photos in Subfolders, so nothing else in the toolbar moves; the View menu has both.
The toolbar always says in which folder the active photo is, because equal names would look alike.
The filter and its bar are off; folders keep them and the switch as they were.
If one can't be opened, what was open stays, and a message names it and the reason.

## Smart collection editor

**Smart collection editor:** a sheet with the name, the folder, the rules as one list, and Save.
New Smart Collection…, `⌘N` and the + open it with one rule to begin with; Edit Rules… in the context menu and the Library menu, a double-click, and `Return` on the open one open it for an old one.
New Smart Collection for This Folder…, in the context menu of a folder and the Library menu, opens it with the folder's name and the rule “Path contains /Winter/”.
New One Like This…, in the context menu of a smart collection and the Library menu, opens it with the rules of that one, in its collection folder and without a name.
In both, the name has the keyboard, and `Tab` goes from it to the text of the first rule for a path, which typing then replaces.
Cancel asks only about what the user changed since.
A group is a line “All of these fit”, and its rules are indented below it, less if there are many levels, so that no control is pushed out.
A rule has a menu for what it is about, one for how it is meant, and its value.
The first menu has headings, as in Lightroom Classic but without submenus, so that everything is one click away: Rating and Label (Rating, Color Label), Keywords (Keyword, Number of Keywords), File (Capture Date, Kind) and Source (Folder, Path, Collection).
A new kind of rule goes under one of them.
For a rating, that is a menu with the choices of the filter in the same order, but without Not rejected, which is “is not” and “Rejected” here.
For the number of keywords, it is a field for a whole number, or two for “is between”, and a line below says what counts: “Places > Rome counts as one keyword.”
The controls stand in columns, and a row keeps its height.
A triangle in front marks a rule that names something deleted, a missing folder, or a collection that would make a loop.
A value that is only missing isn't marked: beside Save, which is off then, stands what is missing, and only the first such thing.
A keyword is [found by typing](right-panel.md#finding-a-keyword).
A folder is chosen in the folder tree, where the arrow keys only go through it and `Return` or a click takes one.
Smart collections are a menu with their collection folders as submenus, without those that would make a loop.
Folders and collections are shown with the path to them, both written like `Trips/Italy` and cut off at the start.
Rules that the editor can't change yet are text.
Below the list stands how many photos fit, such as “1,234 photos and videos fit · Not everything is indexed”, as many as the smart collection will have; with other files among them it says “files”.
The number from before stays with “Counting…” beside it until the new one is there.
While a value is missing there is none, but “Not counted yet.” and what is missing, unless that already stands beside Save.
If nobody knows the number, a reason takes its place, never a 0.
VoiceOver says the new number after each change by the user.

## Keys and dragging in the editor

The list has the keyboard as a whole, with a frame around the chosen row, blue while it has it and otherwise in the color of text.
`↑` `↓` choose a row, `←` `→` close and open a group, `Return` goes to the row's controls, where `Tab` goes from one to the next, `Space` opens a menu or presses a button, and `Esc` goes back, and `⌫` removes the row.
`⌥↑` `⌥↓` move it within its group, `⌥←` takes it out of the group, and `⌥→` puts it at the end of the group right above it.
Every rule and group but the outermost has a handle at its left, `line.3.horizontal`.
Dragging it shows a line in the color of text where the rule would go, as far in as it would be; at the end of a group, going left or right chooses the level.
A closed group gets a frame instead and takes the rule at its end.
Without a line, as outside the list, letting go changes nothing, and `Esc` ends the drag and not the sheet.
So does any other change of the rows.
The list scrolls near its upper and lower edge.
A click on the handle, or `Space`, opens a menu with the same moves.
The moved row stays the chosen one and in view.
If a group can't go deeper, the line beside Save says why.
VoiceOver has each possible move as an action of the handle and of the list, and says the new place.

## Saving and closing the editor

`⌘Return` saves from anywhere.
Cancel and `Esc` in the list ask first if something changed.
If Save waits for earlier changes, a line says so, and Cancel takes it back.
Quitting asks the same question as Cancel.
Only one sheet or question about smart collections opens at a time.

## Making, renaming and moving

- **Collection folders:** New Collection Folder… is in the menu of the +, in every context menu of the list and in the Library menu.
  A sheet asks for the name and says where the folder will be: in the folder that is highlighted or was right-clicked, or beside the smart collection.
  A new smart collection goes to the same place, also one for a folder, and so does a saved filter.
  Only one like another goes beside that one.
  The editor of the first has a menu with all places, each folder with those it is in (“Trips/Europe”).
  If a name is refused, the sheet stays with the text and says why.
  Delete… asks first and says how much is in the folder.
  If something else is in it by then, it asks again.
  While something outside uses a smart collection in it, nothing is deleted, and a message names what does.
- **Names in the list:** Rename… in the context menu, and Rename Smart Collection… or Rename Collection Folder… in the Library menu for the highlighted one, open the sheet for a name with the old one in it.
  There is no field in the row, unlike in the Keyword List: `Return` opens and edits here, and the reason why a name is refused would need another line.
  Afterwards the row is highlighted and in view, wherever its new name put it.
- **Copies:** Duplicate in the context menu and Duplicate Smart Collection in the Library menu save a copy beside the smart collection (“Italy copy”, then “Italy copy 2”) and bring it into view, neither open nor highlighted.
  A collection folder can't be duplicated.
- **Moving in the list:** Move to in the context menu, and Move Smart Collection to or Move Collection Folder to in the Library menu, have the top level and all folders with those they are in.
  There are few, so this needs no sheet with a field as for keywords.
  The place where it is has a check mark and is gray, and a folder doesn't have itself or what is inside it there.
  Dragging does the same: the folder under the pointer is highlighted, or the whole list for the top level, because the order of the names decides everything else.
  A row that isn't a folder stands for the one that it is in.
  A place where the name is taken can be chosen, and a message says why it stays; otherwise nobody would learn the reason.
  Afterwards the row is highlighted and in view, also in a folder that was closed.
  The editor of a smart collection has the same places beside the name.
- **Saving a filter:** View > Save Filter as Smart Collection… makes one of the open folder and its filter.
  A sheet asks for the name, and says in words what goes into it and, if there are collection folders, where it will be.
  Delete… is in its context menu, and in the Library menu for the highlighted one or the highlighted collection folder.
  It asks first, with how much goes, and says that it can be undone until chidori quits.
- **After undo or redo,** the list opens and shows where the change was, but the highlight stays where it is ([decision 0023](../decisions/0023-smart-collections.md#5-undo)).
