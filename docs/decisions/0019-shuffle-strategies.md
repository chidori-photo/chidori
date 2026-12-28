# 0019: Shuffle strategies and ordering sessions

- **Status:** Accepted — 2026-12-22. Amended 2026-12-24: one seed for the whole app instead of one per folder (section 6). Amended 2026-12-28: each launch makes a new one, and it isn't saved anymore (section 6). The browser uses it; what is left is in the [plan](../plans/shuffle.md).
- **Date:** 2026-12-22
- **Decides:** how random order can balance groups of photos, how an order is reproduced, and when it changes. Replaces the stored random order of [decision 0008](0008-random-order.md).

## Context

- The browser shows the items directly in one folder. Grouping by folder needs a population that spans folders.
- The catalog knows each item's folder, capture date, color label and kind. It has no keywords, ratings, collections or camera data.
- An open folder is read again every 400 ms while it is being indexed.
- Every item had a stored random key. Reshuffling rewrote the key of every item in the folder, which doesn't scale to a view of the whole library.

## Decision

### 1. Four separate questions

| Question | Answered by |
|---|---|
| Which items? | The population: the items the catalog has in a folder, or in the folder and everything below it |
| Grouped how? | The grouping criterion |
| Ordered how? | The shuffle strategy |
| Until when? | The ordering session |

The strategies are pure functions in `ChidoriDomain`. They receive item IDs and a group for each, and know nothing about folders, the catalog or the browser. The input names the criterion its groups were made for, and a configuration with another one is refused. The input of a uniform shuffle has no groups.

**Missing items** aren't shuffled in; an item counts as missing if it or its folder is. They follow at the end, shuffled among themselves, so that a renamed folder's old entries don't fill the first screen with empty tiles.

### 2. Strategies

`N` is the number of items, `G` the number of groups and `D` the depth of the hierarchy.

| Strategy | What it does | Time |
|---|---|---|
| Uniform (default) | Fisher–Yates; with an ideal random source, every order is equally likely | O(N) |
| Stratified | Rounds: one random item from every group that isn't exhausted, with the groups in a new random order each round | O(N) |
| Weighted | Picks a group with weight `remaining ^ (1 - strength)`, then one of its items at random | O(N log G) |
| Distributed | Spreads each group over the whole order | O(N log N) |
| Hierarchical | Stratified at every level of a folder tree | O(N · D) |

All need O(N + G) memory. The times for stratified and hierarchical hold because an exhausted group leaves the list that is shuffled for each round. Sorting the input first (section 5) adds O(N log N) and often takes longer than the shuffle. Both can be canceled.

- **Equal early representation isn't equal probability.** Stratified guarantees one item per group and round. Weighted with strength 1 only gives every group the same chance at each pick. Distributed guarantees neither: it spaces the photos of a group evenly, but a large group still has the same expected share of every part of the order as with uniform, and a small one may first appear late. The app says so.
- **Weighted:** weights are integers, because sums of fractions drift after many changes. At every strength, the weight is the formula in units of 2⁻²⁰: multiplied by 2²⁰ and rounded. So strength 0 is exactly the remaining count times 2²⁰, which is as likely to give any order as uniform, and strength 1 is 2²⁰ for every group, which comes close to stratified. The unit doesn't change the chances, but it does change which order a seed gives. An exhausted group weighs 0. A Fenwick tree holds the weights, so a pick doesn't visit every group.
- **Distributed:** item `k` of a group with `n` items, already shuffled, gets the position `(k + u) / n`, with `u` random in `0..<1` and drawn again for each item. Sorting by position gives the order; ties go by the group's place in canonical order, then by `k`. On this scale any two neighbors in a group are less than `2 / n` apart, and no stretch of length `1 / n` holds more than two. The place in the final order differs from that scale by less than the number of groups, so gaps there can be longer than `2 / n`.
- **Hierarchical:** the branches of a folder are its subfolders plus, if it has any, its own items as one more branch. Each level runs its own rounds over the branches that aren't exhausted. Branches without eligible items don't take part. The tree starts at the open folder, and in a smart collection at the root folder.

### 3. Grouping criteria

| Criterion | Groups | Without a value |
|---|---|---|
| Folder | Each folder on its own, or each top-level branch below the open folder | Can't happen |
| Capture year, month or day | From the local capture time | "No date" |
| Color label | The five labels | "No label" |
| Kind | Photo, video, unsupported | Can't happen |

Items without a value form a group of their own, so they are never left out. Hierarchical shuffle always uses the folder tree. For the top-level grouping, the open folder's own items are one group.

