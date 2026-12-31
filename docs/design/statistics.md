# Statistics

Part of [DESIGN.md](../../DESIGN.md#layout).

Library > Statistics, and macOS's own item in the Window menu, open a window of its own, at least 760 by 520 points, with plain macOS controls.
It calculates when it opens, only reads the catalog, and stops when it closes ([#1169](https://github.com/nledford/chidori/issues/1169)).

From top to bottom it has totals, keywords, folders and file sizes.
The charts of keywords and folders have one sentence above them that says what they show.
It has the weight of a heading, so that it stands out from the lines around it, and the headings of the sections are a size larger.
Bars, lines and areas are tones of the color of text, never the live blue, and labels have the color of text.
Numbers count as in the sidebar: missing and unsupported files don't count, and copies are separate photos.
Where a chart says photos, videos count too, except for the file sizes, which have them apart.

## Totals

- Photos, videos, size, folders, and how many photos have a label, rating or keyword, how many have a keyword, and how many have none.
- Numbers of photos and videos have their share of all photos and videos beside them.

## Keywords

- A Pareto chart: one row for each keyword, the largest first, with the name at the left, its bar, and the number and share at the end of the bar.
- The largest bar takes all the room there is, and the others are in proportion to it.
- The cumulative share has a place and an axis of its own beside the bars, from 0% to 100%, with a dot for each row and a dashed line at 80%.
  It isn't drawn over the bars: its axis would be wrong for them, and the line would go through their numbers.
- The sentence is "45 of 104 keywords cover 80% of all uses of keywords."
  Both numbers leave out keywords that no photo has.
- **A photo counts for each keyword it has itself,** not for the ones around it, and one line says so.
  In the Keyword List a photo of Rome counts for Italy too, but here it would be in two bars at once, and a cumulative share would mean nothing.
- A photo with several keywords counts once for each, so shares are of all these counts and not of all photos.
- At most 12 keywords have a bar.
  The last row says how many others there are and what they have together, without a bar, which would make all others short.
  The line goes on to 100% there.

## Folders

- Folder counts are the photos directly in each folder, so together they are the photos and videos of the library.
- With tens of thousands of folders, the share of even the largest is far below 1%.
  So there is no Pareto chart of the first few, but a curve over all folders with photos: how much of the photos the largest folders hold together.
- Across are the folders in percent, from the largest to the smallest, and up is the cumulative share of photos.
  A dashed line is at 80%, and a dot with the number of folders is where the curve reaches it.
- The sentence is "The largest 12,856 folders (27%) hold 80% of the photos."
- The curve has a few hundred points, more of them where it is steep.
- Under the pointer, the curve has a line and a dot at its nearest point, and beside them stand how many folders that is and how much of the photos they hold.
- Below it are the 12 largest folders as bars in proportion to the largest one, with the number.
  They have no share, because all of them have a few tenths of a percent.

## Rows

- A bar is called by the last part of its path.
- A folder has the one above it in small text below its name.
  If two are called the same there too, it has as much of the path before it as tells them apart, such as "Italy/2024" and "Spain/2024".
- Two keywords with the same name have as much of what is around them as tells them apart, such as "Italy > Rome" and "Songs > Rome".
- A long name of a folder takes two lines, and what doesn't fit is left out in the middle.
- The tooltip has the full path or keyword, the number and the share.
- The whole row is a button: under the pointer it is pale gray, and the pointer is a hand.
- Clicking a folder opens it in the library's window.
- Clicking a keyword brings the Keyword List up and highlights that keyword.
  Until clicking a keyword shows its photos wherever they are ([#1000](https://github.com/nledford/chidori/issues/1000)), that is how a keyword opens.
- If a folder or keyword is gone, the window says so and the library's window stays where it is.

## File sizes

- Photos and videos have a section each, because a few thousand videos would hide what the photos are like.
- Above each histogram stand the median and the sizes that 90% and 99% of the files are up to.
  There is no mean and no standard deviation: a few huge files change them so much that they say nothing about the others.
- The histogram has a logarithmic scale with round limits: 10, 30, 100 kB and so on.
- It has at most 12 bars.
  Where there would be more, the end with fewer files goes into the bar beside it, and the line above says so.
  So one odd file doesn't make all other bars narrow.
- The labels of the axis are at the edges between the bars.
- A dashed line marks the median.
- Under the pointer, a bar stands out in a stronger tone, and beside it are its range, its number and its share.
  The whole height above the bar counts, because the bar of a few files is hard to hit.
- Empty files are in the numbers but have no bar, because a logarithmic scale has no place for zero.

## States

- While opening, the window says so; without a library it says to open one.
- At the top it says of when the numbers are, such as "As of 4:59 PM", with Update. The old numbers stay until the new ones are there, also if that fails, and then it says so.
- While calculating for the first time it shows a small spinner and "Calculating statistics…".
- A failed read says so and offers Try Again.
