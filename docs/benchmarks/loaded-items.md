# Scrolling large folders

Measured on 2026-12-22 with `just bench-loaded-items` for [#137](https://github.com/chidori-photo/chidori/issues/137): release build, synthetic photos, and the real folder view in a window off the screen. The Mac was busy with other work, so the times are main-thread CPU, as median / longest in ms.

| Step | 200,000 photos, 190,512 loaded | 3,500,000 photos, 200,000 loaded | 3,500,000 photos, 5,000 loaded (default) |
|---|---:|---:|---:|
| Load one page of 40 items | 0.12 / 0.14 | 0.20 / 0.26 | 0.19 / 0.22 |
| 40 cell requests | 0.02 / 0.04 | 0.02 / 0.04 | 0.02 / 0.03 |
| Update grid and filmstrip | 0.09 / 0.11 | 0.09 / 0.11 | 0.09 / 0.13 |
| Window follows a page (SwiftUI, layout, drawing) | 1.7 / 2.1 | 1.7 / 2.2 | 1.7 / 1.9 |
| Compare after a refresh | 0.30 / 0.32 | 0.35 / 1.14 | 0.25 / 1.09 |
| Same, with the last photo selected | 0.37 / 0.40 | 1.25 / 1.58 | 1.10 / 1.35 |
| Window follows a refresh | 10 / 11 | 38 / 41 | 37 / 37 |

- **Target met:** a page, a view update and a comparison each stay under 5 ms with 200,000 items loaded. Before, a review measured 796 ms for a page and 8.2 s for a comparison.
- **What is left:** after a refresh, AppKit reloads the grid and lays it out again. Decoding thumbnails on the main thread is [#140](https://github.com/chidori-photo/chidori/issues/140).
- **Not measured:** a real display, trackpad scrolling, and thumbnails from the NAS.

## Random order

Measured on 2026-12-22 with `CHIDORI_RANDOM_ORDER_ONLY=1 CHIDORI_LOADED_ITEMS_COUNTS=1000000 just bench-loaded-items`: release build, 1,000,000 synthetic photos in 1,000 folders, the last photo selected, 5 runs each. The Mac was busy with other work. The times are the longest that the main thread was busy at once, as median / longest in ms of CPU.

| Step | Model alone | With the window | With the window, no thumbnails |
|---|---:|---:|---:|
| Switch to random order | 0.3 / 0.9 | 18 / 22 | 18 / 20 |
| Switch back to filename | 0.4 / 0.4 | 17 / 17 | 23 / 24 |
| Other settings, balanced by folder | 0.4 / 0.4 | 31 / 42 | 19 / 20 |
| Other settings, uniform | 0.4 / 0.6 | 30 / 40 | 21 / 23 |
| Reshuffle | 0.4 / 0.6 | 22 / 33 | 19 / 21 |
| Poll while indexing, nothing new | 0.0 / 0.0 | 0.0 / 0.2 | 0.0 / 0.4 |
| Poll while indexing, 200 new photos | 0.1 / 0.1 | 13 / 15 | 14 / 18 |
| Indexing ends, 200 new photos | 0.1 / 0.2 | 27 / 44 | 13 / 14 |
| After a rescan, 200 new photos | 0.1 / 0.1 | 14 / 15 | 15 / 16 |

- **Target met:** the model needs less than 1 ms, however long an order takes to work out. The rest is AppKit laying out the grid again.
- **Thumbnails:** a new order brings new photos into view, whose thumbnails are decoded on the main thread ([#140](https://github.com/chidori-photo/chidori/issues/140)). Under heavier load, an earlier run had single blocks of up to 72 ms.
- **Not measured:** the catalog, which the made-up photos bypass. `just bench-shuffle-sessions` measures that.

## Selecting

Measured on 2026-12-23 with `CHIDORI_SELECTION_ONLY=1 just bench-loaded-items` for [#247](https://github.com/chidori-photo/chidori/issues/247): release build, synthetic photos, the grid and the filmstrip in a window off the screen, 5 runs each. The times are the longest that the main thread was busy at once, with the window's update, as median / longest in ms of CPU.

| Step | 10,000 photos | 1,000,000 photos |
|---|---:|---:|
| ⌘A | 9.9 / 10.1 | 33 / 38 |
| ⇧→ with all selected | 4.6 / 5.4 | 4.3 / 6.0 |
| Refresh with all selected | 17 / 19 | 54 / 62 |
| ⌘-click on the active photo | 6.7 / 7.3 | 10 / 12 |
| ⇧-click from the first to the last photo | 6.9 / 7.9 | 49 / 51 |
| Escape | 8.0 / 8.5 | 9.0 / 9.0 |

- **Why not `NSCollectionView`'s own selection:** in a debug build of a plain collection view with 1,000,000 items, its `selectAll` alone took 0.98 s, deselecting 0.93 s, and setting the selection again after a refresh 1.02 s. The grid and the filmstrip would each need that. With 10,000 items it was 6 ms.
- **Not measured:** saving the selection, which happens off the main thread and only up to 1,000 photos.
