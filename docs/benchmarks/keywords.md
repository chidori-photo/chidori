# Keywords

Measured on 2026-12-25, while no other build ran, for [decision 0021](../decisions/0021-keywords-in-the-catalog.md) with `just bench-keywords`: release build, the production catalog and `PhotoKeywords`, `synchronous = FULL`. The made-up catalog has 1,000,000 photos in 1,000 folders, 2,000 keywords and about 1,670,000 links, in a temporary folder on the Mac's SSD. It had just been written, so most of it was in memory. Five runs each.

| 10,000 selected photos | Median | Longest |
|---|---:|---:|
| Add a new keyword, one folder | 145 ms | 154 ms |
| … all over the library | 160 ms | 166 ms |
| Remove it, one folder | 118 ms | 119 ms |
| … all over the library | 131 ms | 135 ms |
| Undo adding a keyword, one folder | 74 ms | 75 ms |
| … all over the library | 74 ms | 76 ms |
| Undo removing a keyword, one folder | 99 ms | 101 ms |
| … all over the library | 102 ms | 104 ms |
| Undo a color label, one folder | 270 ms | 279 ms |
| … all over the library | 298 ms | 305 ms |
| Count the keywords of the selection, one folder | 26 ms | 28 ms |
| … all over the library | 26 ms | 28 ms |

Counting took 11 ms on 2026-12-23, before it also found out which files can't get keywords ([#512](https://github.com/chidori-photo/chidori/issues/512)). This catalog has no such files. With some, their keywords are counted once more.

