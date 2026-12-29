# 0022: Photos in subfolders, in every sort order

- **Status:** Accepted — 2026-12-24. Built, and measured in [shuffle.md](../benchmarks/shuffle.md). Amended 2026-12-29: SQLite compares a number for each folder instead of its path (section 3).
- **Date:** 2026-12-24
- **Decides:** how photos of several folders are sorted together, where that order comes from, and how it stays up to date. Replaces section 8 of [decision 0019](0019-shuffle-strategies.md#8-subfolders-belong-to-the-shuffle-settings).

## Context

- Only random order could show the photos of all subfolders. Filename and date order showed the folder's own photos, because sorting across folders seemed to need rules and indexes of its own.
- The maintainer wants to see everything below a folder in any order ([#412](https://github.com/chidori-photo/chidori/issues/412)).
- Each sort order has an index that begins with the folder. It gives the order of one folder without sorting, but not that of several.

## Decision

### 1. One switch for the whole app

"Show Photos in Subfolders" counts for every folder and every sort order, and is remembered. When it is on, the photos of the folder and of everything below it are mixed in one order, never folder by folder.

It is stored apart from the shuffle settings, which lose their own choice.

- **A shuffle that balances folders or follows the folder tree turns the switch on** when it is chosen, in the menu or in the shuffle settings, which both say so before. That follows from its configuration alone. It never turns the switch off, and other shuffles leave it alone, such as balancing by capture year.
- **Choosing what is balanced counts as choosing the shuffle:** it shuffles at once, also while the photos are sorted. If it only counted from the next shuffle on, choosing random order later would balance folders with the switch off.
- **The switch can be turned off while such a shuffle is shown.** All photos are in one group then, and the result is like a uniform shuffle. Choosing the strategy again turns it on again; choosing random order doesn't.
- **A shuffle that is given up before its order is there** doesn't leave the switch on. If the user turned it on, it counts for whatever is chosen next.
- **The first start** with the version that has the switch takes over the old choice if the photos were in random order, and otherwise starts with the switch off. The answer is saved at once, so that another sort order can't change it later. Old settings are read without that choice.
- **The place stays.** Turning the switch on or off changes which photos are shown, not where the user is. So the active photo stays at its height if it is in view, or else the topmost one. Another sort order goes to the active photo, as before.
- **If the first order after launch is canceled or fails,** there is no view to go back to. The folder then shows only its own photos until the app quits, and what is saved stays.

### 2. The order

| Sort order | Compared in this order |
|---|---|
| Filename | Canonical name, the folder's canonical path, item ID |
| Capture date | Newest first and no date last, then as for filename |
| Date added | Newest first, then as for filename |

**Amended 2026-12-25:** Date Modified is a fourth stored sort order, compared newest file first with the same tie-breakers and its own folder index ([decision 0024](0024-date-modified-sort.md)). The rest of this table stands.

- **In a single folder this is the order from before,** because all its photos have the same folder path.
- **The folder's path is compared on its own,** not as part of the photo's path. A space, `!` and `-` come before `/`, so whole paths would put "Trip 2" before "Trip".
- **Missing photos stay in their places,** as in a sorted folder before. Only a shuffle puts them at the end.
- `FolderSort` in the domain is the reference. SQLite sorts the same way, because it compares text byte by byte, and canonical names are in one Unicode form (NFC). A contract test compares both with generated folders.

### 3. SQLite sorts, without a new index

Measured on 2026-12-24 in a spike with Python and SQLite, with synthetic photos in 50,000 folders. The numbers led to the decision and come from that spike. The real code is faster: 1.4 to 1.8 seconds for 3,500,000 photos and 39 to 48 ms for 134,400 ([shuffle.md](../benchmarks/shuffle.md)). With the long folder names of a real library, it was [3.8 to 4.7 seconds](../benchmarks/shuffle.md#with-the-shape-of-a-real-library), and is [1.5 to 1.9](../benchmarks/shuffle.md#a-number-for-each-folder) since the folders have numbers, both measured on 2026-12-29.

| Photos below the open folder | Read and sorted, no new index | With an index over the whole library |
|---|---:|---:|
| 37,700 of 1,000,000 | 12–14 ms | 33 ms |
| 131,950 of 3,500,000 | 92–97 ms | 164–251 ms |
| 1,000,000 | 636–700 ms | 282 ms |
| 3,500,000 | 2.9–3.1 s | 1.7–2.1 s |

Two such indexes add about 213 MB with 3,500,000 photos. They only help near the top of the library, and even there the user has to wait. So there is no new index and no migration, and an order that takes long shows its progress with Cancel, as shuffling does.

**Amended 2026-12-29 ([#1127](https://github.com/chidori-photo/chidori/issues/1127)):** each sort first numbers the folders in the order of their paths, and then compares the numbers. No two folders have the same path, so this is the order of [section 2](#2-the-order). SQLite puts whatever it sorts by into the entry of every photo, and wrote 3.3 GB of paths into temporary files that way. The numbers are part of the query and are never stored, so no change of a folder can make them wrong. A smart collection numbers all folders, because nobody knows before which ones it needs.

SQLite has no first row before it has sorted all of them. Checking for a cancellation between two rows, as a shuffle does, would come too late. GRDB's asynchronous `read` interrupts SQLite when the task is canceled, as for [the filter](0021-keywords-in-the-catalog.md#9-filtering-the-open-view).

Sorting happens inside the read, so for up to a few seconds SQLite can't tidy up its write-ahead log. Writing goes on meanwhile.

### 4. Ordering sessions keep sorted orders too

`OrderingSessions` ([decision 0019, section 6](0019-shuffle-strategies.md#6-ordering-sessions)) already has the rules about time: the newest request counts, one order is worked out at a time, a refresh waits for a start, and results are numbered. A session now has one of two kinds of order:

- **shuffled:** a configuration and a seed, as before, or
- **sorted:** a stored sort order. It has no seed and nothing to balance.

Starting a sorted session gives up a reshuffle that isn't complete, because the user chose something else than a random order.

| Refresh | Shuffled | Sorted |
|---|---|---|
| While photos are being indexed | New items follow at the end | If there are new items, everything is read and sorted again, but only after a pause |
| After changes | Items come and leave, the others keep their places | Read and sorted again. An item whose date or name changed moves |
| When indexing ends | Balanced again if indexing added more than half of the items | As after changes |

- **The pause is ten times as long as the last sorting took,** counted from its end. Progress is polled every 400 ms, and sorting the whole library that often would keep the disk and the processor busy all the time. This way it is at most about a tenth of the time. One slow sorting, such as the first after launch, makes for one long pause; the next one is as short as usual again. Small folders are sorted in a few milliseconds, so there nobody notices the pause.
- **A skipped refresh loses nothing.** The session goes on counting the items as new, so the next refresh finds them again. After changes and when indexing ends there is no pause.
- **The same items in the same order aren't a change,** so the grid isn't updated. Comparing two arrays is enough for that; no set of millions of IDs is made.
- The highest ID in the catalog is read together with the items. Otherwise an item added between two reads would be neither among them nor new.

### 5. A folder on its own stays as it is

With the switch off, a sorted folder is still read by `GetFolderContentsPage` and not by an ordering session. Sessions can do it too, but moving that path is a separate change.

### 6. The app shows both kinds of order in one way

What the app had for random orders works for sorted ones too: progress with Cancel, and nothing changes until the order is there. A choice is one value (`OrderChoice`): the sort order, the shuffle settings and the switch. It counts, and is saved, together with its photos, so no view ever has one without the others.

Opening a folder and sorting one on its own go through the same request (`PendingOrder`, `showOrder`), although no session works those out ([#420](https://github.com/chidori-photo/chidori/issues/420)). The newest one counts, whichever kind it is. Only the folder tree shows the requested folder at once.

## What this gives up

- **While photos are being indexed, a sorted view of a huge folder lags behind,** by up to about half a minute for the whole library.
- **During indexing, a photo that moved or got another date** is only noticed together with new photos, or when indexing ends.

## Alternatives not chosen

- **An index over the whole library for each order.** Slower for all but the largest folders, 213 MB more, and every write has to update it.
- **Folder by folder, each sorted on its own.** Needs no sorting, but photos of one day in two folders would be far apart. The maintainer wants one order.
- **Merging the sorted folders in Swift.** The index gives each folder's photos in order, but there can be 50,000 folders, and it would be a second implementation of the order.
- **Sorting in Swift.** Millions of names would have to be read into memory first.
- **A second mechanism next to `OrderingSessions`.** It would need the same rules about overlapping requests, and rules for switching between the two.
- **Inserting new photos into the shown order.** Finding their places needs the names and dates of the others, which a session doesn't keep.
- **The choice stays in the shuffle settings.** Then the other orders would need one of their own, and changing the order could change which photos are shown.
