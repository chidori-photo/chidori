# Photo counts of folders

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