Ratings, keywords, collections and camera data are added with the features that bring them. A new criterion supplies a group per item and changes no strategy.

**Overlapping groups.** Folder, date, label and kind each give an item exactly one group. Keywords and collections won't. The rule for them is **exclusive assignment**: an item with several groups counts for one of them, chosen at random from the seed, so that no group is favored by its place in a list. Only that group counts the item, so an overlapping group may look underrepresented.

### 4. Limit on runs

An optional limit prefers no more than `L` consecutive items from the same group. For a hierarchical shuffle, that is the item's own folder.

- `m` is the number of items left in the largest remaining group, `r` the number in all others.
- **While the limit can be held** (`m ≤ L · (r + 1)`), each pick takes the first item in the strategy's order whose group may continue, but one of the largest group if `m > L · r`. Otherwise the others would be used up early and the order would end in one long run. A limit that can be held at the start holds to the end.
- **When it can't,** runs are only capped at `⌈m / (r + 1)⌉`, recalculated at every pick. Nothing is moved forward, because that would undo the strategy's balance from the first photo on.
- So the limit has no effect where a strategy leaves one large group for the end, as stratified does with 1,000, 100, 10 and 2 items. In rare cases a run gets somewhat longer than without a limit.
- **What it costs:** a limit that can only just be held lets the large group fill nearly all places from the start, because the photos of the others are needed until the end to interrupt it. With groups of 9,000 and 1,000 photos and a limit of 10, Stratified and Weighted with strength 1 give the small group 273 of the first 2,000 places instead of about 1,000. With a limit of 100 it gets 921. With 8, which can't be held, nothing changes. `scripts/shuffle-model.py --limit` works this out. The settings say so.
- It never drops or repeats an item, and takes constant time per item.

It isn't offered for uniform shuffle, because the result would no longer be uniform, and it weakens the guarantees of the other strategies: a round may overlap the next one.

### 5. Reproducibility

- The same folder, item IDs, groups, configuration, seed and **algorithm version** give the same order. The order in which the catalog returns items or groups doesn't matter: items are sorted by ID and groups by their key first.
- Randomness comes from the existing `SplitMix64`. Numbers in a range are drawn without modulo bias. Neither Swift's `Hasher` nor the order of a `Set` or `Dictionary` is used.
- This holds across launches on one Mac, for whoever enters the same seed again. For a weighted strength between 0 and 1, `pow` may round differently in another version of macOS. After the catalog is rebuilt, folders and items have new IDs, so the order changes.
- **A second version checks the first.** `scripts/shuffle-model.py` is a slow and literal model of the strategies. The golden orders in the tests come from it, and `just test-scripts` compares the two.
- A change that alters any result raises the algorithm version. Only the current version is implemented; an order saved with an older one is made anew with the same seed.
- **Each folder is shuffled with a seed of its own,** made from the app's seed (section 6) and the ID of the open folder. A shuffle draws its random numbers from the seed alone, and they decide which place gets which photo by ID. So with the app's seed itself, all folders with equally many photos would be mixed in the same way: the photo with the third lowest ID, usually the third by name, would have the same place in each. The seed is made in `OrderingSession` for everything it shuffles: the first order, balancing again, items that arrive and missing ones. The strategies don't know about it. The app only ever shows its own seed.
- Whether subfolders are included makes no difference to the folder's seed.
- Items added to an open view are shuffled with numbers made from the folder's seed and all their IDs, so each batch has its own pattern.

### 6. Ordering sessions

A session is one established order with its population, configuration and seed. The configuration and the seed are the same for every folder.

| Event | Effect |
|---|---|
| Scrolling, loading details, thumbnails | None |
| chidori is opened | New seed for the whole app, before the first folder is shown. The new session has the active photo from before in view, and otherwise begins at the start |
| Reshuffle, or another seed entered in the settings | New seed for the whole app, new session. Every other folder gets another order the next time it is opened |
| Other strategy, criterion, strength or run limit | New session, same seed |
| Subfolders shown or hidden ([decision 0022](0022-photos-in-subfolders.md)) | New session, same seed |
| Items added while the view is open | They follow at the end, shuffled uniformly among themselves |
| Items that leave the population while the view is open | They disappear; the others stay in order. One that comes back follows at the end |
| An item's date, label, missing state or folder changes within the population | None |
| Indexing ends: no folder of the population is being indexed anymore | Computed once more from the seed, if more than half of the order is new. Otherwise nothing moves |
| The view is opened again | Computed again from the app's seed: with the same seed, unchanged items give the same order, otherwise everything is balanced again |

