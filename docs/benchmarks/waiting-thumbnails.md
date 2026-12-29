# Benchmark record: thumbnails in view beside indexing

How long a window full of new thumbnails takes, with and without an index job beside it, and how many to make at once ([#901](https://github.com/chidori-photo/chidori/issues/901)). Measured on 2026-12-27 on the maintainer's Mac, which was busy with other builds and tests. **Nothing was read from the NAS.** The harness is `Benchmarks/WaitingThumbnailsBench`.

## Harness

Command: `just bench-waiting-thumbnails`. The production `ThumbnailService`, `NASReader` and `UserWaits` read from a made-up NAS. It serves all reads one after another in 13.3 ms each, and each takes 26.7 ms more for its round trips. So one read alone takes 40 ms and 16 at once get 75 a second, as [measured on the real one](index-reads.md). Reading and decoding only sleep, so a busy Mac hardly changes the times.

- **New order:** 100 other photos come into view at once, and 50 are loaded ahead.
- **Scrolling:** the same after two seconds of scrolling past 40 windows. Each one's requests are canceled after 50 ms, but reads that run go on.
- **Decoding** takes 50 ms, or 130 ms as on a busy Mac. In the running app, a third of the threads were decoding.
- **The time** is until the last photo in view has its thumbnail. Each number is the median of three rounds; a range is that of two runs of the harness.

**All of this was measured before the grace period.** Since later that day, indexing makes way for 200 ms longer than something is awaited ([decision 0016](../decisions/0016-nas-connection-checks.md)). Nothing was measured again. What the harness leaves out is [below](#not-measured).

**Index reads slept longer than meant here.** macOS puts off the timers of threads in the background, which was noticed only [later](fingerprint-reads.md#sleeping-in-the-background). So the made-up NAS was slower for index reads than for thumbnails. The harness has been corrected since, and these numbers weren't measured again.

## A new window

| Decoding | Way | | Alone | While indexing | Index reads started meanwhile |
|---|---|---|---:|---:|---:|
| 50 ms | New order | Before | 1.42 s | 4.13 s | 212 |
| | | Now | 1.42 s | 1.50 to 1.53 s | 0 |
| | Scrolling | Before | 1.53 s | 4.48 s | 222 |
| | | Now | 1.64 to 1.65 s | 1.87 s | 0 to 1 |
| 130 ms | New order | Before | 2.34 s | 4.66 s | 249 |
| | | Now | 1.50 s | 1.62 to 1.64 s | 0 to 1 |
| | Scrolling | Before | 2.41 s | 5.22 s | 281 |
| | | Now | 1.65 s | 1.88 to 1.89 s | 1 to 2 |

"Before" is the code before #901, from one run. The index reads are counted from the moment the new window is asked for, so those that start while scrolling aren't among them. These numbers hold for the harness only: in the app of that time, up to 16 more could start before each window ([why](#not-measured)).

- **The goal was two seconds,** with and without indexing. It is met in all cases here.
- **Indexing cost most,** two to three seconds. What still runs from scrolling cost 0.1 s before, and 0.35 to 0.6 s together with indexing. Now it is 0.15 to 0.4 s: up to 24 reads can still run then, instead of 16.
- **On the way, photos loaded ahead could take all places** without being able to start, while 16 canceled reads had all threads. Those in view then waited behind them. That can't happen anymore, because a place and a thread are now given at the same moment. A test shows it, because here it is too rare to change the time.

## How many at once

A thumbnail holds its place while it is decoded, because ImageIO reads and decodes in one call. All of these make way, with 130 ms to decode:

| Setting | New order, alone | New order, indexing | Scrolling, alone | Scrolling, indexing |
|---|---:|---:|---:|---:|
| 8 places, 16 threads | 2.34 to 2.38 s | 2.52 s | 2.41 to 2.42 s | 2.64 to 2.66 s |
| The same, decoding on threads of its own | 1.82 to 1.83 s | 1.95 to 1.98 s | 2.00 s | 2.19 to 2.22 s |
| 12 places, 20 threads | 1.65 s | 1.79 s | 1.74 to 1.75 s | 2.02 s |
| 16 places, 16 threads | 1.49 to 1.50 s | 1.62 to 1.63 s | 1.53 to 1.54 s | 1.78 to 1.79 s |
| **16 places, 24 threads** | 1.50 s | 1.62 to 1.64 s | 1.65 s | 1.88 to 1.89 s |

With 50 ms to decode, all of them take the same time within 0.15 s, because the connection is the limit.

- **More places beat giving the place back.** That would also need the whole file in memory first, and a second way for videos, which ffmpeg reads by itself.
- **16 threads would be 0.1 s faster than 24 after scrolling,** because fewer canceled reads go on. But then 16 canceled reads of a NAS that stopped answering would leave no thread for what is in view.

Real decoding, 64 thumbnails from one made-up file on the Mac's own disk, five runs:

| Photo | 8 at once | 12 at once | 16 at once | More memory with 16 |
|---|---:|---:|---:|---:|
| 12 megapixels, JPEG | 0.18 to 0.58 s | 0.14 to 0.49 s | 0.10 to 0.42 s | 45 to 70 MB |
| 12 megapixels, HEIC | 1.84 to 2.53 s | 1.80 to 2.42 s | 2.06 to 2.38 s | 27 to 33 MB |
| 48 megapixels, JPEG | 0.55 to 2.25 s | 0.42 to 1.73 s | 0.31 to 1.47 s | 49 to 63 MB |
| 48 megapixels, HEIC | 2.24 to 2.96 s | 2.25 to 3.02 s | 2.33 to 3.87 s | 57 to 70 MB |

The memory is what macOS counts for the process. What the decoder for HEIC uses outside of it isn't known. HEIC photos without a small picture inside are decoded at about 17 to 36 a second, however many at once. A window full of those takes longer than two seconds, whatever the NAS does.

## What indexing keeps

The user goes to another 100 photos every 0.5 s for 20 s, so that something is awaited nearly all the time:

| | Index reads a second |
|---|---:|
| Before | 44 |
| Now, in four runs | 3.1 to 3.9 |

In the harness, the requests of two windows overlap by 20 ms, so something really is awaited all the time. In the app it wasn't then, so indexing could get more than this ([why](#not-measured)).

Each read makes way for two seconds at most, then goes ahead, one at a time. That is about a twentieth of what indexing gets when nobody waits (75). Work that reads one file after another gets one every two seconds, and so does a check that otherwise reads 8 at once ([fingerprint-reads.md](fingerprint-reads.md)).

## Not measured

- **The moment between two windows in the app.** The harness asks `ThumbnailService` directly. In the app, the service learns that the old thumbnails are given up before it is asked for the new ones: the details of their photos may have to be read from the catalog first, and chidori always looks into the cache. When this was measured, nothing counted as awaited in between, and all index reads that were held up, up to 16, started. A test with the real grid shows that (`LoadingThumbnailsTests`), but not how often it happened or what it cost. The grace period of 200 ms is meant to cover that moment. How long it really is, on the real catalog and on a busy Mac, wasn't measured either.
- **What the grace period costs indexing.** Its reads start up to 200 ms later whenever the user has all thumbnails.
- **The photo in Loupe view.** The harness loads only thumbnails.
- **The real NAS and the running app.** The maintainer tries that in the folder where it was found ([#145](https://github.com/chidori-photo/chidori/issues/145)).
- **What a thumbnail costs the connection.** The made-up NAS takes as long for one as for an index read. A thumbnail without a small picture in its file needs more of the file.
- **The priority of the threads of indexing.** It was `.utility` here and is the usual one since December 28, 2026, which [makes them several times faster on the real NAS](fingerprint-reads.md#the-priority-of-the-reads). Only sleeping can't show that.
