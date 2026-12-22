# Progress update benchmark record

Whether watching a running index job slows down the window (#107) or the job itself (#123). Measured on 2026-12-22 on an Apple M5 Pro with macOS 27.4, release build. Everything is synthetic. The harness is `Benchmarks/ProgressBench`.

## Harness

Command: `just bench-progress`. It takes about three minutes.

- A temporary catalog with 60,041 folders in three levels, and no media items except those the job adds. The file system and the photo reader only wait; nothing is read from a NAS.
- **Polls:** `AppModel.loadLibrary`, as called while a job runs, with a queued job and nothing changed.
- **Single tree updates:** `OutlineTreeController.setNodes` and the layout after it, in a window that is outside every screen. Median of three.
- **Index run:** the real indexer, with 200 ms per folder listing and 57 photos of 50 ms each, 16 at once. Six runs of 30 folders with the app's polling and six without, in turn.
- **Main thread:** the real folder list view in a window while a job for the whole library runs for 25 seconds, including its start and its end. Another thread asks the main thread to answer every millisecond; the slowest answer is the longest block. The job indexes over 100 folders per second, far more than from a NAS, so every tree update has hundreds of changes.

With everything expanded, the window first lists the 40 folders below the root, as if the user had expanded them (#158). The benchmark waits for that, because it isn't part of indexing. The marks and triangles that #158 added to the tree changed the results by less than the runs differ: the longest blocks were 40.9 and 41.7 ms.

Selecting several folders and indexing them from the tree (#158) was measured once. All targets are met, with longest blocks of 39.8 and 42.0 ms. Some single tree updates took longer than in the table: all folders changed 39.0 and 41.2 ms, a branch removed with everything expanded 19.5 ms, and the reload with everything expanded 283.0 ms. One run doesn't show whether that is more than chance. The window in the benchmark holds only the tree, so the status bar and the Library menu aren't measured.

`CHIDORI_PROGRESS_FOLDERS`, `CHIDORI_PROGRESS_SECONDS`, `CHIDORI_PROGRESS_ROUNDS` and `CHIDORI_PROGRESS_ROUND_FOLDERS` change the sizes. The benchmark fails if a target is missed.

## Results

"Before" is the code before #107 and #123 were fixed (194e2f0, a commit of the branch for #187, without #193's progress counts), measured with the same harness, but with four index runs each.

| Measurement | Target | Before | After |
|---|---:|---:|---:|
| Longest main thread block, root folder expanded | 100 ms | 108.7 ms | **39.7 ms** |
| Longest main thread block, all 60,041 rows expanded | 100 ms | 339.9 ms | **36.5 ms** |
| Poll without changes, median | | 276.8 ms | 10.7 ms |
| Poll without changes, slowest of 100 | 50 ms | 318.3 ms | **13.9 ms** |
| Indexing slowed down by polling | 5% | 0.2% | **-0.2%** |
| Poll that reads the folder list, median | | 680.9 ms | 438.7 ms |

| Single tree update | Before, one branch expanded | After | Before, everything expanded | After |
|---|---:|---:|---:|---:|
| One folder changed | 77.1 ms | 0.4 ms | 246.3 ms | 0.5 ms |
| All folders changed | 79.1 ms | 34.2 ms | 247.0 ms | 34.1 ms |
| 10 folders added to one | 84.1 ms | 7.2 ms | 247.6 ms | 5.6 ms |
| 10,000 folders added to one | 93.0 ms | 22.3 ms | 263.4 ms | 21.9 ms |
| One folder added to each of 1,200 | 86.8 ms | 39.7 ms | 252.1 ms | 107.8 ms |
| One folder with subfolders removed | 58.5 ms | 6.5 ms | 252.0 ms | 12.9 ms |
| Folders in another order (reload) | 62.1 ms | 55.6 ms | 261.1 ms | 250.3 ms |

## Conclusions

- All targets are met.
- **Polling no longer slowed down indexing before this change either.** The 23% in #123 was measured with a single database connection. The catalog has since got a connection pool, so reads don't hold up the indexer's writes. Both differences measured here are smaller than the differences between runs.
- **Two updates still take more than 100 ms, but only with everything expanded, and not while a job runs.** Adding a folder to 1,200 others at once would need 240 such folders per second. A reload happens when folders change their order. Theirs comes from their canonical paths, which never change.
- Reading the folder list takes about 0.4 seconds, but not on the main thread. While a job runs, it happens at most every five seconds.
