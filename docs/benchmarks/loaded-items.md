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
- **What is left:** after a refresh, AppKit reloads the grid and lays it out again. These times include decoding thumbnails on the main thread, which it no longer does ([below](#new-thumbnails)).
- **Not measured:** a real display, trackpad scrolling, and thumbnails from the NAS.

## Scrolling a screen at a time

Measured on 2026-12-28 for the first step of [#790](https://github.com/chidori-photo/chidori/issues/790), which moved the code about scrolling into `PlaceKeeper`: release build, 3,500,000 synthetic photos, 500 screens per run, 5 runs of each build in turns, with nothing else building, and with a temporary switch in the benchmark that leaves out all other steps. The times are main-thread CPU per screen, in ms. The median is that of the runs, each of which is the mean of the medians of its five parts.

| Build | Median | Lowest and highest run |
|---|---:|---:|
| Before, `cbfb7799` | 33.0 | 32.8 to 33.6 |
| After, `e973721d` | 32.9 | 32.7 to 33.2 |

- **As fast as before.** Single runs of the whole benchmark differed by up to a quarter, also in steps that the change doesn't touch. So compare builds only in turns.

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
- **Thumbnails:** a new order brings new photos into view, whose thumbnails were still decoded on the main thread ([below](#new-thumbnails)). Under heavier load, an earlier run had single blocks of up to 72 ms.
- **Not measured:** the catalog, which the made-up photos bypass. `just bench-shuffle-sessions` measures that.

## Selecting

Measured on 2026-12-23 with `CHIDORI_SELECTION_ONLY=1 just bench-loaded-items` for [#247](https://github.com/chidori-photo/chidori/issues/247): release build, synthetic photos, the grid and the filmstrip in a window off the screen, 5 runs each. The times are the longest that the main thread was busy at once, with the window's update, as median / longest in ms of CPU.

| Step | 10,000 photos | 1,000,000 photos |
|---|---:|---:|
| ⌘A | 9.3 / 13 | 35 / 39 |
| ⇧→ with all selected | 5.1 / 6.3 | 3.7 / 5.7 |
| Refresh with all selected | 20 / 21 | 58 / 60 |
| ⌘-click on the active photo | 8.4 / 8.9 | 8.4 / 10 |
| ⇧-click from the first to the last photo | 9.3 / 10 | 44 / 46 |
| Escape | 8.7 / 9.6 | 8.8 / 9.2 |

Measured again on 2026-12-24 at `97d7fe33`, after [#448](https://github.com/chidori-photo/chidori/issues/448) and [#449](https://github.com/chidori-photo/chidori/issues/449). The times now include what AppKit draws right before the main thread sleeps, so they aren't quite comparable.

| Step | 10,000 photos | 1,000,000 photos |
|---|---:|---:|
| ⇧-click from the first to the last photo | 4.1 / 4.4 | 33 / 65 |
| Escape | 3.3 / 3.9 | 6.8 / 11 |
| ⌘A | 2.7 / 5.1 | 17 / 45 |
| ⇧→ with all selected | 2.0 / 2.2 | 1.3 / 1.5 |
| Refresh with all selected | 11 / 12 | 37 / 75 |
| ⌘-click on the active photo | 3.8 / 4.4 | 3.9 / 14 |
| Subfolders off with all selected | 22 / 23 | 49 / 66 |

- **Why not `NSCollectionView`'s own selection:** in a debug build of a plain collection view with 1,000,000 items, its `selectAll` alone took 0.98 s, deselecting 0.93 s, and setting the selection again after a refresh 1.02 s. The grid and the filmstrip would each need that. With 10,000 items it was 6 ms.
- **Not measured:** saving the selection for the next launch, which happens off the main thread and only up to 1,000 photos.

A color label for all photos of a folder in a real, temporary catalog on the SSD, of which 512 were loaded (3 runs each). Meanwhile, another thread read 40 photos at a time, as scrolling does.

| Photos | Time until all have it, median / longest | Main thread busy at once | Longest read meanwhile |
|---:|---:|---:|---:|
| 10,000 | 451 / 460 ms | 10 ms | 1.2 ms |
| 100,000 | 4.6 / 4.7 s | 46 ms | 1.1 ms |

On 2026-12-24 at `97d7fe33`, 10,000 photos took 200 / 201 ms and 100,000 took 1.9 / 1.9 s. The main thread was busy for 11 and 33 ms at once, and the longest read meanwhile took 0.9 ms.

- **Browsing isn't blocked,** because reads don't wait for a write. Other writes do, such as those of an index job.
- **Not measured:** other writes at the same time.

## Dragging the filmstrip's edge

Measured on 2026-12-24 with `CHIDORI_FILMSTRIP_ONLY=1 just bench-loaded-items` for [#396](https://github.com/chidori-photo/chidori/issues/396): release build, synthetic photos, a window of 1440 by 900 points off the screen. The edge moved between 72 and 144 points and back by 3 points at a time, 240 steps in each run. The times are how long the main thread was busy for one step, with the window's update, as median / 95% / longest in ms of CPU. The second run went from the larger folder to the smaller one.

| Above the filmstrip | Photos | First run | Second run |
|---|---:|---:|---:|
| Grid | 10,000 | 9.4 / 12.0 / 13.1 | 6.2 / 9.1 / 10.5 |
| Loupe view | 10,000 | 8.4 / 11.2 / 14.9 | 6.0 / 8.8 / 9.4 |
| Grid | 1,000,000 | 4.4 / 5.0 / 5.6 | 6.7 / 9.1 / 13.0 |
| Loupe view | 1,000,000 | 3.9 / 4.5 / 5.1 | 6.2 / 8.9 / 10.1 |

- **The number of photos makes no difference:** the runs differ more from each other than the folders do, because `FilmstripLayout` works out each place from its number.
- **At 60 pictures a second there are 16.7 ms for each,** so no step was too long. At 120 there are 8.3, which some steps exceed.
- **Not measured:** what the window server and the display need.

## New thumbnails

Before [#140](https://github.com/chidori-photo/chidori/issues/140), decoding and drawing one thumbnail of 512 pixels took 0.9 ms on the main thread, or about 90 ms for a screen of 100 new ones. Now they are decoded on other threads, and the main thread only shows them.

`CHIDORI_THUMBNAILS_ONLY=1 just bench-loaded-items` scrolls through 100 screens of new photos. For each it measures how long the main thread is busy until the cells have drawn all thumbnails and Core Animation has committed them, altogether and at once. At the end it says how much memory the decoded pictures and the whole process take. The limit for the pictures is 512 MB (`ThumbnailsInMemory.byteLimit`).

- **Drawing doesn't scale:** in a window off the screen, the layer of a cell held the decoded picture itself, not a copy that AppKit drew. Scaling it is then up to the window server.
- **At once:** since this section, these times include what AppKit draws right before the main thread sleeps. In the tables above they could miss that part, so don't compare them.

Measured on 2026-12-24 at `97d7fe33`: 200,000 photos with 35 in view, over 100 screens, in ms of CPU as median / longest.

| Main thread busy for a screen | Altogether | At once |
|---|---:|---:|
| 35 new thumbnails | 47 / 80 | 14 / 28 |

- **Memory:** after 100 screens, 682 thumbnails were kept with 511 MB of pictures, just under the limit. The whole process took 1.0 GB.
- **No fair comparison** with the 0.9 ms per thumbnail from before: these times include everything that the grid does for a new screen.

### Badges

Measured on 2026-12-26 for [#757](https://github.com/chidori-photo/chidori/issues/757), as above, and also with `CHIDORI_KEYWORDS=1`, which gives every photo the badge for keywords. 9 runs of each kind in turn, 100 screens per run. The table has the median of the runs, and in parentheses the lowest and the highest.

| Main thread busy for a screen, in ms of CPU | Altogether, median | At once, median | At once, longest |
|---|---:|---:|---:|
| No photo has a badge | 45.1 (42.4–47.1) | 12.0 (11.4–13.3) | 19.0 (15.3–20.0) |
| All 35 have one | 46.0 (43.7–62.6) | 12.6 (11.9–14.0) | 18.7 (16.9–20.5) |

- **About 1 ms for a screen of 35 badges,** less than the runs differ from each other. One of the runs with badges was slower than all others (62.6 ms). It didn't happen again.
