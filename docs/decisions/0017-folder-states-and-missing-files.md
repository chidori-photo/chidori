# 0017: Folder states, missing files and the catalog schema

- **Status:** Accepted — 2026-12-22. Amended the same day: replaced photos (section 4), new folders inside chosen ones (section 6) and a new first migration (section 7). Amended 2026-12-23: when checks start by themselves (section 4).
- **Date:** 2026-12-22
- **Decides:** what happens when a folder can't be read, disappears, comes back or shares its name with another; when a photo counts as the same photo after a move; and the one schema change these need (domain invariants D4, D5, D17 and D19; step 2 of [issue #102](https://github.com/chidori-photo/chidori/issues/102)).

## Context

The M1 review found that one bad folder blocks all indexing, and that renaming or moving things on the NAS loses color labels. The issues overlap: #103, #104, #108, #109, #112, #113, #118, #119, #128 and #158 all change folder states or how photos are matched. This decision settles them once.

It builds on [decision 0016](0016-nas-connection-checks.md) for telling an outage from a real change, and on [decision 0009](0009-quick-content-hash.md) for fingerprints.

## Decision

### 1. Folder states stay the same four

`notIndexed`, `indexing`, `indexed` and `stale` remain. Four facts are stored next to the state instead of adding states:

| Fact | Meaning |
|---|---|
| Last checked | When an index job or scheduled rescan last finished the folder. Empty means it was never completely indexed. A check for new photos (section 4) saves the time of the last scheduled rescan instead |
| Failure | Why the folder couldn't be read: no permission, unreadable, or too slow. Empty when the last attempt worked |
| Missing | The folder is gone from the NAS |
| Chosen | The user wants this folder indexed, because they chose it or a folder above it (section 6) |

Two transitions are new:

- `indexing → notIndexed`: indexing stopped before a folder that was never completely indexed got any items. If it has items or was completely indexed before, it becomes `stale` instead. This is the **stop rule** below.
- `stale → indexed`: a rescan succeeded.

**Rescans** accept folders that are not missing, are `indexed` or `stale`, and were completely indexed before. So folders recover without user action, and a rescan never indexes a folder itself: that is always the work of an index job. A disconnect, a stop or quitting the app leaves the state of a rescanned folder unchanged. Only a failure of the folder itself makes it `stale`.

A paused index job doesn't block rescans; only a running one does. Folders that a queued or paused job still has to index are left to it, though. A rescan would mark them `indexed` without reading every file again, and resuming would then skip them.

### 2. One bad folder doesn't stop a job

