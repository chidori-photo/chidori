# Photo counts of folders and keywords

**Measured in two shapes:** the tables under "Folders" and "Keywords" are for a library that was too tidy, with five levels, short names and 3% of the photos without a date. In [the shape of a real library](#with-the-shape-of-a-real-library), all goals are met too.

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

## With the shape of a real library

Measured on 2026-12-29 for [#1101](https://github.com/chidori-photo/chidori/issues/1101) with `just bench-photo-counts`, which now has [the shape of a real library](../../Tests/LibraryShape/LibraryShape.swift): 40,000 folders 6 to 10 levels below the root folder with long names, some in Japanese or Chinese, 80% of the photos without a date, and 10% copies. Apple M5 Pro, macOS 27.4, release build, one run of each shape one after the other. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle: with the old shape, many times are longer than in the older tables below. So compare the two columns only with each other. The old shape is `CHIDORI_LIBRARY="undated=3 levels=5 names=short copies=0 folders=40000"`.

| Median | Old shape | Real shape |
|---|---:|---:|
| Counting the photos of all folders, with all subfolders | 175 ms | 144 ms |
| The same, nothing cached | 2,693 ms | 2,836 ms |
| Opening a folder | 0.6 ms | 1.3 ms |
| Opening a folder, longest | 3.9 ms | 8.7 ms |
| Counting all keywords | 447 ms | 371 ms |
| The same, nothing cached | 3,297 ms | 3,253 ms |
| Adding a keyword to a photo | 0.1 ms | 0.1 ms |
| Adding a keyword to 1,000 photos | 65 ms | 108 ms |
| Removing it from 1,000 photos | 62 ms | 105 ms |

- **Counting** meets its goals of 0.5 seconds. It is even a little faster, probably because the index is smaller without the dates (91 instead of 110 MB).
- **Changing 1,000 photos** takes 1.7 times as long, and opening a folder twice as long. Nobody notices either.

## The Statistics window

How long the one read of the Statistics window takes, with everything that is worked out from it ([#1169](https://github.com/nledford/chidori/issues/1169)). Measured on 2026-12-30 with a program for this one time: release build, the catalog of `just bench-photo-counts` with 48,000 folders, 100 keywords, and file sizes around 0.4 MB. **Other builds and tests ran meanwhile,** so the times say no more than the order of size: the same run took up to twice as long a minute later. The memory is the most that the process ever had.

| Photos and videos | Every size in a list | Sizes counted one after the other |
|---|---:|---:|
| 1,000,000, fastest of 12 | 1,004 ms, 90 MB | 834 ms, 62 MB |
| 3,500,000, fastest of 12 | 2,672 ms, 186 MB | 2,760 ms, 63 MB |

- **Since [#1290](https://github.com/nledford/chidori/issues/1290), photos and videos have a query each for their sizes.** In SQLite's own tool, with 3.5 million made-up rows of which 2% are videos, that takes 1.05 seconds of computing for the photos and 0.2 for the videos, instead of 0.95 for both together (2026-12-31, while other builds ran). One query that also adds up the videos of each size took 2.0. The whole read, with 48,000 folders and 100 keywords, took 3.4 to 3.7 seconds in a debug build. With the number of photos that have any keyword, it took 3.5 to 4.2 seconds; that query alone takes 0.3 once the links are in memory, with 270,000 of them. The table above is from before, in a release build.
- **Five queries,** all in `CatalogDatabase+Statistics.swift`, and all read an index that has everything they ask for and is in the order in which they group: `idx_media_items_shuffle` for the folders, photos, videos and labeled ones, `idx_media_items_file_size` for the sizes, `idx_media_item_keywords_keyword` for the keywords. How many photos have any keyword comes from the primary key of the links, which has the keywords of a photo one after another.
- **The median is exact:** the sizes come from the smallest to the largest, so it is the one in the middle, and nobody has to keep them (`FileSizeTally`).
- **Grouping by powers of 4 in SQLite** instead reads the rows of all photos and sorts them: 0.84 seconds for a million in SQLite's own tool, and still without the median. The query for the sizes takes 0.3 there.
