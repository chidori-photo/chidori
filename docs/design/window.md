# Window and toolbars

Part of [DESIGN.md](../../DESIGN.md#layout).

## Window

- **While chidori opens,** the window has only a spinner in its middle.
  If that takes longer than a second, one line fades in below it, and nothing moves: "Updating your catalog…" for a catalog of an older version, or else "Opening your library…".
  It stays until the library is there.

The smallest window has 960 by 500 points below its toolbar, whichever panels are shown.
One that was narrower when it closed opens 960 points wide, inside the screen.

## Width of both sides

The sidebar and the right panel are as wide as the user drags their edge ([#755](https://github.com/chidori-photo/chidori/issues/755)): the sidebar from 210 to 500 points, and the panel from 240 to 500.
At first the sidebar has 260 and the panel 240, and a double-click on an edge goes back to that.
chidori remembers both, also in a new window.
View > Panel Sizes has the same for each side: Wider and Narrower in steps of 20 points, and the normal width.
The photos and their toolbar keep at least 419 points.
In a window without room for all three, the sides are narrower for the time being, and what the user chose comes back with the room.
First the side gives way that he didn't change last, and then the other, so that an edge follows the pointer in a small window too.
Neither gets wider than the other side at its smallest leaves room for, also while that one is hidden, because the buttons in the window's toolbar need it.

## The window's toolbar

- **Window toolbar:** the open folder's name as title, and as subtitle one short line about it ([#282](https://github.com/chidori-photo/chidori/issues/282)): how many photos it shows (“240 photos”, with a filter “12 of 240 photos”), before that its state unless it is indexed (“Partly indexed · 240 photos”), and after it “With subfolders” if theirs are among them.
  The number and its word are the same as in the filter bar.
  It counts all that can be selected, also videos, missing ones and unsupported files, unlike in the folder tree.
  Only two things take the place of this line: that the volume is away, and an index job that the user started or paused, with how many folders are done. While the volume is away, its button is Connect, here, in the message and in the Library menu. For a drive of this Mac, which macOS can't connect, it is Check Volume Again (decision [0035](../decisions/0035-connecting-the-volume.md)).
  Checks, reading photos, backups and index jobs that chidori starts by itself are only in the details.
  macOS draws title and subtitle and shortens them if they are too long; the tooltip then has the whole text.
  Both have the color of all text, unlike in other apps, where the subtitle is gray.
- **Photos scroll beneath it** ([#922](https://github.com/chidori-photo/chidori/issues/922)), up to the window's edge, but not beneath the sidebar or the right panel.
  macOS's own strong scroll edge effect blurs and dims them there, as beneath the grid's toolbar, so that title and subtitle have a contrast of at least 4.5:1 over white, black and colorful photos.
  A folder opens with its first row below the toolbar, and whatever goes to a photo shows it below the toolbar and the messages.
  When the user hides the toolbar or shows it again, the photos move along with its lower edge.
- **Right side of the window toolbar,** from left to right: the index button, the button for the filter bar, the switch between the grid and Loupe view, the details, and the button for the right panel, each on a piece of glass of its own.
  They stand at the right edge, so when the index button comes, goes or gets another title, nothing else moves.
  A check, whoever started it, changes only the symbol of the details.
  Search joins the toolbar in 0.4.
  - **The index button** is there only while there is something to index, pause, resume or reconnect.
    Index Folder is suggested while something in the selected folders is left to index, then Choose Folders… while other folders are.
    The root folder can't be chosen, so it isn't one of them.
    If only that one is left, the message after a job offers Index Remaining….
    After that there is no button.
  - **The filter button** (`line.3.horizontal.decrease.circle`) shows and hides the filter bar, as `\` does ([#1072](https://github.com/chidori-photo/chidori/issues/1072)).
    It is filled while a filter is on, whether the bar is shown or not, and never because the bar is there.
    It says what a click does, Show Filter Bar or Hide Filter Bar, and is gray in a smart collection.
  - **The switch** is macOS's own for toolbars, with `square.grid.2x2` for Grid and `squares.below.rectangle` for Loupe, as Finder has them for icons and its gallery.
    It does the same as `G` and `E`, which its tooltips name, and is gray while there is no photo to show large.
    It is just wide enough that it and what is right of it fill the toolbar above the narrowest right panel, so the panel's edge runs between two buttons and not through one.
    These keep their place at the window's edge while the panel gets wider or narrower, comes or goes.
    The gap before the switch is wider than the others, because macOS leaves this much space at the panel's edge, and it is the same without the panel.
    So no button at all moves when a panel of the normal width comes or goes, and with a wider one only those above the photos do.
    What joins the toolbar next goes to the left of the filter button.
  - **The details** have the problems, the whole status, folder counts and paths.
    Right below the status are the index actions that the index button doesn't have ([#1382](https://github.com/nledford/chidori/issues/1382)): in one row the other ways to start indexing and Check for Changes, and in one below it Abandon Indexing… and Stop Checking or Stop Reading Photos while that goes on.
    What can't be done at the moment is gray there, and while indexing runs, only the button that stops a check is there.
    Resume Indexing is the one button that is there and in the toolbar, before Abandon Indexing… ([#1453](https://github.com/nledford/chidori/issues/1453)).
    For the same reason, every message that names it or the paused job has it too, while the volume is there.
    The button that stops a check comes last, so it moves no other when it comes or goes.
    An action that asks first, and Choose Folders…, close the details, so that only the question is open.
    Their button has macOS's badge with the number of problems while there are any, at most 999+, and the tooltip and VoiceOver say them in words (The Details First Rule).
    The badge lies over the corner of the button, so nothing in the toolbar moves.
    A toolbar that the user has hidden comes back when the Library menu opens the details, because they hang on this button.
    Of all that shows indexing or checking for changes, only the symbol of the details, a list, moves: a spinner takes its place, and the triangle stays beside it.
    It turns for index jobs, checks for changes and backups, whoever started them, and for photos that the user has read with Read Them Now.
    It doesn't turn while chidori reads photos by itself, which can take a day or more: a spinner that turns all day says nothing ([#1454](https://github.com/nledford/chidori/issues/1454)).
    The details still say that it reads them.
    With Reduce Motion, the list stays.
  - **The button at the right end** shows and hides the right panel (`sidebar.trailing`), as macOS's own at the other end does for the sidebar.
    It has the same place and symbol whether the panel is shown or not.
    Its name and tooltip say what a click does, Show Right Panel or Hide Right Panel, the tooltip with F8, and VoiceOver also says whether the panel is shown.

## Filter bar

**Filter bar:** hidden until the user shows it with its button in the window's toolbar, `\` or the View menu, one matte row of 32 points below the messages, over the photos as they are.
It is the same in the grid and in Loupe view.
From left to right: the color labels, the rating, the keywords, how many photos are left of all, Update Photos (The Update Rule), and Clear Filter.
The labels are one menu, in which several can be chosen, also "No label" ([#1167](https://github.com/chidori-photo/chidori/issues/1167)).
Its title is "Any label" without a choice, the dot and name of the only one, or the dots of several with their number, "2 labels"; "No label" has a symbol in place of a dot.
It has a frame while one is chosen, and keeps its width whatever is chosen; only a new name in Settings changes that, up to a limit.
A long name is cut off, and the tooltip has the whole names of all that are chosen.
In a narrow window there is less room for a name, and several labels are only their dots.
macOS closes the menu after each choice.
View > Filter by Color Label has the same labels, with check marks, and leaves a hidden bar hidden; Any label, which takes only the labels out of the filter, is only in the bar.
The rating is a menu with one choice at a time: so many stars or more, no rating, rejected, or not rejected.
It has a frame while one is chosen, keeps its width, and shows only a star with the number or a symbol in a narrow window, where the outline of rejected stands for "not rejected".
View > Filter by Rating has the same choices.
Keywords are [found by typing](right-panel.md#finding-a-keyword) in a popover, and the next one can be typed at once.
Each chosen one is a button that removes it; where they have no room, their number opens the popover, which lists them.
**An active filter is always visible:** with the bar hidden, a row of the same height says in words what is filtered, with the number of photos, Update Photos and Clear Filter in the same place.
If folders of the view aren't completely indexed, a message says that photos may be missing.
If no photo fits, the photos' place says so and has the same button.

## Grid toolbar

**Grid toolbar:** a bar over the lower edge of the grid with the switch Show Photos in Subfolders, sort order, the active photo's rating and color label, and thumbnail size.
It is 44 points high and as wide as the photos, from the sidebar to the right panel, and stands above the filmstrip, in Loupe view too.
Photos scroll beneath it, and macOS's own strong scroll edge effect blurs and dims them there, so that every text and symbol has a contrast of at least 4.5:1 over white, black and colorful photos ([#677](https://github.com/chidori-photo/chidori/issues/677)).
No click on it reaches a photo.
In random order, a menu named after the shuffle strategy in use and the button Reshuffle follow right after the sort order.
The menu has the five strategies, each with its explanation from the shuffle settings as tooltip, which says what one sees and names what is balanced, such as a folder or a year, then Balance by with what counts as a group, and Shuffle Settings….
Balance by is gray for Uniform and Hierarchical, which leave no choice, and its tooltip says why.
While Show Photos in Subfolders is off, a line in the menu says that balancing folders turns it on, because a tooltip comes too late for a quick click.
It isn't there with Uniform, which has nothing to balance; the tooltips of the strategies that would turn it on say so too.
Every choice in the menu shuffles at once, also while the photos are sorted, and starts from the choice before, even if its order isn't there yet.
A strategy starts with the options that were chosen last.
They take their room from the empty middle.
The sort menu there has only the five sort orders; the View menu has everything.
The switch is at the left end, where nothing before it can change its place.
While it is on, its symbol is filled and has a frame, as the labels and the rating in the filter bar have while one is chosen; it is never blue, because it is neither a selection nor the suggested action.
All of it stays in place without a selection.
The rating, the label and the thumbnail size follow from the width of the grid alone, so no sort order moves them.
The slider for the thumbnail size is gray, because it is neither a selection nor the suggested action (The Single Live Blue Rule).

## What the grid toolbar shows with less room

**The rating** is a menu before the label, as in the line below a photo ([#1072](https://github.com/chidori-photo/chidori/issues/1072)): its title has the stars, “Rejected” after its symbol, or “No rating”, and its items are those of the Photo menu.
With less room, in a narrower window or beside the right panel, the stars become one with their number first, “No rating” the outline of a star and “Rejected” its symbol; then the word Sort: goes, because the symbol says it too, and then the name of the strategy, which leaves its symbol.
In a narrow place, as in the smallest window with the right panel, Random goes too, because the symbol for the shuffle is beside it.
In the narrowest place, 419 points between the sides, the color label is Red instead of Red label, while No label stays, another sort order has only its name without the symbol, and of a selection only the number is left: “12 of 240 selected” becomes “12 selected” and then “✓ 12”.
The check mark says what the number counts, which could also be a rating.
VoiceOver still says all of it.
The tooltips say what went: Sort: with the order, Shuffle: with the strategy and what it balances (“Weighted by folder”), that the color is a label, and what the number counts.
The frame that shows the keyboard focus has room around the symbol of Reshuffle, as around the titles of the menus.
While the photos of one folder are read in a sort order, without those in subfolders, none of the controls for the order can be used.
During a shuffle, or a sort with subfolders, all of them can, and the newest choice counts.

## What the grid toolbar says about the selection

With several photos selected, it says right before the rating how many of all in view, in tabular numerals.
Only the empty middle is before the number, so nothing moves when it comes, changes or goes.
A rating or label chosen there goes to all that were selected when the menu opened.
When photos of subfolders are shown, it also says where the active one is: at the left of the middle, with a symbol if the window is wide enough, whatever is selected.

## What the grid toolbar says in Loupe view

At the left of the middle, it says which photo is shown and its name: “3 of 240 beach.jpg” ([#1381](https://github.com/chidori-photo/chidori/issues/1381)).
It counts what the folder shows, as the window's subtitle does, so with a filter only the photos that are left.
Both numbers are tabular and have the room that the last photo needs, and the subfolder begins halfway between the position and what comes next, so nothing moves on the way to the next photo.
While the details of a photo are loading, its name is missing and the position is there already.
With several photos selected, their number is there too, because a rating, label or keyword goes to all of them, and most can be out of sight.
Where room is scarce, the name is cut off first and then goes, then the position goes, and the number of selected photos stays.
If a single photo is selected and there is no room for the position, as with a long sort order or many thousands of photos in the narrowest place, as much of the name as fits is there instead.
The tooltip of either has both.
The zoom takes the place of the thumbnail size.
With less room, “Zoom to 100%” becomes “100%”, always with its magnifier, because the number alone would look like the present zoom.
For a video, the button that opens the external player is there.

## The Closed Window Rule

chidori works on when its window is closed.
What is new by then waits: it is in the window when that is back, and VoiceOver says it then, not before.
Menu items that need the window are gray meanwhile, except Index Details, which opens the window first: nothing else says what is wrong with the library.
There is nothing in the menu bar's status area, and the Dock icon has no badge, only the bar of an index job.

## The Dock Bar Rule

While an index job runs, the app's icon has one thin bar at the bottom, with or without the window, and nothing else ever changes the icon.
The bar is black with a white edge and fills up with white, so that it stands out on every icon and Dock, also at the smallest size.
It has no color, because it is a state.
A paused job has the pause sign on a black disc above it.
The bar never moves back, and it jumps from one percent to the next without motion.
The icon never bounces.

## The One Symbol Rule

Symbols are Apple's SF Symbols.
Each has one meaning in the whole app and each meaning one symbol, in toolbars, menus and messages alike.
The filled variant says that something is on or active, as in the filter, and the outline that it is off.
A symbol without text beside it has a tooltip.
If SF Symbols lacks one, a custom symbol in its format takes the place, not a second set of icons: macOS draws menu arrows, check marks and the sidebar's button itself, so there would be two styles.
That is why Lucide was rejected on 2026-12-24.
Some symbols from before this rule don't follow it yet: Add and Remove each have two symbols.
