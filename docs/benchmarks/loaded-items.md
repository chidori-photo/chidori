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
