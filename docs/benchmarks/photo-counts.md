# Photo counts of folders and keywords

## Folders

How long it takes to count the photos and videos of every folder for the folder tree, with all subfolders ([#656](https://github.com/chidori-photo/chidori/issues/656)). Measured on 2026-12-25 with `just bench-photo-counts`: release build, the production catalog and query, 3,500,000 made-up photos in 40,000 folders in a temporary folder, which is removed afterwards. Apple M5 Pro, macOS 27.4. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle.

The goal was 0.5 seconds. It takes 0.15, so neither a new index nor a stored number is needed.

| Task | Median | Longest |
|---|---:|---:|
| Reading what is directly in each folder | 147 ms | 152 ms |
| The same, and adding up all subfolders | 153 ms | 159 ms |
| Finding out that no number has changed | 0.5 ms | 0.6 ms |
| Counting everything, nothing cached | 2,283 ms | 2,299 ms |
| Opening a folder | 0.7 ms | 4.0 ms |
| The same, while it counts all the time | 0.7 ms | 4.1 ms |
| Changing the label of a folder | 0.1 ms | 0.2 ms |
| The same, while it counts all the time | 0.1 ms | 0.1 ms |

- **Nothing cached** is what the first count after a restart of the Mac can be like: the numbers then come about 2 seconds after the folders. The disk is what takes the time, as with every query that reads the whole index.
- **The query** is `CatalogDatabase.photoCountsSQL`. SQLite's plan for it: `SCAN folders`, and for each one `SEARCH media_items USING COVERING INDEX idx_media_items_shuffle (folder_id=? AND is_missing=?)`. That index is there for shuffles, has 106 of the catalog's 1,259 MB, and has all that is asked for, so no photo is read itself.
- **Grouping all photos by their folder first**, and then finding the folder of each group, took longer in SQLite's own tool with a similar catalog: 0.18 to 0.21 seconds instead of 0.15 to 0.16.
- The subfolders are added up in `PhotoCount.totals`, in 6 ms.
- The benchmark needs all three build slots, and indexing must not run.

## Keywords

How long it takes to count, for every keyword in the Keyword List, the photos and videos that have it or one inside it, each photo once ([#657](https://github.com/chidori-photo/chidori/issues/657)). Measured on 2026-12-25 with the same command and in the same way, after adding to that catalog 10,000 keywords in four levels and 3,000,000 links: 1,000,000 of the photos have 1 to 5 keywords each. The first keyword has 318,067 photos.

The goal was 0.5 seconds. It takes 0.36, again without a new index or a stored number.

| Task | Median | Longest |
|---|---:|---:|
| Counting all keywords | 355 ms | 372 ms |
| The same with the priority `utility`, as the app does | 362 ms | 375 ms |
| Finding out that no number has changed | 0.1 ms | 0.1 ms |
| Counting everything, nothing cached | 2,875 ms | 2,886 ms |
| Adding a keyword to a photo | 0.1 ms | 0.6 ms |
| The same, while it counts all the time | 0.1 ms | 0.1 ms |
| Adding a keyword to 1,000 photos | 57 ms | 63 ms |
| The same, while it counts all the time | 38 ms | 42 ms |

- **While it counts,** changes take no longer. Those of 1,000 photos were even faster, probably because they came second and more of the catalog was cached by then.
- **Two queries:** `CatalogDatabase.keywordsByItemSQL` reads all links in the order of their primary key (`SCAN media_item_keywords`), so all keywords of a photo come one after another. `KeywordPhotoCount` goes up from each to the top and stops where the photo is counted already. Before that, `uncountedItemsSQL` finds the missing items and unsupported files (`SCAN media_items USING COVERING INDEX idx_media_items_shuffle`), which takes about 0.12 seconds however few photos have keywords.
- **Looking up each photo with keywords** in the table instead, to see whether it is missing, took 2.4 seconds of computing in SQLite's own tool with a similar catalog, and 7 seconds with reading from the disk.
- The time grows with the number of links. Without any keywords, nothing is read.
