# Labels while an index job changes many folders

How long a label waits while an index job is queued, starts, pauses, goes on, ends or is abandoned ([#903](https://github.com/nledford/chidori/issues/903), [decision 0017](../decisions/0017-folder-states-and-missing-files.md#9-an-index-job-changes-a-few-folders-at-a-time)). Measured on 2026-12-31 with `just bench-index-jobs`: release build, 48,000 made-up folders in [the shape of a real library](../../Tests/LibraryShape/LibraryShape.swift) with ten photos each, in a temporary folder. Apple M5 Pro, macOS 27.4, one run before and one after the change, right after each other. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle.

A thread changes the label of one photo again and again meanwhile. The goal is less than 100 ms for the longest of these changes. "Before" already has the quicker way to read all folders ([#1218](https://github.com/nledford/chidori/issues/1218)).

| | Longest wait before | Longest wait after | Takes before (median of 5) | Takes after |
|---|---:|---:|---:|---:|
| Queue a job for all folders | 1,308 ms | 39 ms | 1,246 ms | 1,261 ms |
| Start it | 564 ms | 6 ms | 552 ms | 298 ms |
| Pause it | 1,820 ms | 35 ms | 1,789 ms | 1,327 ms |
| Go on with it | 1,536 ms | 21 ms | 1,523 ms | 1,289 ms |
| End it | 561 ms | 8 ms | 547 ms | 269 ms |
| Give up on it | 1,814 ms | 20 ms | 1,653 ms | 1,370 ms |
| Queue an automatic job for all folders | 1,549 ms | 21 ms | 1,344 ms | 1,290 ms |
| Make way for the user's own job | 1,967 ms | 28 ms | 1,921 ms | 1,389 ms |
| Queue an automatic job for ten folders | 292 ms | 8 ms | 290 ms | 292 ms |
| Start that | 555 ms | 7 ms | 551 ms | 278 ms |
| Pause that | 580 ms | 6 ms | 564 ms | 290 ms |
| Go on with that | 549 ms | 6 ms | 536 ms | 281 ms |
| End that | 563 ms | 7 ms | 549 ms | 280 ms |
| Choose one folder and queue a job for it | 562 ms | 7 ms | 556 ms | 326 ms |

- **Before, everything was over 100 ms,** also for a job with ten folders. Each of these held the writer from its beginning to its end.
- **After, a label waits for one step** of 500 folders at most. In an earlier run, while other worktrees built and tested, the longest wait was 48 ms.
- **The steps don't make it slower,** although each is saved on its own: all folders are now read once instead of two or three times.
- **Ending a job, or starting one that was just queued, changes no folder.** All that is left there is reading and checking the folders, which holds up nobody.
- **Not measured:** indexing a library again in which all folders are `indexed`. Each folder is then saved twice, so it takes longer, but in the same steps.