- When a folder fails and the connection check passes, record the failure and continue. Skip everything inside that folder for the rest of the job, also after resuming; those folders follow the stop rule.
- **A job completes** when no folder in its scope is still `indexing`. Failed folders don't hold it up.
- **Missing folders are never in scope,** and neither is anything inside them. Queuing and resuming skip them, and they don't count as remaining or in a folder's mark (#158).
- After five failed folders in a row, interrupt the job, even if the connection check passes. The five stay recorded as failed.
- **Resuming skips failed folders.** Otherwise the same five would stop it every time. Queuing a job clears the failure of every folder in its scope first. Retry queues the failed folders, and is offered when no job of the user's is active.
- Everything that isn't about one folder, such as a full disk or damaged catalog data, still interrupts the job.
- **Abandoning a job deletes it.** Its folders follow the stop rule. Every folder in its scope that was never completely indexed is no longer chosen, whatever its state. Only a queued or interrupted job can be abandoned.
- A folder found by a job is in its scope even if the tree already listed it as `notIndexed`, so the job indexes it too.

### 3. Missing files and folders

A folder's contents are compared with the catalog in the same way by index jobs and rescans.

- An absent file or folder is marked missing only after its own lookup, as decision 0016 requires. "Not found" counts, and so does finding something of another kind under that name, such as a file where a folder was.
- **A folder is found missing** when its parent is listed, or when listing the folder itself finds nothing there. If decision 0016 can't confirm it, because nothing has been indexed yet, it is recorded as failed (`unreadable`) instead.
- **A missing folder** takes everything inside it along, folders and items, in one transaction. No further lookups are needed below it. An `indexed` folder becomes `stale`; one that was `indexing` follows the stop rule.
- Nothing is deleted: items, labels and IDs stay.
- **Coming back.** Every scheduled rescan looks up each missing folder whose parent isn't missing. If it is there again, it is no longer missing, it is rescanned if it was completely indexed before, and the missing folders inside it are looked up in the same way. Listing the parent brings it back too.
- **A missing item comes back** only if a file at its path has the same size and, to the second, the same modification time. If another item took its place meanwhile, that one becomes missing, without the lookup, because its file was replaced. Any other file there becomes a new item next to the missing one, and matching (section 4) decides whether it is the same photo. Camera file names repeat, so a new `IMG_0001.JPG` must not get the label of an earlier one.
- **The tree** shows a missing folder only if it, or something inside it, has a color label or items. Otherwise it is hidden.
- The root folder is never marked missing. If it can't be found, that is reported as a volume problem.

### 4. Recognizing moved and renamed files

Matching covers the whole library instead of one folder. It runs at the start of every scheduled rescan, for what earlier ones left over, and again when it finishes or reaches the hashing limit. It replaces the matching inside a single folder.

- **Every newly created item is provisional**, whether an index job or a rescan created it. It stays provisional until it has a fingerprint and was compared. Empty files are never provisional and never matched.
- A provisional item is compared with all other items that have the same size and fingerprint. The **candidates** are those that are missing, not counting missing items that are provisional themselves and have no color label.
- An item that still counts as present is looked up on the NAS first. This way it doesn't matter which of the two folders was rescanned first. If its file is gone, it is marked missing and is a candidate. If it is there with the same size and modification time, it is just a copy and doesn't count. If it changed, the change is handled first, because the item may be a replaced photo (below).
- **It is a move** when there is exactly one candidate, and exactly one provisional item that isn't missing has the fingerprint. The candidate takes over the new path and technical details, keeps its ID, color label and date added, and the provisional item is removed, all in one transaction.
- If only the new item has a color label, the kept item takes it over. If both have different labels, they aren't matched and both stay.
- Without exactly one match, the new items become ordinary ones.
- **A labeled photo that was replaced can be followed too.** If the file of a present item with a color label changed and its capture date is now a different one, it may be another photo with a repeated camera name. The item then remembers the earlier photo: its fingerprint, modification time and capture date. Unless both files have a capture date, it counts as an edit.
  - While the new file can't be read, for example because it is still being copied, nobody can tell. The item remembers the earlier photo until it can be read, and new items that may be that photo wait.
  - The item is a candidate for that fingerprint only if no missing item is one, and only for a provisional item with the same file name, ignoring case and Unicode form. The name keeps labels away from backups such as `IMG_0001.JPG_original`, which exiftool leaves when it corrects dates.
  - The file in the old place must be known to be another photo: it has a fingerprint of its own, and the NAS still has it with the same size and modification time. Otherwise the earlier photo may be back there and the new item only a copy, so matching waits for the next pass. A changed file is therefore hashed in the pass that finds it.
  - The two items then swap places in one transaction. The old item follows its photo with its ID, label and date added. The provisional one takes over the new photo with its size, modification time, fingerprint and technical details, and stays provisional.
  - After several replacements, the first fingerprint stays, because the label belongs to that photo.
  - It is forgotten after the swap, when the item's own file has that fingerprint again, and when the user changes the item's color label, because they have then labeled the photo they see now.
  - If the item goes missing, it stands for the earlier photo again, with that one's fingerprint, size and times. So the replacement can't bring it back. Its pixel size, duration and codec aren't known anymore, so none are shown. It is a photo or video again, also if the replacement couldn't be read.
- **The catalog decides about labels itself,** in the transaction that saves a file or makes a match, because the user can change labels while files are read and compared. If the labels don't allow a match anymore, both items stay as they are.
- **A label is for the photo that the window shows.** Matching can change an item's place before the window shows it. So setting or clearing a label names each item with its folder, name, size and modification time as the window shows them, and the catalog compares them in the same transaction. If an item has moved or its file was replaced, nothing is written for the whole selection, the window reloads, and the user has to label it again.
- Wait for the next pass if a lookup couldn't be trusted, or if another provisional item of the same size hasn't been hashed yet. A file that was tried and couldn't be hashed doesn't hold up others.

**Hashing** is limited to 50,000 files per pass, about one group, counting failed attempts. The number may change once #112 has measured it. No progress is stored: whatever has no fingerprint is still to do. Folders are checked in the order of their last check, oldest first, so a stopped pass continues with the folders it didn't reach.

**Taking turns.** Opening a folder or starting an index job doesn't wait for a scheduled rescan to finish: the rescan gives way between folders, and while hashing between files. The user can stop it at the same points. What it already hashed is kept.

A rescan that gave way continues by itself, whether it was scheduled or started with Check for Changes. Only finishing, reaching the hashing limit, Stop Checking, quitting or losing the volume ends it.

- **When:** once no other rescan or index job runs and the user hasn't opened a folder for about 2 seconds. While they keep opening folders, it continues after about 20 seconds anyway, as soon as the last opened folder has been checked. So a burst of clicks interrupts it only once.
- **With what:** the folders it didn't reach, oldest check first. Folders it checked or couldn't read, and missing folders it looked up, aren't tried again.
- **The hashing limit** covers the rescan with all its interruptions. The count and the folders it is done with are kept in memory only. After quitting, the next rescan starts with the folders checked longest ago, which comes to nearly the same.
- **What it found** is shown after the opened folder has been checked, and only the parts that changed are loaded again. What matching recognizes at the start of a rescan is shown right away.

**The time of the last scheduled rescan** is saved with the volume when a pass finishes or reaches the hashing limit, not when it gives way, is stopped or loses the connection. A new catalog has none, so its first rescan is due.

#### When checks start by themselves

While the window is open, chidori looks 30 seconds after launch and then every 5 minutes whether a scheduled rescan is due. None starts while an index job runs or the volume is away; it stays due, so it starts within minutes afterwards. It is due:

| When | Because |
|---|---|
| No time is saved, or it is a day old | That also counts the time while chidori was closed. A restored backup brings back an older time, so a rescan comes sooner |
| The saved time is in the future | The Mac's clock was set back. The rescan saves the new time, so this happens only once |
| The last rescan reached the hashing limit | The rest of a group of 50,000 photos then gets its fingerprints minutes later, not a day later. The limit stays, because matching runs at the end of each pass, and the pause leaves the NAS to other work |
| The last rescan lost the volume | The NAS is usually back soon |

**New photos get a check of their own.** Labels follow a photo only once it has a fingerprint, and a renamed folder gets its labels back only after matching. So if no rescan is due, chidori looks which folders were last checked after the saved time and have photos without a fingerprint. Only an index job can have added those. It rescans only these folders and then matches once across the library. Checking all folders for them would keep the NAS busy for a long time after every index job.

- It gives way, can be stopped and has a hashing limit like any scheduled rescan. After the limit or an outage it goes on minutes later with what is left, so a group of 50,000 photos doesn't wait for the next day.
- It isn't the daily rescan: it saves no time for the volume and looks for no missing folders.
- **It ends for good.** Each folder it finished or couldn't read gets the saved time as its last check, as if it had been part of the last scheduled rescan. So its photos aren't new anymore, also after quitting, and what couldn't be hashed is tried again once by each daily rescan. Within a folder that needs several passes, files that couldn't be hashed are remembered in memory, so that they don't use up the limit each time.
- Folders that wait for a queued or paused index job are left to it.
- The question starts from the folders checked since the saved time, not from the photos. With 1,000,000 synthetic photos in 5,000 folders, all without a fingerprint, it took 0.1 ms if no folder was checked since and 7 ms if all were. If all 1,000,000 had been indexed again and have fingerprints, it takes 0.2 s, off the main thread, until the next daily rescan.

- **Stop Checking** means "not now": nothing starts by itself for a day, not even for new photos. That also holds if a check for new photos was stopped. The user can still choose Check for Changes, and then the rules above apply again.
- **A rescan that fails for another reason,** such as a missing ffprobe, also waits a day. Trying again soon would only repeat the message.
- **A message about an outage** stays until the user dismisses it, or until a check or index job gets through. While the NAS keeps disconnecting, checks that start by themselves neither bring it back nor announce it again. One that the user starts always answers.
- **How the last rescan ended is kept in memory only.** Reopening chidori therefore tries a stopped or failed rescan again if the saved time makes it due. After quitting before a group that needs several passes is done, the rest waits until the day is over. Saving it would need a change of the catalog for a wait of at most a day.

### 5. Names that differ only by case or Unicode form

- **Two such names in one listing:** use one, and store the other spelling with it so the user can see the pair. Keep the spelling the catalog has, or else take the first in byte order. The job continues. The stored spelling is cleared once a listing no longer shows both.
- **Only one name, but spelled differently than in the catalog:** it is the same path, because the share ignores case. Update the spelling, and treat the file or folder like one whose name didn't change. For a folder, also update the spelling of everything below it.
- A rename keeps IDs, labels and dates added.

### 6. New folders and folders that aren't indexed

**Choosing a folder covers what is added to it later.** Queuing a scope marks every folder in it as chosen, and a newly found folder inherits the mark from its parent. Missing folders inside it are marked too, although the job leaves them out (section 2), so they are indexed once they are there again.

- After a scheduled rescan or after opening a folder, chidori queues an index job for all chosen folders that were never completely indexed, aren't missing, have no failure and aren't inside a missing or failed folder. If another job is queued, running or paused, they wait for it.
- It is an ordinary index job: it shows progress and can be paused or abandoned. Abandoning it takes the mark away, so chidori doesn't start it again.
- **The user's own jobs go first.** Queuing a scope while an automatic job is queued or paused deletes the automatic one. Its folders follow the stop rule but stay chosen, so chidori queues them again later.
- Rescans don't wait for the job to finish; a running one only makes them give way, like any job. The check for new photos, which starts within minutes after the job (section 4), hashes and compares its new items, so a renamed folder gets its labels back then.
- Folders that were never chosen are never indexed automatically, no matter how they were found.

**Finding subfolders.** Expanding a folder stores its subfolders as `notIndexed`, and that its subfolders are known (#158). Index jobs and rescans store the same when they list a folder.

- Expanding shows the stored subfolders at once and lists the folder again in the background, following sections 3 and 5.
- It also forgets that the subfolders are known of each `notIndexed` folder directly inside it that has none. Such a folder may have got some since, and can be expanded again.
- A failed listing changes nothing.
- Marking a folder missing forgets that its subfolders are known.

### 7. Schema

| Table | Change | Used by |
|---|---|---|
| `folders` | `last_checked_at` | #112, #113, #119 |
| `folders` | `failure`: `permissionDenied`, `unreadable`, `timedOut`; only with `notIndexed` or `stale` | #103 |
| `folders` | `is_missing`: never for the root; only with `notIndexed` or `stale` | #108 |
| `folders` | `subfolders_known` | #158 |
| `folders` | `is_chosen` | #170 |
| `index_jobs` | `is_automatic` | #170 |
| `folders`, `media_items` | `other_name`: the second spelling | #104 |
| `media_items` | the name is unique per folder only among items that aren't missing | #108, #109 |
| `media_items` | index on `file_size`, to find matches | #109, #128 |
| `media_items` | `replaced_size`, `replaced_hash`, `replaced_modified_at` and `replaced_capture_date`, all or none, with an index: the earlier photo of a replaced one | #109 |
| `volumes` | `last_rescan_at` | #111, #112 |

These are part of the catalog's first migration. #103 added them as migration v8, on top of seven that were never released. [#177](https://github.com/chidori-photo/chidori/issues/177) replaced all eight with a single one. Since then an item stores only its name, and takes its path and volume from its folder, so a new spelling of a folder changes no item.

**It starts with a new catalog.** Older ones are refused without changing them, and are deleted, as #102 describes. Their folders have no last check and their items aren't provisional, so rescans and matching would skip them.

Tested on synthetic catalogs: SQLite accepts the changes and refuses the forbidden combinations. With 1 million items, finding 20,000 moved files among 50,000 provisional ones took 0.9 s.

#109 added the replaced-fingerprint columns and the indexes for replaced fingerprints and provisional items in migration `v4_move_matching`. #170 added its own columns with an index on chosen folders, and renamed the migration to `v1_chosen_folders`. Version 0.0.1 was released with it, so it stays as it is, and later changes are migrations of their own ([decision 0018](0018-versions-and-releases.md)).

## What this gives up

- **A label is only safe from moves once its photo has a fingerprint.** Scheduled rescans add them, up to 50,000 per pass, and again after a file changes. A photo moved before that becomes missing, with its label, and a new item appears.
- **A photo that replaces another under the same name has the old one's label at first,** until a scheduled rescan finds the old photo elsewhere. It keeps the label if the old photo was deleted or renamed, had no fingerprint yet, is somewhere that isn't indexed, replaced another cataloged photo there, or if one of the two has no capture date. Swapping the names of two photos isn't noticed either.
- **Correcting a labeled photo's capture date can move its label to a copy** with the same file name, if the copy was made after the last scheduled rescan.
- **Changing the label of a replaced photo** gives up the old photo's label.
- **A renamed folder's photos show as missing** until chidori has indexed the new name and the check for new photos has compared them.
- **Copying a photo and deleting the original later** isn't recognized as a move if a scheduled rescan ran in between. The label stays with the missing item.
- **A photo moved into a folder that wasn't chosen** shows as missing until the user indexes that folder.
- **A folder's own color label doesn't follow a rename**, except a change of case. The missing folder stays visible with its label, so the user can set it on the new one.
- **Missing items stay in the catalog** until v0.3 adds relinking and removal.
- **Folders that were never completely indexed aren't retried automatically** after a failure. The others are tried again by every scheduled rescan.

## Alternatives not chosen

- **Treating every replaced file as a new photo.** Editing a photo in another app would lose its label.
- **Treating a changed capture date alone as proof of another photo.** Correcting the clock of a whole trip would lose all its labels. It only makes chidori look for the old photo.
- **Marking only the chosen folder and looking upward from new ones.** Abandoning part of a group couldn't be expressed, and chidori would start the abandoned work again.
- **Letting a scheduled rescan wait for the automatic job.** A paused job would keep the rescan from ever finishing.
- **New folder states such as `failed` or `missing`.** Every combination would need its own state, for example failed but indexed before.
- **Recognizing renamed folders directly.** File IDs over SMB haven't been checked, and matching the files already restores the labels that matter most.
- **Treating a file whose case and content both changed as a conflict.** The old item can't be confirmed missing on a share that ignores case, and the photo would disappear from the app until the user renames it.