New items go to the end so that the photos in view don't jump while indexing adds more. The end of indexing is the exception: an order that started with the first few hundred photos would otherwise follow the order of indexing. It only applies if **more than half of the order is new**. Until 2026-12-27, a single new photo was enough, so an index job that chidori started by itself could move all photos in view ([#928](https://github.com/chidori-photo/chidori/issues/928)).

- **Why half:** up to there, at least as many photos have been seen in their places as are new, and all of them would move. Above it, most of the order only follows the order of indexing. The order has also more than doubled each time, so even a job that is paused again and again rarely balances it.
- **What is new:** items added while photos are being indexed, or found by the comparison when indexing ends. Those that a rescan found before aren't, so an index run that finds nothing new moves nothing.
- **Since when:** since the order was made, or since indexing last ended or was paused. The user has seen the items in their places by then. If they went on counting, several small jobs would add up, and the one that finds the last photo would move all of them.
- **What this gives up:** a view that grows in many small steps is never balanced by itself. Reshuffle does that, and opening the view again.

A view that includes subfolders is balanced only when the whole job ends. The job finds more folders as it goes, so nothing tells earlier that no more photos come. A folder on its own is balanced once it is done, even if the job goes on elsewhere.

- **A refresh never starts a session.** It only adds and removes items, and passes on just those changes. Comparing the whole library every 400 ms would take about as long. If the first order is still being computed, it waits for that. So polling every 400 ms can't keep a slow computation from finishing.
- **While photos are being indexed, a refresh only reads items above the last ID it has seen.** IDs only go up, so this finds every new item. It doesn't notice an item that left, or one that came in from another folder with its old ID. Those are noticed when indexing ends, or after a rescan, by comparing all IDs. Counting isn't enough, because one may leave while another arrives.
- The whole order is computed once, off the main thread, and paging reads from it. A newer request cancels an older one, whose result is dropped. It waits until the older one has stopped, so only one order at a time needs memory.
- If a new request cancels a refresh and is then canceled itself, the refresh is made up for.
- **The session lives in an actor of the services** (`OrderingSessions`), not in the app model. Which request counts and what waits for what are rules of this decision, and there they can be tested without a window. The app model only shows the newest result. Results have a number that goes up, because two of them may reach the main thread in the wrong order.
- **One seed for the whole app.** Decided by the maintainer on 2026-12-24 ([#413](https://github.com/chidori-photo/chidori/issues/413)); before, each folder had its own. So one reshuffle changes the order of all folders: the open one at once, the others the next time they are opened. Folders are still mixed in different ways, even with equally many photos, because each is shuffled with a seed made from the app's and its ID (section 5).
  - **Each launch makes a new one,** at random. Decided by the maintainer on 2026-12-27 ([#918](https://github.com/chidori-photo/chidori/issues/918)). Until then the seed was saved in the app's settings and survived quitting, so a random order stayed the same for weeks. Nothing else replaces the seed but Reshuffle and entering one: not opening a folder or smart collection, not closing the window while chidori runs, not indexing, not another strategy.
  - **It isn't saved.** The settings show it, so it can be copied and entered again after the next launch. The key `shuffleSeed` of earlier versions isn't read.
  - **A launch goes back to the active photo, not to a scroll position.** In a new order, the photo that was at the top of the grid is anywhere. Without an active photo, the order begins at its start. The scroll positions of sorted photos still count.
  - The column `folders.shuffle_seed` had the seeds of the folders. Migration 7 drops it, together with adding smart collections ([decision 0023](0023-smart-collections.md)). Those seeds aren't kept, because nothing reads them.
- **A new seed counts once an order with it is complete,** in the same step in which that order becomes the current session. Nothing can come between the two. If the order fails or the user cancels it, the seed and the order stay as they were. Only while no folder is open, an entered seed counts at once.
- **A request that replaces an unfinished reshuffle takes over its seed,** because the user already asked for another order: another strategy, and also another folder, because the seed belongs to none. So the shuffle settings already show that seed. If that request is canceled or fails, the reshuffle is given up with it.
- **What gives a reshuffle up:** the user's Cancel, a sorted order, and `close()`, which ends the session because nothing shows its order. In all three no order with the new seed was ever there, and the user no longer waits for one. So random order later shows the photos as before. The cancellation of the task that waits for a reshuffle doesn't give it up, because an app also cancels a task to replace it.
- **Once it is complete, a reshuffle keeps its seed,** even if a newer request, Cancel or `close()` comes before the app has shown its order.
- **The window and the session must agree,** because a refresh only finds photos for the current session. They can differ: an order that is complete replaces the session before its first page is read, and by then the user may have asked for something else. If that is canceled or fails, the complete order is shown after all, if it is for the folder that is shown. Otherwise the app closes it and starts a session for what the window shows, if that needs one. If the user chooses again what is still shown, that is what counts, and the app starts its session again. An order that starts again after a reshuffle elsewhere has the new seed, so it counts as a new order. If it can't start again, only a choice of the user, opening a folder or a full refresh tries it once more, not every poll while indexing.
- **Configuration:** one for the app, like the sort order today, kept in the settings as versioned JSON. An unreadable one falls back to uniform.
- **What was chosen last for each option** (criterion, strength, limit in a row) is kept beside it, with a key and a version of its own (`ShuffleOptions`). The configuration only has the options of its strategy, so without this, Uniform would forget what was balanced before. The menu and the shuffle settings both start from the strategy and options chosen last, also if their order isn't there yet. At first it is the folder and not the capture year, because most photos of the library have no capture date. Hierarchical doesn't change the criterion.
- **No presets.** At first there were presets: four built-in ones and those the user saved, named, renamed and deleted. The maintainer had them removed on 2026-12-27 ([#916](https://github.com/chidori-photo/chidori/issues/916)): he expected the five strategies in the menu and doesn't see himself using presets. They mixed a strategy with what it balances, and three of the four built-in ones were about two of the five strategies. The settings in use stay as they are, also if they came from a preset. What was saved as presets isn't read anymore.

### 7. No stored random keys

Uniform shuffle replaces the stored key of each item (`random_key`), so a reshuffle stores one seed instead of rewriting every item. Another index takes the place of the one for random order in a folder, with everything a shuffle needs to know about an item: folder, missing state, capture date, color label and kind. It makes reading a population two to three times as fast.

**Finding a random file.** The connection check ([decision 0016](0016-nas-connection-checks.md)) has to pick a random known file, and at first used the keys for that. Now it draws 1,000 random IDs between the lowest and the highest one and takes the first that belongs to a suitable file. Each file is equally likely, whatever gaps the IDs have. Only if none fits, because hardly any file is suitable, it takes the next suitable one after a random ID, and starts again from the lowest ID if there is none. Doing only that would be simpler, but it favors the file after a gap or after many missing ones: files of one folder have neighboring IDs, so after a folder was renamed, all three tries could lead to files that are gone.

**Catalog 3** removes both indexes and the column (`v3_no_random_keys`). `DROP COLUMN` does it without a new table, so IDs, checks, triggers and foreign keys stay as they are. It runs in one transaction: after a crash or an error the old catalog is still there. How long it takes is in [the measurement](../benchmarks/catalog-3.md). The settings are unchanged: a saved choice of random order still means random order.

### 8. Subfolders belong to the shuffle settings

**Replaced on 2026-12-24 by [decision 0022](0022-photos-in-subfolders.md):** every sort order can include subfolders, and one switch for the whole app says so. Section 6 stays as it is for shuffled sessions; sorted ones are in decision 0022.

What was decided first: showing the photos of all subfolders is offered with random order only. Filename and date order across folders would need their own rules and indexes, and nobody has asked for them.

The choice was part of the shuffle settings then, because balancing folders only makes sense with subfolders.

## What this gives up

- **A date or label changed while a view is open** doesn't move the item until the view is opened again.
- **Reopening a folder that gained photos** changes the whole order, where stored keys only inserted the new ones.
- **A renamed folder counts as a new one,** so its order changes, although the seed is the same.
- **One folder can't be reshuffled on its own.** To get the orders of all folders back after a reshuffle, enter the seed from before, if you copied it.
- **A random order ends when chidori quits,** unless you copied its seed. The seed isn't in a catalog backup either.
- **Balancing is only as good as the metadata.** A camera with a wrong clock makes a wrong year.

## Alternatives not chosen

- **Computing pages lazily.** Weighted and hierarchical shuffles depend on every earlier pick, so a page in the middle would need them all anyway.
- **Saving every order in the catalog.** Seed and configuration are enough, and one order of the whole library is millions of rows.
- **Shuffling again whenever the population changes.** The grid would change every 400 ms during indexing.
- **Keeping stored keys for uniform and computing the rest.** Two mechanisms for one menu, with different rules for new photos and reshuffling.
- **Shared credit or deficit-based membership.** Nothing in the catalog overlaps yet.
