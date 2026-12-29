# Event log

What the event log costs ([#1150](https://github.com/chidori-photo/chidori/issues/1150), [decision 0030](../decisions/0030-event-log.md)). All numbers are from an Apple M5 Pro with macOS 27.4, a release build and made-up data in a temporary folder on the SSD.

## Labeling many photos

Measured on 2026-12-29 with `CHIDORI_LABELS_ONLY=1 CHIDORI_NO_THUMBNAILS=1 just bench-loaded-items`, and with `CHIDORI_NO_EVENT_LOG=1` in addition for the runs without the log. Until the catalog and the window have the change, median of three changes to 100,000 photos in each run:

| Run | Label, without the log | Label, with it | Rating, without | Rating, with it |
|---|---:|---:|---:|---:|
| 1 (with the log first) | 1.65 s | 1.77 s | 0.88 s | 0.88 s |
| 2 | 1.49 s | 1.51 s | 0.78 s | 0.78 s |
| 3 | 1.46 s | 1.45 s | 0.76 s | 0.81 s |

The runs differ more from each other than with and without the log. The first pair looked slower with it, so there are two more, one after the other. With 10,000 photos: 171 ms without and 175 ms with it.

Without `CHIDORI_NO_THUMBNAILS`, this benchmark has ended with an error since a label only goes to the photo that I see ([#1149](https://github.com/chidori-photo/chidori/pull/1149)): its thumbnails are of files that aren't there, so chidori refuses the label.

## The window with a full log

Measured on 2026-12-29 with `CHIDORI_EVENT_LOG_ONLY=1 just bench-loaded-items`: 50,000 entries, which is the limit, in a file of 13 MB. From making the window until the first entries are in it, and until everything was looked through. Five runs each:

| | First entries, median / longest | All, median / longest | Found | Main thread busy at once |
|---|---:|---:|---:|---:|
| Open the window | 61 / 107 ms | 0.98 / 1.04 s | 50,000 | 57 ms |
| Search for a frequent text | 59 / 66 ms | 0.98 / 1.00 s | 49,899 | 40 ms |
| Search for what only the oldest entry has | 0.28 / 0.29 s | the same | 1 | 22 ms |
| Search for something that isn't there | 0.28 / 0.30 s | the same | 0 | 31 ms |
| Warnings and errors | 67 / 68 ms | the same | 100 | 36 ms |
| Search, category, time and folder together | 55 / 65 ms | 0.19 / 0.20 s | 1,109 | 40 ms |

Making the texts takes most of the time. Before several threads shared that, the search for the oldest entry took 0.8 s.
