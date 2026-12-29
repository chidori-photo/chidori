# Event log

Part of [DESIGN.md](../../DESIGN.md#layout).

Library > Event Log, Show Event Log in the details of the library, and macOS's own item in the Window menu open a window of its own, at least 960 points wide, with plain macOS controls.
It says what chidori did and what the user changed, the newest first ([decision 0030](../decisions/0030-event-log.md)).

## Finding an entry

One row above the table has everything, and all of it applies together: a search field, the categories, the level, the time, how many entries were found, and Reset.
Only the two dates of “Date Range” and a chosen folder come and go, and the number and Reset at the right end stay in their place.
Reset is there only while something is filtered.
⌘F goes to the search field.
The search finds any part of a row: the time, the category, the word for a warning or an error, and the text.
While it still looks through older entries, “…” follows the number.

## The table

Every entry is one line: time, category, and the text, which ends with “…” where it has no room.
A warning has the triangle that problems have elsewhere, and an error a cross in an octagon, both in the color of the text.
Below the table there is always room for all of the selected entry, so selecting one moves nothing.
A new entry comes at the top.
What the user reads stays where it is once he has scrolled or selected an entry.
If nothing is found, the place of the entries says “No entries found.” and has Reset.

## What an entry says

One plain sentence in the past, with the number, the whole path of the folder and the name that the user gave a label: “Red label for 240 photos in Library/Harbor.”
Videos are called photos, as in menus.
Going through photos one by one is one entry: “Rated 214 photos within 12 min in Library/Harbor.”
What only a newer version knows is shown as it is in the file.
