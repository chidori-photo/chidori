# Time of the window tests

Where the time of `ChidoriAppTests` goes, and what was done about it ([#763](https://github.com/chidori-photo/chidori/issues/763)). Measured on 2026-12-26 on an Apple M5 Pro with macOS 27.4, debug build, with `just test --filter '^ChidoriAppTests\.'` or the same command around temporary timers. Other builds and tests ran on the Mac during the runs before the change, and fewer during the one after it. So compare single causes rather than the totals.

| Run | Load of the Mac | Tests | Seconds |
|---|---|---:|---:|
| Before, from the audit in #760 | busy | 1,731 | 604 |
| Before, with timers | 16 to 22 | 1,769 | 787 |
| Before, with timers | 11 to 40 | 1,769 | 811 |
| After | 6 to 14 | 1,769 | 474 |

For the first minute, tests that open no window run beside the window tests. After that, over 620 tests of `WindowTests` run one after another, so their durations can be added up.

## Causes

Seconds in each run, in the order of the table above:

| Cause | Before | After |
|---|---:|---:|
| Making up to 2,000 one-color thumbnails pixel by pixel, in two tests | 74, 60, 73 | 4 |
| Two random tests with 40 windows; a merge now runs 9 | 63, 81, 79 | 12 |
| Waiting for a window to rest in which a motion was slowed down 10,000 times, in two tests | 2, 8, 90 | 1 |
| Converting the color of every pixel, in two tests | 11, 13, 22 | 5 |
| Waiting 5 seconds, twice, until the app reads the folder tree again, in one test | not there yet, 10, 10 | 0.1 |
| Waiting 2 seconds, three times, for a locked thumbnail index, in one test | 6, 6, 6 | 6 |
| 596 other window tests that all four runs have | 401, 538, 470 | 379 |

- **The motion** took a different time in each run, because the wait ended only when two looks at the window happened to be the same. One test needed 57,709 looks.
- **The locked index** stays: the 2 seconds are part of the app (`ThumbnailCacheDatabase`), and tests can't change them.

## What remains

The other tests are even: 0.6 seconds on average, and only one takes more than 10 (`nothingInTheToolbarOverlapsOrMovesTheLabel`, 17). Most of that is SwiftUI and AppKit at work on the main thread.

- **Opening a window** takes 0.13 to 0.15 seconds of main thread time on a free core, and the tests opened about 1,000 of them. Without accessibility, the toolbar's bridge or the limits of the window's size it is at most 5% faster. With one wait for rest instead of two it is 2% faster, and with a deferred window 7%.
- **Waiting** is not the problem. In 787 seconds, the main thread worked for 573. In samples of it, less than 3% was a run loop with nothing to do, and 11% were questions to macOS, mostly to the window server. A look at a window at rest takes 0.03 ms.
- **Closed windows** are let go: 8 of 1,000 were left at the end, and the last ones opened as fast as the first.
- **The app** does nothing needlessly slow in these tests. None of its own functions was in more than 1.5% of the samples.

So no single cause is left that would bring one process near three minutes.

## Several processes

`just test` runs the tests of the other targets in one process and those of the app in several, all at once ([docs/CI.md](../CI.md#several-processes)). The same 1,770 app tests and 1,779 others, measured in turn on the same day while other sessions used the Mac, without the time that a run waited for a build slot:

| Processes for the app, in the order measured | Longest process | Load of the Mac at the end |
|---|---:|---:|
| Four | 163 s | 18 |
| Three | 167 s | 9 |
| Four | 133 s | 12 |
| Three | 213 s | 34 |

- **In the two runs in the middle,** when the Mac was quietest, `just test` took 174 s with three and 139 s with four, building included. So four are worth it: at least 20 s was the condition.
- **Earlier runs with other lists** took 195 to 269 s with three and 196 to 279 s with four. There, one process with four took about 70 s longer than the others.
- **More processes make each test slower.** In the same two runs, the app's processes together took 490 s with three and 520 s with four, against 474 s for one process alone.
- **The lists** in `scripts/run-tests.sh` come from the seconds that each file took. In the last two runs, the four processes for the app ended within 7 s of each other.
