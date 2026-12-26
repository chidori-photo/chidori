# Checking the catalog for damage

How long SQLite takes to check the catalog itself for damage (`PRAGMA quick_check(1)`, as for the copy in a backup), and whether that holds up the first folders after a launch ([#666](https://github.com/chidori-photo/chidori/issues/666)). Measured on 2026-12-25 with `just bench-catalog-check`: release build, the production catalog and check, 3,500,000 made-up photos in 40,000 folders (1,427 MB) in a temporary folder, which is removed afterwards. Apple M5 Pro, macOS 27.4. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle.

The check slows nothing down that the user waits for, so chidori makes it right after each launch.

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
