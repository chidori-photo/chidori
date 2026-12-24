# Keywords

Measured on 2026-12-23, undo later that day, for [decision 0021](../decisions/0021-keywords-in-the-catalog.md) with `just bench-keywords`: release build, the production catalog and `PhotoKeywords`, `synchronous = FULL`. The made-up catalog has 1,000,000 photos in 1,000 folders, 2,000 keywords and about 1,670,000 links, in a temporary folder on the Mac's SSD. It had just been written, so most of it was in memory. Five runs each.

| 10,000 selected photos | Median | Longest |
|---|---:|---:|
| Add a new keyword, one folder | 141 ms | 142 ms |
| … all over the library | 151 ms | 152 ms |
| Remove it, one folder | 115 ms | 116 ms |
| … all over the library | 127 ms | 128 ms |
| Undo adding a keyword, one folder | 71 ms | 74 ms |
| … all over the library | 72 ms | 73 ms |
| Undo removing a keyword, one folder | 97 ms | 97 ms |
| … all over the library | 98 ms | 99 ms |
| Undo a color label, one folder | 262 ms | 294 ms |
| … all over the library | 283 ms | 288 ms |
| Count the keywords of the selection, one folder | 11 ms | 11 ms |
| … all over the library | 11 ms | 11 ms |

| The keyword with 1,000 nested ones and 333,333 photos, about 830,000 links | Median | Longest |
|---|---:|---:|
| Count what deleting it affects | 166 ms | 167 ms |
| Rename it | 0.1 ms | 0.2 ms |
| Delete it with all that is nested | 1.8 s | 1.8 s |
| Undo that | 1.7 s | 1.7 s |

| Other | Median |
|---|---:|
| Load all 2,000 keywords | 6 ms |
| Suggest keywords for one letter | 0.2 ms |
| Read a folder of 10,000 photos, with whether each has keywords | 83 ms |

| One step of the undo history, 100,000 photos | Memory |
|---|---:|
| Three keywords added | 6 MB |
| Color label set | 6 MB |

A photo takes 32 bytes, so the arrays have room for up to twice as many as they hold.

## Filtering

From the question to the matching photos in their random order ([decision 0021](../decisions/0021-keywords-in-the-catalog.md#9-filtering-the-open-view)), with `FilterMediaItems` in the same catalog. The first keyword has 1,000 others nested in it, half of all. Every third photo has 5 keywords, and every 21st a label. Medians; the longest run took at most 0.8 ms more, or 1.3 ms with the whole library.

| Filter | Folder of 10,000 | With subfolders, 99,100 | Whole library, 1,000,000 |
|---|---:|---:|---:|
| A keyword with 1,000 nested ones | 7 ms | 35 ms | 368 ms |
| Two keywords | 7 ms | 42 ms | 431 ms |
| Two keywords, and red or no label | 7 ms | 40 ms | 418 ms |
| No label | 1 ms | 13 ms | 154 ms |
| A keyword that was deleted | 5 ms | 29 ms | 300 ms |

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

Neither typing nor going to another photo reads all keywords from the catalog.

## Rescans

**Each scheduled rescan looks for photos with a label or keywords but no fingerprint** ([decision 0017](../decisions/0017-folder-states-and-missing-files.md#fingerprints-for-labeled-and-keyworded-photos)). This was measured in a second catalog with 3,500,000 photos in 3,900 folders, where only one in 34 has a fingerprint, as in a library that was indexed lately. A call that waits for the indexer, such as opening a folder, can wait as long as one step takes.

| Whole library | Folders per step | Median | Longest step |
|---|---:|---:|---:|
| No keywords | 200 | 0.26 s | 14 ms |
| | 50 | 0.26 s | 4 ms |
| 206,000 photos with keywords, half of them without a fingerprint | 200 | 1.3 s | 75 ms |
| | 50 | 1.3 s | 23 ms |

So a step has 50 folders. The search doesn't take longer that way.

- Adding and removing include comparing each photo with what the window shows. Most of the time goes into reading the photos for that. The links alone are much faster, as the decision measured.
- SQLite goes through the selected IDs and finds the keywords of each in the primary key. `theKeywordsOfASelectionAreFoundThroughAnIndex` checks this plan:

```
SCAN selected VIRTUAL TABLE INDEX 1:
SEARCH links USING PRIMARY KEY (item_id=?)
USE TEMP B-TREE FOR GROUP BY
```
