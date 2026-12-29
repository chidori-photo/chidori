# Ordering session benchmark record

**The tables from 2026-12-24 are for a library that was too tidy.** In [the shape of a real library](#with-the-shape-of-a-real-library), sorting takes more than twice as long.

How long random and sorted orders take when photos of subfolders are included ([decision 0019](../decisions/0019-shuffle-strategies.md), [decision 0022](../decisions/0022-photos-in-subfolders.md)). Measured on 2026-12-24 with `just bench-shuffle-sessions`: release build, the production catalog and `OrderingSessions`, synthetic photos on the Mac's own disk. Apple M5 Pro, macOS 27.4. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle.

- **The whole library of 3,500,000 photos** is sorted in 1.4 to 1.8 seconds and shuffled in 0.5 to 1.0. With nothing cached, such as right after starting the Mac, it takes 3 to 5 seconds. The window shows progress with Cancel then.
- **134,400 photos,** as much as a large part of a library, take 13 to 48 ms.
- **Cancel** ends a sorting after 13 ms at most.
- **While indexing,** a sorted order waits ten times as long as the last sorting took before it sorts again. Until then a refresh takes up to 28 ms, off the main thread.

## With the shape of a real library

Measured on 2026-12-29 for [#1101](https://github.com/chidori-photo/chidori/issues/1101) with `just bench-shuffle-sessions`, which now has [the shape of a real library](../../Tests/LibraryShape/LibraryShape.swift): 40,000 folders 6 to 10 levels below the root folder with long names, some in Japanese or Chinese, 80% of the photos without a date, and 10% copies. Apple M5 Pro, macOS 27.4, release build, one run of each shape one after the other. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle: with the old shape, many times are longer than in the older tables below. So compare the two columns only with each other. The old shape is `CHIDORI_LIBRARY="undated=3 levels=5 names=short copies=0 folders=50000"`.

3,500,000 photos, in ms until the order is there (median of 5):

| Order | Old shape | Real shape | Old, nothing cached | Real, nothing cached |
| --- | ---: | ---: | ---: | ---: |
| uniform | 542 | 579 | 2878 | 3472 |
| stratified by folder | 745 | 802 | 3783 | 3643 |
| stratified by top-level folder | 829 | 935 | 4031 | 3861 |
| stratified by day | 951 | 842 | 4105 | 3796 |
| stratified by label | 768 | 837 | 3323 | 3333 |
| stratified by kind | 831 | 837 | 3406 | 3419 |
| weighted 0.5 by folder, limit 2 | 1020 | 1016 | 4021 | 3522 |
| distributed by folder | 1086 | 1020 | 3816 | 3505 |
| hierarchical | 959 | 1137 | 4014 | 3717 |
| **sorted by filename** | 1819 | **4429** | 5459 | **9443** |
| **sorted by capture date** | 1994 | **4733** | 6402 | **10796** |
| **sorted by date added** | 1369 | **3828** | 5957 | **9499** |

1,000,000 photos: sorted by filename 598 and 1280, by capture date 712 and 1280, by date added 621 and 1117. A part of the library has 95,975 photos in the old shape and 137,738 in the real one: 36 ms and 124 ms by filename, or 0.38 and 0.90 ms for each 1,000 photos.

| 3,500,000 photos | Old shape | Real shape |
| --- | ---: | ---: |
| Canceling a sorting by filename, longest | 18 ms | 116 ms |
| Canceling a hierarchical shuffle, longest | 67 ms | 126 ms |
| Sorting by filename again after the pause while indexing | 2.0 s | 5.3 s |
| Refresh in the pause while indexing, 200 new | 59 ms | 57 ms |
| Peak memory, sorted by filename | 93 MB | 90 MB |
| Catalog | 1437 MB | 1625 MB |

- **Shuffling takes about as long as before,** also by day, with 80% of the photos in the group "No date".
- **The long names of the folders are what makes sorting slow.** With 1,000,000 photos, changing one part of the real shape at a time gives these times until the order is there:

| 1,000,000 photos, in ms | Filename | Capture date | Date added |
| --- | ---: | ---: | ---: |
| Real shape | 1280 | 1280 | 1117 |
| With short names (`names=short`) | 567 | 664 | 465 |
| With 5 levels (`levels=5`) | 1251 | 1293 | 1077 |
| With 3% without a date (`undated=3`) | 1644 | 1708 | 1567 |

- **Why, probably:** the order ends with the folder's path (`orderAcrossFoldersSQL`), so SQLite carries it along for every photo, and the paths have hundreds of bytes here. That wasn't tested by changing the query.
- **The copies** weren't looked at alone.

## 1,000,000 photos in 50,000 folders

Catalog 368 MB, of which the shuffle index 29 MB.

### Starting a session, in ms (median of 5), and memory in MB

| Photos | Order | Reading and sorting | Until the order is there | The same, nothing cached | Peak memory |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1,000,000 | uniform | 143 | 146 | 784 | 37 |
| 1,000,000 | stratified by folder | 211 | 225 | 864 | 94 |
| 1,000,000 | stratified by top-level folder | 233 | 245 | 876 | 99 |
| 1,000,000 | stratified by day | 252 | 263 | 897 | 94 |
| 1,000,000 | stratified by label | 199 | 209 | 834 | 94 |
| 1,000,000 | stratified by kind | 215 | 226 | 873 | 94 |
| 1,000,000 | weighted 0.5 by folder, limit 2 | 211 | 304 | 923 | 98 |
| 1,000,000 | distributed by folder | 213 | 325 | 962 | 94 |
| 1,000,000 | hierarchical | 238 | 290 | 923 | 100 |
| 38,494 | uniform | 5 | 5 | 33 | 3 |
| 38,494 | stratified by folder | 6 | 8 | 35 | 5 |
| 1,000,000 | sorted by filename | 467 | 467 | 1305 | 38 |
| 1,000,000 | sorted by capture date | 534 | 535 | 1503 | 38 |
| 1,000,000 | sorted by date added | 423 | 425 | 1380 | 38 |
| 38,494 | sorted by filename | 8 | 8 | 44 | 10 |
| 38,494 | sorted by capture date | 9 | 9 | 53 | 10 |
| 38,494 | sorted by date added | 7 | 7 | 50 | 10 |

### Canceling a start, in ms until it has stopped

| Photos | Order | Median | Longest |
| ---: | --- | ---: | ---: |
| 1,000,000 | uniform | 0.2 | 0.8 |
| 1,000,000 | hierarchical | 0.0 | 26.2 |
| 1,000,000 | sorted by filename | 5.2 | 12.9 |
| 1,000,000 | sorted by capture date | 6.6 | 12.6 |
| 1,000,000 | sorted by date added | 3.1 | 11.1 |
| 38,494 | sorted by filename | 0.1 | 3.6 |
| 38,494 | sorted by capture date | 0.0 | 4.5 |
| 38,494 | sorted by date added | 0.0 | 2.3 |

### Refreshing a shuffled order, in ms (median of 5)

| Photos | While indexing, none new | While indexing, 200 new | Compare all, none new | Compare all, 200 new | Indexing ended, 200 new |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000,000 | 0.0 | 25.8 | 114.0 | 125.7 | 362.0 |

### Refreshing a sorted order, in ms (median of 5)

| Photos | Order | While indexing, none new | While indexing, 200 new, in the pause | While indexing, 200 new, after the pause | Sort again, none new | Sort again, 200 new | Indexing ended, 200 new |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1,003,000 | sorted by filename | 0.1 | 25.6 | 489.2 | 469.2 | 470.0 | 471.9 |
| 1,007,000 | sorted by capture date | 0.1 | 25.5 | 563.6 | 539.4 | 539.2 | 543.6 |
| 1,011,000 | sorted by date added | 0.1 | 26.6 | 447.8 | 420.5 | 446.0 | 474.5 |
| 38,494 | sorted by filename | 0.1 | 1.0 | 9.5 | 8.2 | 8.8 | 8.7 |
| 42,494 | sorted by capture date | 0.1 | 1.1 | 11.9 | 13.2 | 14.5 | 13.4 |
| 46,494 | sorted by date added | 0.1 | 1.2 | 11.7 | 11.4 | 11.8 | 11.6 |

## 3,500,000 photos in 50,000 folders

Catalog 1265 MB, of which the shuffle index 106 MB.

### Starting a session, in ms (median of 5), and memory in MB

| Photos | Order | Reading and sorting | Until the order is there | The same, nothing cached | Peak memory |
| ---: | --- | ---: | ---: | ---: | ---: |
| 3,500,000 | uniform | 447 | 459 | 3193 | 111 |
| 3,500,000 | stratified by folder | 618 | 691 | 2867 | 265 |
| 3,500,000 | stratified by top-level folder | 634 | 683 | 2791 | 270 |
| 3,500,000 | stratified by day | 807 | 846 | 2984 | 265 |
| 3,500,000 | stratified by label | 638 | 680 | 2768 | 265 |
| 3,500,000 | stratified by kind | 706 | 747 | 2863 | 265 |
| 3,500,000 | weighted 0.5 by folder, limit 2 | 622 | 965 | 3093 | 278 |
| 3,500,000 | distributed by folder | 628 | 999 | 3073 | 292 |
| 3,500,000 | hierarchical | 641 | 817 | 2890 | 271 |
| 134,400 | uniform | 13 | 14 | 102 | 9 |
| 134,400 | stratified by folder | 19 | 20 | 105 | 16 |
| 3,500,000 | sorted by filename | 1591 | 1580 | 4335 | 93 |
| 3,500,000 | sorted by capture date | 1816 | 1803 | 5112 | 93 |
| 3,500,000 | sorted by date added | 1370 | 1371 | 4704 | 93 |
| 134,400 | sorted by filename | 43 | 43 | 165 | 17 |
| 134,400 | sorted by capture date | 48 | 48 | 188 | 19 |
| 134,400 | sorted by date added | 39 | 39 | 172 | 19 |

### Canceling a start, in ms until it has stopped

| Photos | Order | Median | Longest |
| ---: | --- | ---: | ---: |
| 3,500,000 | uniform | 0.2 | 0.4 |
| 3,500,000 | hierarchical | 0.0 | 0.4 |
| 3,500,000 | sorted by filename | 5.7 | 12.8 |
| 3,500,000 | sorted by capture date | 5.5 | 13.4 |
| 3,500,000 | sorted by date added | 5.1 | 11.2 |
| 134,400 | sorted by filename | 4.5 | 12.8 |
| 134,400 | sorted by capture date | 1.6 | 13.3 |
| 134,400 | sorted by date added | 2.4 | 11.0 |

### Refreshing a shuffled order, in ms (median of 5)

| Photos | While indexing, none new | While indexing, 200 new | Compare all, none new | Compare all, 200 new | Indexing ended, 200 new |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 3,500,000 | 0.0 | 27.9 | 439.0 | 453.4 | 1101.2 |

### Refreshing a sorted order, in ms (median of 5)

| Photos | Order | While indexing, none new | While indexing, 200 new, in the pause | While indexing, 200 new, after the pause | Sort again, none new | Sort again, 200 new | Indexing ended, 200 new |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 3,503,000 | sorted by filename | 0.1 | 25.5 | 1624.9 | 1658.1 | 1585.1 | 1559.8 |
| 3,507,000 | sorted by capture date | 0.1 | 25.1 | 1839.4 | 1843.2 | 1839.3 | 1843.4 |
| 3,511,000 | sorted by date added | 0.2 | 25.2 | 1405.8 | 1362.4 | 1376.6 | 1364.0 |
| 134,400 | sorted by filename | 0.1 | 1.1 | 46.4 | 44.8 | 46.0 | 45.7 |
| 138,400 | sorted by capture date | 0.1 | 1.0 | 51.9 | 48.1 | 52.2 | 51.5 |
| 142,400 | sorted by date added | 0.1 | 1.1 | 44.0 | 40.6 | 43.0 | 45.4 |
