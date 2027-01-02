# Event log

Part of [DESIGN.md](../../DESIGN.md#layout).

Library > Event Log, Show Event Log in the details of the library, and macOS's own item in the Window menu open a window of its own, at least 960 points wide, with plain macOS controls.
It says what chidori did and what the user changed, the newest first ([decision 0030](../decisions/0030-event-log.md)).

## Finding an entry

One row above the table has everything, and all of it applies together: a search field, the categories, the level, the time, how many entries were found, and Reset.
The three menus have the same arrows and distances, and each is as wide as its longest title, so a choice moves nothing.
Only the two dates of “Dates” and a chosen folder come and go, and the number and Reset at the right end stay in their place.
Beside the dates, a narrow window has less room: there, the menus are only as wide as their titles.
The number says of how many while something is filtered, as in the filter bar: “4 of 340 entries”, and where there is less room “4 of 340”.
Reset is there only while something is filtered.
⌘F goes to the search field.
The search finds any part of an entry: the date, the time, the category, the word for a warning or an error, the text, and the whole path of the folder.
While it still looks through older entries, “…” follows the number.

## The table

Every entry is one line: time, category, the text, which ends with “…” where it has no room, and the name of the folder, whose tooltip has the whole path.
Each day has a heading: “Today”, “Yesterday”, then “Monday, December 28”, with the year if it is another one.
The heading of the day in view stays at the top while the user scrolls, as in other Mac apps.
At midnight, “Today” becomes “Yesterday” by itself.
A heading can't be selected, and copied entries have their date and the whole path instead.
A warning has the triangle that problems have elsewhere, and an error a cross in an octagon, both in the color of the text.
A new entry comes at the top.
What the user reads stays where it is once he has scrolled or selected an entry.
If nothing is found, the place of the entries says “No entries found.” and has Reset.

## Below the table

The area there has only what the row of the selected entry lacks: the whole path of the folder with Go to Folder, when it began and ended, and the text if it is cut off in the row.
For a warning or an error it also says what to do, but only if there is something.
Without a selection it says how to read more.
It is always there and equally high, so selecting an entry moves nothing.

## Going to the folder

A double-click, Return, Go to Folder in the context menu and the button below the table open the folder of an entry in the library's window.
That comes to the front, or opens if it was closed.
A folder that is open already stays as it is, with its selection.
If the folder is gone or has another name by now, the window of the log says so below the table, and the library's window stays where it is.
For an entry without a folder nothing happens, and the menu item is gray and not left out, because it is what a double-click does.

## What an entry says

One plain sentence in the past, with the number and the name that the user gave a label: “Red label for 240 photos.”
Videos are called photos, as in menus.
Going through photos one by one is one entry: “Rated 214 photos within 12 min.”
What chidori does itself has one entry from its start, which says “Still running.” until it ends.
An index job says how many folders and photos it indexed and how long it took: “Indexed 12 folders with 3,400 photos in 4 min, 12 sec.” A job that was paused says how far it came and “Stopped.”, a failed one why.
Each backup has an entry for each place: “Backed up to the NAS: 1.2 GB in 5 min, 18 sec”, with the parts, or why it failed. While the same failure repeats, the entry counts it: “3 times, last on …”.
What only a newer version knows is shown as it is in the file.