Since then, an undo reads all its photos with one query instead of one or two for each ([#486](https://github.com/chidori-photo/chidori/issues/486)). Both versions were measured on 2026-12-25 one after the other, twice, while other builds may have run, so compare them only with each other. The photos are from all over the library. Lower and higher median:

| Undo | 10,000 before | 10,000 now | 100,000 before | 100,000 now |
|---|---:|---:|---:|---:|
| Adding a keyword | 82 to 104 ms | 63 to 68 ms | 334 to 347 ms | 185 to 187 ms |
| Removing a keyword | 113 ms | 91 to 96 ms | 525 to 537 ms | 388 to 391 ms |
| A color label | 341 to 361 ms | 309 to 322 ms | 624 to 642 ms | 452 to 456 ms |

| The keyword with 1,000 nested ones and 333,333 photos, about 830,000 links | Median | Longest |
|---|---:|---:|
| Count what deleting it affects | 169 ms | 170 ms |
| Rename it | 0.2 ms | 0.3 ms |
| Delete it with all that is nested | 1.9 s | 1.9 s |
| Undo that | 1.9 s | 1.9 s |

Since [#487](https://github.com/chidori-photo/chidori/issues/487), each move and each new name reads the places of all keywords, so that `KeywordTree` can decide. Before, SQL looked only at those concerned. Both versions were measured on 2026-12-25 in small catalogs with 10,000 photos, twice each, while other builds may have run. Moving gives the keyword to one photo that has it already. Highest median:

| A keyword with 1,000 or more nested ones | 2,000 keywords before | 2,000 now | 10,000 before | 10,000 now |
|---|---:|---:|---:|---:|
| Rename it | 0.1 ms | 0.2 ms | 0.1 ms | 0.7 ms |
| Move it | 0.6 ms | 0.5 ms | 0.7 ms | 1.4 ms |
| Undo that | 0.7 ms | 0.5 ms | 1.2 ms | 1.8 ms |

| Other | Median |
|---|---:|
| Load all 2,000 keywords | 6 ms |
| Suggest keywords for one letter | 0.2 ms |
| Read a folder of 10,000 photos, with whether each has keywords | 84 ms |

| One step of the undo history, 100,000 photos | Memory |
|---|---:|
| Three keywords added | 8 MB |
| Color label set | 4 MB |

A photo takes 32 bytes. The arrays can have room for more than twice as many as they hold, so this differs between runs: on 2026-12-23, both took 6 MB.

## Filtering

From the question to the matching photos in their random order ([decision 0021](../decisions/0021-keywords-in-the-catalog.md#9-filtering-the-open-view)), with `FilterMediaItems` in the same catalog. The first keyword has 1,000 others nested in it, half of all. Every third photo has 5 keywords, and every 21st a label. Medians; the longest run took at most 1 ms more, or 9 ms with the whole library.

| Filter | Folder of 10,000 | With subfolders, 99,100 | Whole library, 1,000,000 |
|---|---:|---:|---:|
| A keyword with 1,000 nested ones | 7 ms | 37 ms | 385 ms |
| Two keywords | 8 ms | 44 ms | 449 ms |
| Two keywords, and red or no label | 8 ms | 43 ms | 433 ms |
| No label | 1 ms | 13 ms | 171 ms |
| A keyword that was deleted | 6 ms | 30 ms | 313 ms |

The time grows with the photos in view, not with those found. `filteringOnlyReadsThePhotosOfTheViewAndTheirOwnKeywords` checks the plan.

## The Keyword List

Measured on 2026-12-24 in a window that is never shown, 1,440 by 848 points, with 2,003 made-up keywords, all open. A debug build that also describes every control for VoiceOver, so the app itself should be faster. Each is the time until the main thread has nothing left to do.

| | Time |
|---|---:|
| Sort all keywords and work out the rows, after a change | 1.2 ms |
| Work out the rows for a letter, 2,000 fit | 3 ms |
| Show them, if most rows stay | 4 to 38 ms |
| … if more than 500 come or go | 20 to 90 ms |
| Next keyword with the arrow key, median | 6 to 17 ms |
| … longest | 21 to 190 ms |
| Next photo, median, with the list open | 15 to 35 ms |
| … with the list closed | 4 to 10 ms |
| Marks for 100,000 selected photos, once their keywords are read | 0.2 ms |

The ranges are from several runs, while the Mac did other things too. Rows that come between others take longer than new ones: 200 rows that became 2,001 took 240 to 430 ms before the list replaced them all in that case. Each new photo draws the marks in view twice, first empty and then with what was read, so that no mark is ever about another photo. AppKit can log "reentrant operation in its NSTableView delegate" when rows come into the list, also into a short one. A debugger showed only code of AppKit and SwiftUI: when SwiftUI ends an update of the rows, AppKit measures their heights, changes the size of the table and thereby measures them again. A plain SwiftUI `List` with 2,000 texts does the same.

Since then, the list is the tree that folders and collections have too. Measured before and after on 2026-12-30 with 10,023 keywords, in a debug build on a Mac that did other things too; medians of several runs:

| | SwiftUI's list | The shared tree |
|---|---:|---:|
| Show the panel, all open | 365 to 446 ms | 114 to 274 ms |
| Scroll by a page | 61 to 85 ms | 3 to 5 ms |
| Open a keyword, nearly all others open | 54 to 71 ms | 5 to 6 ms |
| Check a box, until it looks checked | 188 to 212 ms | 182 to 221 ms |
| Type "s" | 258 to 409 ms | 84 to 218 ms |

The log message about a reentrant operation still comes, but only from the list of Keywording, which is SwiftUI's: with that closed, the same launches log nothing. The tree tells AppKit how high each row is, because the field for a name can be higher. That costs folders nothing: with 48,000 of them, loading all rows again took 146 to 250 ms with and without it, and opening one 11 to 16 ms.

Measured on 2026-12-31 with the panel as macOS's inspector ([#919](https://github.com/chidori-photo/chidori/issues/919)) and edges that can be dragged ([#755](https://github.com/chidori-photo/chidori/issues/755)), again with 10,023 keywords in a debug build and a window of 1,440 by 850 points that is never shown. A step of a drag is 4 or 5 points, over the whole range and back:

| | Median | Longest |
|---|---:|---:|
| Drag the panel's edge by a step, all keywords open | 23 ms | 35 ms |
| … all closed, 22 rows | 21 ms | 35 ms |
| … without the Keyword List | 17 ms | 23 ms |
| Drag the sidebar's edge by a step, all keywords open | 16 ms | 25 ms |
| Type "s", all open | 96 ms | 99 ms |
| … all closed | 82 ms | 84 ms |

So the number of keywords hardly matters while an edge is dragged, and typing takes as long as before.

Neither typing nor going to another photo reads all keywords from the catalog.

## Rescans

**Each scheduled rescan looks for photos with a label or keywords but no fingerprint** ([decision 0017](../decisions/0017-folder-states-and-missing-files.md#fingerprints-for-labeled-and-keyworded-photos)). This was measured in a second catalog with 3,500,000 photos in 3,900 folders, where only one in 34 has a fingerprint, as in a library that was indexed lately. A call that waits for the indexer, such as opening a folder, can wait as long as one step takes.

| Whole library | Folders per step | Median | Longest step |
|---|---:|---:|---:|
| No keywords | 200 | 0.26 s | 14 ms |
| | 50 | 0.26 s | 4 ms |
| 206,000 photos with keywords, half of them without a fingerprint | 200 | 1.4 s | 100 ms |
| | 50 | 1.4 s | 29 ms |

So a step has 50 folders. The search doesn't take longer that way.

- Adding and removing include comparing each photo with what the window shows. Most of the time goes into reading the photos for that. The links alone are much faster, as the decision measured.
- To count, SQLite goes through the selected IDs and finds the keywords of each in the primary key. Before that, it goes through them once to find the unsupported files. `theKeywordsOfASelectionAreFoundThroughAnIndex` checks both plans:

```
SCAN selected VIRTUAL TABLE INDEX 1:
SEARCH links USING PRIMARY KEY (item_id=?)
USE TEMP B-TREE FOR GROUP BY
```

```
SCAN selected VIRTUAL TABLE INDEX 1:
SEARCH items USING INTEGER PRIMARY KEY (rowid=?)
```
