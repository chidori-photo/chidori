# Checking the catalog for damage

How long SQLite takes to check the catalog itself for damage (`PRAGMA quick_check(1)`, as for the copy in a backup), and whether that holds up the first folders after a launch ([#666](https://github.com/chidori-photo/chidori/issues/666)). Measured on 2026-12-25 with `just bench-catalog-check`: release build, the production catalog and check, 3,500,000 made-up photos in 40,000 folders (1,427 MB) in a temporary folder, which is removed afterwards. Apple M5 Pro, macOS 27.4. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle.

The check slows nothing down that the user waits for, so chidori makes it right after each launch. These tables are for a library that was too tidy, with five levels, short names and 3% of the photos without a date. The other shape is [below](#with-the-shape-of-a-real-library).

| Task | Median | Longest |
|---|---:|---:|
| Checking the catalog | 1.1 s | 1.1 s |
| Checking the catalog, nothing cached | 10.8 s | 10.8 s |
| Copying it for a backup and checking the copy, nothing cached | 3.8 s | 3.8 s |

With nothing cached, as after a restart of the Mac:

| Task | Alone | During the check |
|---|---:|---:|
| Reading all folders, median | 323 ms | 355 ms |
| Opening a folder, median | 1.2 ms | 1.2 ms |
| Opening a folder, longest | 7.6 ms | 7.4 ms |
| Changing the label of a folder, median | 0.1 ms | 0.1 ms |

- **Copying first is faster** if nothing is cached. The check reads the pages in the order of the tables, and a copy reads the file from its beginning to its end. But a copy writes 1.4 GB to the Mac's disk at every launch, and nobody waits for the check.
- **It has a low priority** (`.utility`) and one of the catalog's reading connections. In a real launch, the folders are already read when it begins.
- The benchmark needs all three build slots, and indexing must not run.

## With the shape of a real library

Measured on 2026-12-29 for [#1101](https://github.com/chidori-photo/chidori/issues/1101) with `just bench-catalog-check`, which now has [the shape of a real library](../../Tests/LibraryShape/LibraryShape.swift): 40,000 folders 6 to 10 levels below the root folder with long names, some in Japanese or Chinese, 80% of the photos without a date, and 10% copies. Apple M5 Pro, macOS 27.4, release build, one run of each shape one after the other. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle: with the old shape, many times are longer than in the older tables below. So compare the two columns only with each other. The old shape is `CHIDORI_LIBRARY="undated=3 levels=5 names=short copies=0 folders=40000"`.

| Median | Old shape | Real shape |
|---|---:|---:|
| Checking the catalog | 1.5 s | 1.5 s |
| Checking the catalog, nothing cached | 11.7 s | 14.4 s |
| Copying it for a backup and checking the copy, nothing cached | 5.6 s | 5.2 s |
| **Reading all folders, alone** | 284 ms | **927 ms** |
| Reading all folders, during the check | 299 ms | 1,039 ms |
| Opening a folder, alone | 1.2 ms | 2.2 ms |
| Opening a folder, during the check | 1.1 ms | 2.0 ms |
| Changing the label of a folder, alone and during the check | 0.1 ms | 0.1 ms |

- **The check still slows nothing down** that the user waits for: 0.1 seconds for all folders.
- **Reading all folders takes three times as long,** with or without the check, and each launch does that. Their paths are longer and have more parts, which are all checked and compared again when they are read (`RelativePath`). Which part of it takes the time wasn't measured.
