# Statistics

Part of [DESIGN.md](../../DESIGN.md#layout).

Window > Statistics opens a window of its own, at least 760 points wide, with plain macOS controls.
It calculates when it opens, only reads the catalog, and stops when it closes ([#1169](https://github.com/nledford/chidori/issues/1169)).

## Totals and charts

- The top shows photos, videos, size, folders and how many photos have a label, rating or keyword.
  They count as the sidebar counts: missing and unsupported files don't count, and copies are separate photos.
- Keyword and folder Pareto charts show the largest categories first, bars of their shares, a line of the cumulative share and a dashed line at 80 %.
  Bars are a muted neutral tone.
  Labels and lines use the color of text.
  There is no live blue.
- Keyword counts include each keyword nested inside another, as in the Keyword List, so one photo can count for several keywords.
  Shares are of all keyword counts, not of unique photos.
- Folder counts are the photos directly in each folder that count, so together they are the library's photos and videos.
- At most 12 bars are shown.
  The rest stays in the shares and the cumulative line, and the subtitle says "Top 12 of N".
- Clicking a folder bar opens that folder in the library's window.
- Clicking a keyword bar brings the Keyword List up and highlights that keyword.
  Until clicking a keyword shows its photos wherever they are ([#1000](https://github.com/nledford/chidori/issues/1000)), that is how a keyword opens.
- If a folder or keyword is gone, the window says so and the library's window stays where it is.

## File sizes

- File sizes are a histogram with equal width on a logarithmic scale (powers of 4), with at most 12 bars.
- Above it stand the mean, median and population standard deviation.
- Empty files are in those numbers but have no bar, because a log scale has no place for zero.

## States

- While opening, the window says so; without a library it says to open one.
- While calculating it shows a small spinner and "Calculating statistics…".
- A failed read says so and offers Try Again.
