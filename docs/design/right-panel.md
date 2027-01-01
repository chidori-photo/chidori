# Right panel

Part of [DESIGN.md](../../DESIGN.md#layout).

Its keys are in [keyboard.md](keyboard.md), and the context menu of a keyword is in [menus.md](menus.md#keywords).

## Panel

**Right panel:** hidden until the user shows it with F8, in the View menu or with its button in the window's toolbar, with a line at its edge.
It is 240 points wide until the user [drags that edge](window.md#width-of-both-sides).
It is macOS's own inspector, with the same glass as the sidebar at the other side: both have the same tone, edge and corners, go up to the upper edge of the window, and get a little color from the photos beside them.
Nothing in it has glass of its own.
Like the filmstrip, it appears at once.
Dragging its edge to that of the window hides it too, as with the sidebar.
The smallest window has room for it, so showing or hiding it never changes the size or place of the window.
It has sections as in Lightroom Classic, each with a heading that closes it, which looks as those [in the sidebar](sidebar.md#list-of-collections).
So far these are Keywording, Recent Keywords and the Keyword List.
The Keyword List scrolls by itself, in the lower half of the panel with a line above it, and the other two scroll together in the upper half.
The user can drag the line, or move it by one row with More Room for Keyword List and More Room for Keywording in View > Panel Sizes.
chidori remembers the place, and a double-click or Share Right Panel Equally there makes the halves equal again.
Each half keeps room for its headings, its field and three rows, and a window that is too low for the place moves the line for the time being.
Nothing else moves it, also not what is in the halves, or a keyword more on the photos would move the list under the pointer (The Still Photos Rule).
So this line, unlike the one between the folders and the collections, never gives a half what the other doesn't need.
If the other two are closed, the list has all the room below their headings.
If the list is closed, its heading stands at the lower edge, and the others have the room.
The line is where it was once both are open again.
What the arrow keys choose in Keywording scrolls into view, because half of the smallest window doesn't show everything that the field offers.
Opening or closing one leaves the photos where they are.
chidori remembers which are open, and the keys work all the same.

## Keywording

Keywording has the field for adding keywords above those of the selection; a parent is shown as part of the name (`Italy > Rome`).
With several photos selected, one line above the keywords says how many photos they are of, and a row has a number only if not all of them have the keyword; VoiceOver says it for each.
A keyword that only unsupported files beside them have says "Only on other files" on a line below it instead.
If unsupported files are selected too, the numbers and boxes count only the photos and videos, and that line says how many other files can't get any; a message above the photos says after each change how many were left out.
Whatever a message or a question counts with unsupported files among it is called files.
If nothing else is selected, whatever would add a keyword is off: the field, the plus buttons, the recent keywords, the one for `⇧K` and the boxes that aren't checked.
The line "Files that chidori can't show can't get keywords." stands below the field and is their tooltip, and the message if a key is pressed.
That is only what the window knows: a key asks the catalog, so a file that can be shown by now gets the keyword.
What removes a keyword stays on.

## Suggestions and questions

Suggestions, questions about names that exist in several places or somewhere else than typed, and what is wrong with a text appear below the field in the panel, not in a menu or a sheet, and the keyboard stays in the field.
What is offered and asked lies on an area of its own, one neutral tone step apart from the panel, without a border or a shadow.
Each answer to a question has a shape one step further, so that it looks like something to click; it and a suggestion change their tone under the pointer.
Blue is only the row that `Return` acts on.
Only the keywords that the photos have are bold, never suggestions, answers or recent ones: a click there adds a keyword, and a button here removes one.
Texts and names begin at one left edge, and backgrounds reach a little beyond it.
The headings have their triangle above that edge and their name after it, as in the sidebar.
A long place breaks after a `>`, never before it.
Suggestions leave out what all of the selected photos have; if the name of such a keyword is typed in full, a line says that they have it already.
If the suggestion that the arrow keys chose isn't offered anymore, a line says why, and `Return` adds nothing.
For `⇧K`, everything is offered.
A path that would create a second keyword asks whether to move the one that exists instead: each answer names both places in full, and the one that moves says in a second line how many keywords and photos go with it.
At most eight keywords are offered; a line below says how many more there are and that the full path of one can be typed.
No answer is highlighted until the user goes to one.
"New:" with a plus stands before every keyword that Return would create.

## Finding a keyword

The filter, a rule of a smart collection and Move Keyword… find a keyword in the same way ([#1186](https://github.com/chidori-photo/chidori/issues/1186)): a search field with a magnifying glass, and below it an area like that of the suggestions, with at most eight keywords, each with those it is in, as plain text.
Blue and the sign for Return mark the one that `Return` takes, and a row changes its tone under the pointer.
One line below them, which never scrolls away, says how many more fit, or that no keyword has the text in its name, or that there are no keywords yet.
The filter doesn't offer what is chosen already; if nothing else fits, the line says that no other keyword does.
Until something is typed, the popovers have only the field, and the sheet of Move Keyword… keeps the room, so that its buttons don't move.

## Keywords of the selection

Beside each keyword of the selection, a minus button removes it, and a plus button gives it to all photos if only some have it.
Last comes the keyword chosen for `⇧K`, with a button to choose another; before one is chosen, only the Keywords menu offers it, and `⇧K` says how to choose one.

## Recent Keywords

Recent Keywords has the nine used last, each with its key.
Adding one with its key, by a click there or with `⇧K` changes no number, so the same key means the same keyword from photo to photo.
One that is typed or ticked becomes number 1, but only when other photos are selected.
One that all of the photos have already has a check mark before its key, without the box of the Keyword List, because a click here never takes a keyword away.
It keeps its color, because its text has to stay readable; VoiceOver says the same in words.
The mark always has its room, so that no name moves.
Before the first one was used, a line says when there will be some.

## Keyword List

The Keyword List has all keywords as a tree, sorted as in Finder, in rows as high as those of the folder tree.
The highlighted row has the darker blue that macOS uses in lists outside of a sidebar, unlike in the folder tree, because the small white number at its end is easier to read on it: with a contrast of 6:1 instead of 4 to 4.5:1 (measured on 2026-12-30).
At the end of each row, in one column, stands how many photos and videos in the whole library have the keyword or one inside it, each counted once, and it looks and follows changes as the numbers of the folder tree do.
A name has one line and makes room for the number, so that a new number never moves a row.
A name that is too long ends in an ellipsis.
Deep keywords are indented less, and names scroll sideways, by the same rule as [deep folders](sidebar.md#deep-folders).
The box goes along to the left until it is at the edge and stays there, and the name goes on behind it; the number, the field above the list and the heading don't move.
A box is never pushed out of view: from about the 18th level on, all rows begin at the same place.
The tooltip has the whole path and says "in the whole library", because the open folder can have fewer.
A keyword that no photo has shows 0, and one that isn't counted yet nothing.
Which keywords are open [stays as the user left it](sidebar.md#what-stays-open), and the first time all are closed.
Closing the list keeps its numbers until something changes, and opening it counts at once.
While the name is edited, the field has the room of the number.

## Checkboxes in the Keyword List

On the left I choose what I see, on the right I see and change what the selected photos have.
So before each name is a checkbox of macOS, always there, for the photos that the panel is about: checked if all have the keyword, with a dash if some have it, with a dot if none has it but some have a keyword inside it, and empty if none has either.
A click on it or right beside it gives the keyword to all of them, or takes it away if the box says that all have it, even if that is out of date.
The click is about the photos that were selected and the state that the box had when the mouse button went down: if either is different when it goes up, nothing changes and a message says so.
The box has the color of the text instead of macOS's blue (The Single Live Blue Rule), and a line around it, because macOS draws an empty one with a contrast of only 1.2:1.
One that is off has no line and is pale, so it doesn't look like an empty one, and its tooltip says why: nothing is selected, too much is, only files that can't get keywords, or it isn't known what the photos have.
Then neither a click nor `Return` changes anything.
When the user goes to another photo, the boxes keep their look until its keywords are read, for at most a tenth of a second, so that they don't flicker; a click changes nothing then either.
VoiceOver reads a checkbox with the keyword and those it is in, on how many photos it is, and "checked", "mixed" or "unchecked", or else that this isn't known.
The dot is the same whether the parent is open or closed, and while the list is narrowed.
The box of a keyword that is on photos itself stays checked or keeps its dash.
The tooltip and VoiceOver say in words what the dot means, and on how many photos if the counts of the keywords inside leave no doubt: a photo can have several of them.

## Clicks, renaming and deleting in the Keyword List

Nothing in a row filters with a click: that is in the filter bar, in the context menu and on `⌥Return`.
A click anywhere else on a row highlights the keyword, as the arrow keys do, and gives the keyboard to the field above the list.
It never changes a photo, also not the second click of a double-click: the list doesn't scroll, so no other row comes under the pointer.
A box that is off takes its click, and nothing happens.
Rename, in whichever menu, shows the keyword in this list, also if the panel, the section or a parent is closed or the list is narrowed.
It puts a field in place of its name.
If the keyword can't have the name typed there, the reason stands below the field and the text stays, also while something else has the keyboard.
Delete asks first: the question names the keyword with its place (`Italy > Rome`) and says how many keywords and photos it affects.

## Field above the Keyword List

The field above the list is a search field with a magnifying glass, as in other apps, and a button that empties it.
The one for adding keywords has neither, so that they don't look the same.
The hint in both, while they are empty, has the gray of the numbers in the folder tree, because macOS's own is too pale on glass.
While the text in it narrows the list, every keyword with the whole text in its name is shown with its parents, and nothing can be opened or closed.
The arrow keys, Return and what they are about work as in Keywording.

## All sections

In the end, in this order: Quick Develop (0.7), Keywording with the field for adding keywords and those of the selection, Recent Keywords with the nine used last ([#248](https://github.com/chidori-photo/chidori/issues/248)), Keyword List with all keywords as a tree and checkboxes for those of the selection ([#268](https://github.com/chidori-photo/chidori/issues/268)), and Metadata with the technical details, color label and rating (after the MVP).
It is the same next to the grid and next to Loupe view, and acts on the selection in both.
No histogram and no comments.
