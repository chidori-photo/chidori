# Smart collections

How long it takes to find the photos of a smart collection ([decision 0023](../decisions/0023-smart-collections.md#6-finding-the-items)). Measured on 2026-12-24 with `just bench-smart-collections`: release build, the production catalog and query, 3,500,000 made-up photos in 3,900 folders, 2,000 keywords and about 5,800,000 links in a temporary folder, which is removed afterwards. Apple M5 Pro, macOS 27.4. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle.

The goal was 2 seconds for each. All met it, so no index is needed. **That library was too tidy:** in [the shape of a real library](#with-the-shape-of-a-real-library), two of the slowest miss the goal, and opening a large collection in a sorted order took three to four times as long, until [the folders got numbers](#sorted-with-a-number-for-each-folder). All tables but the ones there are for 3,900 folders directly in the root folder with short names, and 2% of the photos without a date.

| 3,500,000 photos | Found | Median | Longest |
|---|---:|---:|---:|
| Label | 83,333 | 0.21 s | 0.22 s |
| No label | 3,333,334 | 0.38 s | 0.38 s |
| Capture date, one year | 171,814 | 0.22 s | 0.23 s |
| Folder with 100 subfolders | 90,698 | 0.18 s | 0.18 s |
| Keyword with few photos | 2,917 | 0.01 s | 0.01 s |
| Keyword with 1,000 nested ones | 1,166,666 | 0.73 s | 0.78 s |
| Not that keyword | 2,333,334 | 0.95 s | 1.01 s |
| No keyword | 2,333,334 | 0.72 s | 0.74 s |
| That keyword, one year and red, the keyword first | 4,007 | 0.66 s | 0.70 s |
| The same, the keyword last | 4,007 | 0.65 s | 0.66 s |
| Any of 10 keywords | 1,166,666 | 0.66 s | 0.67 s |
| Any of 100 keywords | 1,166,666 | 1.07 s | 1.11 s |
| In another collection, and one year | 53,264 | 0.64 s | 0.65 s |
| One year, but not in another collection | 118,550 | 0.59 s | 0.59 s |
| Two collections that share a third one | 3,425,000 | 1.47 s | 1.47 s |
| 3 shared collections in a row | 241,667 | 0.59 s | 0.59 s |
| 5 shared collections in a row | 241,667 | 0.89 s | 0.90 s |
| 10 shared collections in a row | 83,333 | 1.60 s | 1.61 s |

- **The order of the rules makes no difference** any more: with the slow rule first or last, it takes the same time.
- **10 shared collections in a row** take 1.6 seconds, and 5 take 0.9. So the limit of 10 layers (`CatalogDatabase.maxLayers`) stays.
- The benchmark needs all three build slots, and indexing must not run.

## With the shape of a real library

Measured on 2026-12-29 for [#1101](https://github.com/chidori-photo/chidori/issues/1101) with `just bench-smart-collections`, which now has [the shape of a real library](../../Tests/LibraryShape/LibraryShape.swift): 40,000 folders 6 to 10 levels below the root folder with long names, some in Japanese or Chinese, 80% of the photos without a date, and 10% copies. Apple M5 Pro, macOS 27.4, release build, one run of each shape one after the other. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle: with the old shape, many times are longer than in the older tables below. So compare the two columns only with each other. The old shape is `CHIDORI_LIBRARY="undated=2 levels=2 names=short copies=0 folders=3900"`: two levels instead of one, so that a folder has subfolders.

Finding the photos, median of 5:

| 3,500,000 photos | Found, old | Found, real | Old shape | Real shape |
|---|---:|---:|---:|---:|
| Label | 83,333 | 83,333 | 0.21 s | 0.23 s |
| No label | 3,333,334 | 3,333,334 | 0.39 s | 0.44 s |
| Capture date, one year | 171,861 | 35,093 | 0.24 s | 0.23 s |
| Folder with its subfolders | 75,409 | 90,129 | 0.20 s | 0.23 s |
| Keyword with few photos | 2,917 | 2,917 | 0.00 s | 0.00 s |
| Keyword with 1,000 nested ones | 1,166,666 | 1,166,666 | 0.79 s | 0.87 s |
| Not that keyword | 2,333,334 | 2,333,334 | 1.16 s | 1.28 s |
| No keyword | 2,333,334 | 2,333,334 | 0.90 s | 1.03 s |
| Number of keywords is 5 | 1,166,666 | 1,166,666 | 1.00 s | 1.16 s |
| Number of keywords is not 5 | 2,333,334 | 2,333,334 | 1.06 s | 1.20 s |
| Number of keywords is at least 2 | 1,166,666 | 1,166,666 | 1.03 s | 1.10 s |
| Number of keywords is less than 2 | 2,333,334 | 2,333,334 | 1.03 s | 1.22 s |
| **Any of four rules: the number of keywords is 2, 3, 4 or 5** | 1,166,666 | 1,166,666 | 2.40 s | **3.03 s** |
| That keyword, one year and red, the keyword first | 4,097 | 814 | 0.76 s | 0.94 s |
| The same, the keyword last | 4,097 | 814 | 0.76 s | 0.96 s |
| Any of 10 keywords | 1,166,666 | 1,166,666 | 0.80 s | 0.99 s |
| Any of 100 keywords | 1,166,666 | 1,166,666 | 1.25 s | 1.61 s |
| Path contains a whole folder name | 897 | 87 | 0.19 s | 0.31 s |
| Path contains a part of folder names | 1,403,362 | 1,828,748 | 0.42 s | 0.73 s |
| Path contains a part of filenames | 1,111 | 1,111 | 0.32 s | 0.51 s |
| Path contains a folder name and the start of a filename | 897 | 68 | 0.24 s | 0.42 s |
| Path contains a text that no path has | 0 | 0 | 0.31 s | 0.42 s |
| Path doesn't contain that text | 3,500,000 | 3,500,000 | 0.47 s | 0.61 s |
| Path doesn't contain a part of filenames | 3,498,889 | 3,498,889 | 0.50 s | 0.63 s |
| Path contains any of 10 texts that no path has | 0 | 0 | 1.02 s | 1.47 s |
| In another collection, and a part of filenames in the path | 342 | 342 | 0.79 s | 0.94 s |
| A part of filenames in the path, but not in another collection | 769 | 769 | 0.77 s | 0.93 s |
| In another collection, and one year | 53,226 | 10,864 | 0.76 s | 0.87 s |
| One year, but not in another collection | 118,635 | 24,229 | 0.70 s | 0.75 s |
| Two collections that share a third one | 3,425,000 | 3,425,000 | 1.76 s | 1.89 s |
| 3 shared collections in a row | 241,667 | 241,667 | 0.70 s | 0.80 s |
| 5 shared collections in a row | 241,667 | 241,667 | 1.08 s | 1.17 s |
| **10 shared collections in a row** | 83,333 | 83,333 | 1.85 s | **2.06 s** |

- **Two miss the goal of 2 seconds.** The one with 10 shared collections took 2.36 at the longest. The one with four numbers of keywords missed it before too.
- **Rules for a path** take up to 1.8 times as long, and stay far below the goal.

Opening a collection, until its order is there, median of 5:

| 3,500,000 photos | Order | Found | Old shape | Real shape |
|---|---|---:|---:|---:|
| Label | Filename | 83,333 | 0.26 s | 0.42 s |
| Label | Capture date | 83,333 | 0.28 s | 0.63 s |
| Label | Random | 83,333 | 0.27 s | 0.35 s |
| Label | Random, balanced by folder | 83,333 | 0.26 s | 0.35 s |
| Keyword with 1,000 nested ones | Filename | 1,166,666 | 1.13 s | 3.69 s |
| Keyword with 1,000 nested ones | Capture date | 1,166,666 | 1.29 s | 3.59 s |
| Keyword with 1,000 nested ones | Random | 1,166,666 | 0.93 s | 1.99 s |
| Keyword with 1,000 nested ones | Random, balanced by folder | 1,166,666 | 1.02 s | 1.94 s |
| Number of keywords is at least 2 | Filename | 1,166,666 | 1.31 s | 3.80 s |
| Number of keywords is at least 2 | Capture date | 1,166,666 | 1.47 s | 4.06 s |
| Number of keywords is at least 2 | Random | 1,166,666 | 1.11 s | 2.50 s |
| Number of keywords is at least 2 | Random, balanced by folder | 1,166,666 | 1.17 s | 1.91 s |
| Number of keywords is less than 2 | Filename | 2,333,334 | 1.70 s | 5.35 s |
| Number of keywords is less than 2 | Capture date | 2,333,334 | 2.32 s | 5.22 s |
| Number of keywords is less than 2 | Random | 2,333,334 | 1.48 s | 2.27 s |
| Number of keywords is less than 2 | Random, balanced by folder | 2,333,334 | 1.41 s | 2.52 s |
| No label | Filename | 3,333,334 | 1.12 s | 4.73 s |
| No label | Capture date | 3,333,334 | 1.69 s | 5.07 s |
| No label | Random | 3,333,334 | 0.48 s | 1.32 s |
| No label | Random, balanced by folder | 3,333,334 | 0.66 s | 1.51 s |

- **Mostly the long names of the folders.** "No label" by filename takes 1.41 seconds with the old shape and 40,000 folders, 1.79 with the real shape and short names, and 4.73 with the real shape. It is [the same with folders](shuffle.md#with-the-shape-of-a-real-library).
- **This benchmark may exaggerate it.** Two photos with neighboring IDs are always in different folders here, so SQLite looks up another folder for each photo. After indexing, most photos of a folder come one after the other, as in the benchmark for folders. There, random orders take no longer in the real shape, but sorted ones do.

### Sorted, with a number for each folder

Measured on 2026-12-29 for [#1127](https://github.com/chidori-photo/chidori/issues/1127): both versions right after each other, with all build slots held, in the real shape. SQLite now compares a number for each folder instead of its path ([why](shuffle.md#a-number-for-each-folder)). Median of 5:

| 3,500,000 photos | Order | Found | Before | After |
|---|---|---:|---:|---:|
| Label | Filename | 83,333 | 0.59 s | 0.31 s |
| Label | Capture date | 83,333 | 0.66 s | 0.41 s |
| Keyword with 1,000 nested ones | Filename | 1,166,666 | 3.23 s | 1.54 s |
| Keyword with 1,000 nested ones | Capture date | 1,166,666 | 3.40 s | 1.72 s |
| Number of keywords is at least 2 | Filename | 1,166,666 | 3.37 s | 1.74 s |
| Number of keywords is at least 2 | Capture date | 1,166,666 | 3.75 s | 1.90 s |
| Number of keywords is less than 2 | Filename | 2,333,334 | 5.25 s | 2.19 s |
| Number of keywords is less than 2 | Capture date | 2,333,334 | 5.48 s | 2.57 s |
| No label | Filename | 3,333,334 | 5.42 s | 1.75 s |
| No label | Capture date | 3,333,334 | 6.09 s | 2.44 s |

- **Three stay above 2 seconds.** Finding the photos is part of that, and looking up the folder's number for each photo.
- **A collection with few photos** takes about 40 ms longer, because all 40,000 folders get a number whatever it finds. One that finds 99 photos at once took less than 1 ms before.
- **Random orders** are unchanged. The largest collections now take as long in random order as sorted, or longer.

### Counting

| 3,500,000 photos, 98 collections | Old shape | Real shape |
|---|---:|---:|
| Counting all, one after the other, the first time | 32.79 s | 36.38 s |
| Counting all again | 32.92 s | 35.59 s |
| The median of one | 0.24 s | 0.25 s |
| The slowest | 2.29 s | 2.32 s |
| Counting 3,500,000 photos that are shown | 0.13 s | 0.13 s |
| Until a canceled count has ended, the longest of 20 | 2.5 ms | 2.0 ms |
| Labeling a photo, the longest of 50 | 0.8 ms | 2.2 ms |

How many are counted again after a change is the same with both.

## Text in the path

Measured on 2026-12-24 at `97d7fe33`, after the rule for a text in the path ([#468](https://github.com/chidori-photo/chidori/issues/468)), in the same way. All meet the goal of 2 seconds.

| 3,500,000 photos | Found | Median | Longest |
|---|---:|---:|---:|
| Path contains a whole folder name | 898 | 0.14 s | 0.14 s |
| Path contains a part of folder names | 996,780 | 0.30 s | 0.31 s |
| Path contains a part of filenames | 1,111 | 0.26 s | 0.26 s |
| Path contains a folder name and the start of a filename | 898 | 0.19 s | 0.19 s |
| Path contains a text that no path has | 0 | 0.24 s | 0.24 s |
| Path doesn't contain that text | 3,500,000 | 0.39 s | 0.39 s |
| Path doesn't contain a part of filenames | 3,498,889 | 0.40 s | 0.40 s |
| Path contains any of 10 texts that no path has | 0 | 0.84 s | 0.86 s |
| In another collection, and a part of filenames in the path | 342 | 0.67 s | 0.68 s |
| A part of filenames in the path, but not in another collection | 769 | 0.66 s | 0.67 s |

The rules in the first table take as long as before. In one of three runs, 10 shared collections in a row took up to 2.1 seconds. In the other two it was 1.6 at most, so that was probably other work on the Mac.

## Number of keywords

Measured on 2026-12-27, after the rule for the number of keywords ([#968](https://github.com/chidori-photo/chidori/issues/968)), in the same way. Two thirds of the photos have no keyword, and all others have five.

| 3,500,000 photos | Found | Median | Longest |
|---|---:|---:|---:|
| No keyword, as before | 2,333,334 | 0.72 s | 0.73 s |
| Keyword with 1,000 nested ones, as before | 1,166,666 | 0.66 s | 0.67 s |
| Number of keywords is 5 | 1,166,666 | 0.78 s | 0.79 s |
| Number of keywords is not 5 | 2,333,334 | 0.83 s | 0.83 s |
| Number of keywords is at least 2 | 1,166,666 | 0.78 s | 0.79 s |
| Number of keywords is less than 2 | 2,333,334 | 0.83 s | 0.84 s |
| Any of four rules: the number of keywords is 2, 3, 4 or 5 | 1,166,666 | 2.02 s | 2.02 s |

- **It takes about as long as other rules about keywords,** so there is no new index.
- **Each further one in an "any of" group adds about 0.4 seconds,** because SQLite counts again for each. Two or three stay below the goal of 2 seconds, and "is between" is one rule. So these aren't worked out together, unlike several keywords.

Opening such a collection, from the catalog to a finished order:

| 3,500,000 photos | Order | Found | Median | Longest |
|---|---|---:|---:|---:|
| Number of keywords is at least 2 | Filename | 1,166,666 | 1.04 s | 1.06 s |
| Number of keywords is at least 2 | Capture date | 1,166,666 | 1.22 s | 1.28 s |
| Number of keywords is at least 2 | Random | 1,166,666 | 0.92 s | 1.04 s |
| Number of keywords is at least 2 | Random, balanced by folder | 1,166,666 | 0.97 s | 1.05 s |
| Number of keywords is less than 2 | Filename | 2,333,334 | 1.34 s | 1.43 s |
| Number of keywords is less than 2 | Capture date | 2,333,334 | 1.68 s | 1.69 s |
| Number of keywords is less than 2 | Random | 2,333,334 | 1.07 s | 1.19 s |
| Number of keywords is less than 2 | Random, balanced by folder | 2,333,334 | 1.12 s | 1.12 s |

In the same run, the keyword with 1,000 nested ones took 0.92, 1.09, 0.81 and 0.85 seconds.

## Opening one

Measured on 2026-12-26 with `just bench-smart-collections`: the time from the catalog to a finished order, without the first page of photos. The median and the longest of 5. `CHIDORI_OPENING_ONLY=1` measures only this.

| 3,500,000 photos | Order | Found | Median | Longest |
|---|---|---:|---:|---:|
| Label | Filename | 83,333 | 0.18 s | 0.18 s |
| Label | Capture date | 83,333 | 0.19 s | 0.21 s |
| Label | Random | 83,333 | 0.18 s | 0.19 s |
| Label | Random, balanced by folder | 83,333 | 0.19 s | 0.19 s |
| Keyword with 1,000 nested ones | Filename | 1,166,666 | 0.89 s | 0.90 s |
| Keyword with 1,000 nested ones | Capture date | 1,166,666 | 1.06 s | 1.06 s |
| Keyword with 1,000 nested ones | Random | 1,166,666 | 0.78 s | 0.78 s |
| Keyword with 1,000 nested ones | Random, balanced by folder | 1,166,666 | 0.82 s | 0.83 s |
| No label | Filename | 3,333,334 | 0.81 s | 0.81 s |
| No label | Capture date | 3,333,334 | 1.31 s | 1.34 s |
| No label | Random | 3,333,334 | 0.38 s | 0.40 s |
| No label | Random, balanced by folder | 3,333,334 | 0.51 s | 0.52 s |

- **Sorting adds little,** because finding and sorting are one query. The design expected up to 3.5 seconds for a collection with nearly everything, and it is 1.3. With nothing cached, right after starting the Mac, it wasn't measured and takes longer.
- **Folders open as fast as before** (`just bench-shuffle-sessions` before and after, with 3,500,000 photos): sorted by filename 1.53 and 1.57 seconds, by capture date 1.77 and 1.78, random 0.44 both times.

## The numbers in the sidebar

Measured on 2026-12-28 with `just bench-smart-collections`: how long it takes to count the photos of 98 smart collections for the sidebar ([#658](https://github.com/chidori-photo/chidori/issues/658)), in the same catalog as above, where every tenth photo now has stars. `CHIDORI_COUNTS_ONLY=1` measures only this. The collections are made up like those of a real library: each asks for several things, and a third of them use others. Two runs gave the same within 0.3 seconds.

| 3,500,000 photos, 98 collections | Time |
|---|---:|
| Counting all, one after the other, the first time | 27.84 s |
| Counting all again | 27.92 s |
| The median of one | 0.20 s |
| The slowest | 2.18 s |
| Counting 100,000 photos that are shown of an open one | 0.12 s |
| Counting 3,500,000 photos that are shown | 0.13 s |
| Until a canceled count has ended, the longest of 20 | 0.3 ms |
| Labeling a photo, the longest of 50 | 0.5 ms |
| The same while it counts | 0.1 ms |

So not all are counted again after each change, but only those that ask for it ([decision 0023](../decisions/0023-smart-collections.md#11-the-numbers-in-the-list)):

| Change | Counted again, of 98 |
|---|---:|
| Red for a photo without a label | 29 |
| Blue instead of red | 17 |
| 4 stars for an unrated photo | 14 |
| 4 stars instead of 3 | 3 |
| A keyword that no rule names | 32 |

- **Many of these 98 use others,** and a third ask for no keyword or how many a photo has, so any keyword matters to them.
- **The photos that are shown** aren't looked up one by one: the few that don't count, missing ones and unsupported files, come from an index, and this catalog has none.
