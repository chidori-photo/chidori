# Grid and filmstrip

Part of [DESIGN.md](../../DESIGN.md#layout).

## Photos

- **Photos:** a dense grid of equal cells that touch (The One Cell Rule), later with subfolder tiles before media items, or one large photo in Loupe view.
  That lies between the toolbars, so nothing covers it at fit, and a line below it says why a photo can't be shown.

## The One Cell Rule

Each photo has one matte cell, as in Lightroom Classic, which holds all that chidori says about it: the name at the top left, the photo in the middle, the rating and the state at the bottom left, and the color label at the bottom right.
The cells touch, with a hairline of one point in the color of the window's background between them, and the photo has no other square.
A cell is darker than the window's background in light mode, 85 percent white, and lighter in dark mode, 22 percent white, so that a white or a black photo can be told from it.
Those of selected photos have other grays (The Active Photo Rule).
Nothing moves when something comes or goes in another corner. Only the state makes room for a rating at its left.
A click anywhere in the cell is a click on its photo.
The filmstrip has the same cells without names.

## New photos above

**New photos above:** when a refresh finds new photos before the ones in view, a small button lies over the upper edge of the grid, in its middle and below the messages and the filter bar: "12 new photos above".
A click goes to the start and leaves the selection as it is; `Home` goes there too and selects the first photo.
The button moves nothing, never takes the keyboard, and lets clicks beside it through.
The number is exact: it counts the photos above the view that chidori has found since the folder, sort order or filter was opened and that the user hasn't seen.
What was in view, or is below it once the user went up, counts no more, and neither does a photo that comes back, that chidori recognizes after a move, or that the filter hid when it was found.
So the button is gone at the start, and with another folder, sort order, filter or setting of Show Photos in Subfolders.
It stays there without a break while the number changes.
VoiceOver says only the first number.
It slides out from under what is above it in the same time as a message, and fades with Reduce Motion.
Videos count as photos, as in the filter bar.
The filmstrip and Loupe view have none.

## Filmstrip

**Filmstrip:** along the bottom, matte, mirroring the grid's selection.
At first its thumbnails are 72 points wide and high, about half as large as the grid's, and the strip has 32 points more than they do; a scroll bar that is always visible comes on top.
The user changes that by dragging the strip's upper edge, or with Taller Filmstrip and Shorter Filmstrip in View > Panel Sizes, in steps of 8 points; chidori remembers it.
It has no names at any size.
The one line below a photo or video has the rating as a star with the number or the symbol for rejected, the state in a word, such as Missing, and at the right the color label as a dot with its name.
The user can hide it, which chidori remembers.
In a low window it is shorter for the time being, so that a full row of photos of the default size stays in view, and it gives way when even its smallest thumbnails leave no room for that.

## The Still Photos Rule

Photos move only when the user moves them.
A message or the filter row that comes, goes or changes its height covers photos in the grid instead of pushing them away.
What it leaves behind stays empty until the user scrolls, also after a refresh or Loupe view.
Only if too few photos are left to stay in their place do they move, to the start or the end of the grid.
New photos that a refresh finds before the ones in view don't move them either, also at the start of a folder: a small button says that they are above.
Only Show Photos in Subfolders, when the user turns it on or off at the very start, stays there and shows the photos that come first, because the user asked for them.
As long as all photos fit into the grid, new ones appear in their place.
In random order, new photos follow at the end.
The one time that the photos are shuffled again without being asked is when indexing ends or is paused and more than half of them are new.
It holds for the Keyword List too, where the user ticks one keyword after the other: no row there moves because of what a click or another selection changes elsewhere, not even for a moment.
It is about the rows in view and not about the panel as a whole: the sections above the list grow and shrink with the keywords of the photos.

## The Update Rule

A photo that no longer fits the filter of the open folder, or the rules of the open smart collection, stays in its place until the user asks for others.
So nothing disappears under the pointer, and a wrong label can be corrected on the photo in view.
Until then it is a photo like the others: the keys, Select All, the filmstrip, Loupe view and all numbers count it.
Update Photos, a single round arrow, shows what fits now, and so does everything else that asks for photos anew: another filter, another sort order, a shuffle, Show Photos in Subfolders, and opening the folder or smart collection.
Indexing and checks don't.
They take away only what is gone, and bring only photos that are new in a filtered folder, as without a filter; in a smart collection they bring none.
Update Photos is gray while all photos fit and no others do.
Its tooltip says what it would change (“3 photos no longer fit, 12 new ones do”), and VoiceOver says that once, not again after each further label.
After a change, it says “Finding out which photos fit.” until chidori has looked, and “Couldn't find out which photos fit.” if that failed; VoiceOver reads these only on the button.
So it never says that all photos fit while nobody knows.
After an update, the selected photo is where it was on the screen, in the grid and in the filmstrip, and the others close up around it.
If it is gone itself, the photo that is selected instead takes its place, and doesn't come to the middle.
Only if too few photos are left before or after it does it move, as far as it has to.
If it wasn't in view, the photos are where they would be after a refresh, or the next one that is left takes the place of the one at the upper or left edge.
The photos have the keyboard if the button had it.

## The Active Photo Rule

The cells of selected photos have another gray, far enough from that of the others that one sees at a glance which photos a label or a rating goes to, whatever they show and also if they are rejected, missing or still loading.
In dark mode they are lighter, 36 percent white; in light mode they are darker, 67 percent white, because a white photo would melt into a lighter cell.
That is a contrast of at least 1.6:1 to the other cells.
The cell of the active photo goes a small step further, to 39 and 62 percent white.
Only the active photo has an outline, also if it is the only one that is selected.
It fills 4 points around the square that the photo fits into, so it covers nothing of the photo, and no cell changes its size.
It is blue where the keys go and gray elsewhere, darker than the system's blue in light mode and lighter in dark mode, so that it has a contrast of at least 3:1 to the active cell.
With another accent color in System Settings, the contrast can be lower, but the gray of the cell still tells the active photo.
So the active photo differs by shape and not only by color, in the filmstrip as in the grid.

While a context menu is open for a photo that isn't selected, that photo has a dashed line in the color of text, in the space around it.
The outline of the active photo is solid and twice as wide, so the two differ by shape, also when it is gray.

## The Badge Rule

A badge is a small symbol over a lower corner of a thumbnail, as in Lightroom Classic.
It says what can't be seen in the thumbnail: at the right what the photo has, and at the left that it is a video, which is another kind of thing.
A photo without any of that has no badge.
There is one for keywords ([#757](https://github.com/chidori-photo/chidori/issues/757)), one for videos ([#1194](https://github.com/chidori-photo/chidori/issues/1194)) and one for a missing photo; cropping and the automatic fixes get theirs later.
Rating, color label, name and state stay above and below the photo, where they are read as text.
Missing is the only state that has a badge as well ([#793](https://github.com/chidori-photo/chidori/issues/793)): the thumbnail alone would look as if the photo were there, and in the smallest cells the word below can be cut off after a rating and a label.
Those at the right stand in one row in a fixed order, from the corner to the left: keywords, missing.
One that isn't there leaves no gap.
Each is white on a dark, matte shape of its own with round ends, so that one without a text is a disk. Its contrast is at least 4.5:1 over any photo, as text needs; it is opaque with Increase Contrast.
They are in the grid and the filmstrip, never on the large photo in Loupe view, and never change the size of a cell.
One exception to the corner: where a photo is too narrow or too low for its badges and their margins, as a panorama in the filmstrip, all of them, that of a video too, are one row in the middle of that side and reach as far beyond the photo on both sides, but never out of the thumbnail's square.
Its tooltip says in words what it stands for, and VoiceOver says that with the photo, never the badge on its own.
A click on the badge for keywords goes to them; a click on any other does what a click on the photo does.
The badge of a video is a pill, as high as the others, with a filled play triangle and the length, such as 0:42, 12:05 or 1:02:33: 11 points in the grid and 10 in the filmstrip, with digits of equal width.
It is there also while there is no thumbnail and when the video is missing.
Without a known length it is a disk with only the triangle, which stays in its place when the length comes.
So it is where its own length has no room beside one badge at the right, with margins of 4 points.
That room is kept free whether the video has such a badge or not, so a keyword changes nothing.
Only with both, keywords and missing, does a length give way that would have room beside one.
The length is never cut off.
Its tooltip says it in words at every size, such as “Video, 42 seconds”.
The badge of a missing photo is the filled triangle, only while the photo has its thumbnail; without one, the triangle in its place says it.
Its tooltip is that of the photo, which says that the file is missing (The Thumbnail Tooltip Rule), and VoiceOver says “Missing”.
The badge for keywords is the filled tag.
A click on it selects the photo, as any click on it does, and shows Keywording in the right panel, while the keyboard stays with the photos; `⌘K` does the same and goes to the field.
The panel comes only once no second click can follow, because it makes the grid narrower: a double-click would otherwise open another photo.
Whatever else the user does until then counts instead, and the panel stays hidden.
The tooltip names the keywords.

## The Rating Rule

The rating is at the left below a photo, in the color of text: in the grid as many stars as it has, in the filmstrip, where five have no room, a star with the number.
A rejected photo has `xmark.square.fill` there, with the word "Rejected" if there is room.
It is also dimmed with 65 percent of the color of the cell, so that it recedes into it in light and dark, but its outline, the words and the symbols that stand in for a photo stay as strong as others.
It keeps its place until the user filters.
Loupe view shows the rating in the menu of its toolbar and never dims the large photo, because there the user judges it.

## The Full Line Rule

Where the line below a photo in the grid has no room for everything, this gives way, in this order, until it fits: several stars become a star with their number, and “Rejected” its symbol alone; the spaces between the parts get narrower, also the one between the state and the label; the name of the label gets shorter with an ellipsis, down to its first letter; and only then is the state cut off.
“Missing” is whole at every size with every rating and label.
The filmstrip's line gives way in the same order; at its smallest size, “Missing” is cut off beside both stars and a label.
Every other state is whole wherever the first three steps leave enough room ([#799](https://github.com/chidori-photo/chidori/issues/799)).
A photo or video that couldn't be loaded says why in a word or two ([#1087](https://github.com/chidori-photo/chidori/issues/1087)): Damaged, Too slow, Too large, Unreadable, NAS away, No memory, Unsupported, or No FFmpeg for a video.
“Unavailable” is only there if nobody knows why, as when the details couldn't be read.
None of these words is wider than “Unsupported”, which just fits beside the first letter of a color label in the smallest grid; “FFmpeg missing” doesn't.
The line never says that a photo is loading, so it is the same before and after (The Calm Loading Rule).

## The Missing Photo Rule

A missing photo or video keeps the thumbnail that the cache on the Mac has of it, so that the user can tell which one is gone.
It is as pale as a rejected one, and paleness alone never tells the two apart: a missing one has the badge with the triangle and the word "Missing" below it, a rejected one the symbol for rejected in the line below.
One that is both has all of that and is no paler.
While the cache is looked at, it has the plain area of any photo that loads, with that badge.
Without a cached thumbnail, a missing photo has the triangle in its place, and nothing is read from the NAS for it.
Loupe view never dims it and says below it that the file is missing.

## The Calm Loading Rule

Until a photo in the grid or the filmstrip is there, it has a plain gray area in its shape as it is seen, one step from the gray of its cell, and with its badges where they will be ([#1086](https://github.com/chidori-photo/chidori/issues/1086)).
If nobody knows the shape yet, the area is the square that any photo fits into, and without the details there is no name either.
Nothing says “Loading”.
Only after a second of waiting does a small symbol appear in the middle, that of a photo or a video, for all that have waited long enough together; where a badge is in the way, it is above that.
A photo that the user waited for fades in within 100 ms.
It is there at once while the user scrolls, after a refresh, when it was loaded already, and with Reduce Motion.

## The Thumbnail Tooltip Rule

The tooltip of a thumbnail has the full name where it can't be read above the photo: in the filmstrip always, in the grid if it is cut off.
If the photo can't be shown, the name is there in any case, and on the next line the reason in the words of Loupe view, with what helps if something does.
The same goes for a photo that has been loading for more than a second: “The photo is still loading.”
Where the same file could load the next time, it names [Try Again](menus.md#photos) in the context menu, which the mouse is on already.
Without any of that, there is no tooltip.
The badges for keywords and for videos keep theirs, and so does a color label, over its own text, if it has a name of the user's own or is cut off.
VoiceOver has the reason as the help of the photo.
Nothing is read or measured for a tooltip before the mouse rests on the photo.

## The Fixed Cell Rule

Every thumbnail cell of the grid, and every one of the filmstrip, keeps one fixed footprint and caption position regardless of filename length, label, rating or load state.
When a photo arrives, its badges, its name and the line below it stay as they are.
A cell of the grid is 20 points wider than its thumbnails and 44 higher, and one of the filmstrip 20 wider and 24 higher.
Only the width of the grid and the chosen size change the grid's, for all cells at once: as many columns as have room at that size, which then grow to fill the row, at most to 320 points.
A size at which they would grow beyond that gets one more column.
All sizes are whole points.
In the filmstrip, only its height changes the size.

## The Filmstrip Size Rule

The filmstrip's thumbnails have between 72 and 144 points.
Below 72, “Missing” would soon no longer fit beside the whole name of each color label: at 72 it just does, and at 68 it doesn't.
144 is twice that and less than the 160 that the grid's have at first: larger ones would compete with the grid.
In a window of 1440 by 848 points, the grid still shows two whole rows then and nearly all of the photos in a third.
The thumbnails also have enough pixels for it on a Retina display.
The edge is the hairline with 3 points above it and 4 below, where neither a control of the grid's toolbar nor a photo is.
Dragging it keeps the active photo in view, or the one in the middle if the user has scrolled away from it.

## The One Column Rule

Each step of the slider, the keys and the menu is one column fewer or one more, so none is without effect.
The slider has a stop for each number of columns that keeps the thumbnails between 96 and 320 points, and stands at the size that is drawn.
Resizing the window doesn't change the chosen size: back at the former width, the thumbnails are as large as before.
