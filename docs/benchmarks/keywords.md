# Keywords

Measured on 2026-12-23 for [decision 0021](../decisions/0021-keywords-in-the-catalog.md) with `just bench-keywords`: release build, the production catalog and `PhotoKeywords`, `synchronous = FULL`. The made-up catalog has 1,000,000 photos in 1,000 folders, 2,000 keywords and about 1,670,000 links, in a temporary folder on the Mac's SSD. It had just been written, so most of it was in memory. Five runs each.

| 10,000 selected photos | Median | Longest |
|---|---:|---:|
| Add a new keyword, one folder | 145 ms | 148 ms |
| … all over the library | 157 ms | 158 ms |
| Remove it, one folder | 116 ms | 118 ms |
| … all over the library | 128 ms | 130 ms |
| Count the keywords of the selection, one folder | 11 ms | 11 ms |
| … all over the library | 11 ms | 12 ms |

| Other | Median |
|---|---:|
| Load all 2,000 keywords | 4 ms |
| Suggest keywords for one letter | 0.2 ms |
| Find all photos with a label or keywords but no fingerprint, as each scheduled rescan does | 0.6 s |
| Read a folder of 10,000 photos, with whether each has keywords | 85 ms |

- Adding and removing include comparing each photo with what the window shows. Most of the time goes into reading the photos for that. The links alone are much faster, as the decision measured.
- SQLite goes through the selected IDs and finds the keywords of each in the primary key. `theKeywordsOfASelectionAreFoundThroughAnIndex` checks this plan:

```
SCAN selected VIRTUAL TABLE INDEX 1:
SEARCH links USING PRIMARY KEY (item_id=?)
USE TEMP B-TREE FOR GROUP BY
```
