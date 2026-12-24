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
