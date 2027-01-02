# 0030: An event log that only watches

- **Status:** Accepted — 2026-12-29, by the maintainer.
- **Date:** 2026-12-29
- **Decides:** what the event log has, how it is stored, and what keeps it out of the way ([#1150](https://github.com/chidori-photo/chidori/issues/1150), system invariant S10).

## Context

chidori only showed what was going on now. Once a check or a backup was over, nothing said how it had gone, and an error that was dismissed was gone for good.

## Decision

### 1. It only watches

Nothing chidori does or decides depends on the log. If it is missing, damaged, full or slow, work goes on as without it.

- **`EventLog.record` returns at once and can't fail.** It puts the event into a queue, and an actor of its own saves what waits, in batches.
- **The queue holds 1,000 events.** If it is full, a routine event is left out, and a warning or an error takes the place of a routine one. The next entry that can be saved says how many are missing. So does one after a batch that couldn't be saved: nothing is tried again. What work that still runs tells isn't counted: its entry is only missing if its end is lost. The one exception to trying nothing again is the end of work whose entry is there (section 7). If it can't be saved, or the queue is full, it is kept, at most one for each work that ran, and goes with the next batch. It isn't counted as missing, and nothing waits for it. Without it, the entry would say until the next start that the work runs, and then wrongly that chidori ended before it was done.
- **Quitting waits for it for a second at most,** in `applicationWillTerminate`, on the main thread. That is on purpose. By then every change is in the catalog. If the app waited there without holding up the main thread, I could go on labeling, and chidori would quit without that label.
- **If the log itself fails,** that goes to the log of macOS, without paths.
- **It is not a journal.** Undo, and later moving files (S3, D14), need records that can't be left out. Those are in the catalog.

### 2. A small file of its own

`event-log.sqlite`, beside the catalog of the same build. The catalog needs no migration for it, and backups don't have it.

- **A damaged file is deleted, and a new one begins,** once between two starts. Its first entry says that the earlier ones are gone. Only this file and those that SQLite keeps beside it are touched. Only what SQLite calls corrupt or no database at all is damage. A full disk, a locked file, a table of another version, or a file that was deleted while chidori runs isn't: such a file is never replaced, and the next start tries again.
- **Entries stay for 180 days.** Beyond 50,000, routine entries go first, then warnings, errors last, down to 45,000, so that this doesn't happen for each new one. chidori cleans up when it starts, once a day, and when the limit is reached.

### 3. An envelope that never changes, and contents that may

| Column | |
|---|---|
| `id` | The order of the entries. The clock can be set back |
| `started_at`, `ended_at`, `last_at` | Milliseconds in UTC. `ended_at` is missing while work runs. `last_at` is when the entry was last true, so it is what cleaning up and a range of dates go by |
| `state` | `running`, `done`, `stopped`, `failed` or `interrupted` |
| `kind` | A stable text such as `changes.labels`. It is never renamed, nor used for something else |
| `severity` | 0 routine, 1 warning, 2 error |
| `count` | How often the same happened |
| `run` | Which run of chidori it was, counted up |
| `contents` | JSON with the facts: numbers, the folder's path as it was then and its ID, a cause |

- **Facts and no sentences.** The app has one function that makes the text, so wording can change later, also for old entries.
- **The part of a kind before the dot is its category,** so an entry of a kind that this version doesn't know is still in the right one.
- **What this version doesn't know is shown plainly:** an unknown kind with its contents, an unknown detail beside the known ones, and an unknown state or level as it is in the file. It never counts as damage, so an older chidori doesn't delete the log of a newer one. For the same reason, the table has no `CHECK` on them.
- **A new kind, detail, state or level needs no migration.** A higher level always matters more. A detail that is added to a kind must be optional, because older entries don't have it.

### 4. My changes

`UndoableChanges` tells the log about each change right after the catalog has it, undo and redo included. No command can forget that, because there is no other way in the window to change the labels, ratings and keywords of photos, the labels of folders, or smart collections.

- **Each change has an ID,** which it keeps while it is undone and redone. An undo names it.
- **Going through photos one by one is one entry,** as long as the kind of change and the open folder or collection stay the same and each pause is at most five minutes. The issue said "the folder", which would have been one entry for nearly each photo in a view with subfolders in random order. So the view decides, and the entry has the folder that all its photos are in or below.
- **A photo counts once in an entry,** however often it was rated. For that, the log remembers the photos of an entry in memory while it can grow. Changes to more than 1,000 photos at once are entries of their own, so that this needs no memory to speak of.
- **An undo ends all entries that could grow.** What follows begins new ones.
- **A change that is an entry of its own ends those of its kind.** Otherwise labels that came after it would be in an entry before it.
- **Changes to the keywords themselves,** such as a new name, are entries of their own, with the names.
- **Changes to smart collections and their folders** are entries of their own too, with the name, and the new one if it was renamed. They are about no photos, so they have a kind of their own, `changes.collections`.
- **Labels for folders** are entries of their own too, `changes.folder-labels`, with how many folders got the label. The entry leads to the folder, or to the one that all of them are in or below. They were added on January 1, 2027, when they could be undone ([#1209](https://github.com/nledford/chidori/issues/1209)).
- **Not in the log:** the names of labels. They don't go through `UndoableChanges`.

### 5. chidori itself

`chidori.opened` has the version, the catalog number that this version knows, and the version before it if that was another one. If the newest start in the log has no `chidori.quit` after it, a warning comes first. That is also so if the log hung while chidori quit; it can't know better.

### 6. The window

The file answers what it knows: category, level and time. What the user searches for is compared with the text made of each entry, in the background, the newest first, and in parts that several threads share. So a new wording is searched too, and nothing has to be kept in step. With 50,000 entries, the first ones are there after 60 ms, and something that only the oldest entry has after 0.3 s ([measurements](../benchmarks/event-log.md)).

The headings for the days are made in the window too: where a day begins depends on the Mac's time zone, so the log knows none. An entry leads to its folder by the path that it had then, compared as the catalog does (D4). If the folder has another name by now, the window says that it is gone ([#1175](https://github.com/chidori-photo/chidori/issues/1175)).

### 7. Work: index jobs

Work has one entry from its start to its end. `EventLog.begin` writes it with the state `running` and gives back a number, and `end` replaces the same row. Which row that is, the log only knows in memory. If the start couldn't be saved, or its file was damaged since, the end makes an entry of its own. At the next start, whatever is still `running` becomes `interrupted`, without a time of its end.

- **An index job, `check.index`, has one entry for each run:** from its start, or from when it went on, until it is done, stopped or failed. A paused or taken-over job is `stopped`, and a later run is a new entry that says that it went on with an earlier one. Then the times of an entry say how long the work took, and not how long a pause lasted, and nothing has to look up an earlier entry, which may be gone.
- **It has the folders indexed and found, the photos read, the folders that couldn't be read, and how long it took by the time the Mac was awake,** all of that run. They are written when the run ends, not for each folder, so an interrupted entry has none. Index jobs have no parts that the code measures, so the entry has none either.
- **Severity:** an error if the job failed, a warning if the NAS went away or folders couldn't be read.
- **A failed job says why** with a name that stays the same, and with the error and its codes. An error of another kind than chidori's own could name files, so of it only its domain and code are written.
- **A job that couldn't start,** because its volume isn't mounted, has no entry.

### 8. Backups

`CatalogBackups` records one entry for each place that a backup is for, `backup.nas` and `backup.icloud`, from when it is that place's turn, with the state `running`. It changes with the part that runs: copying the catalog, sending it, reading it back, copying into iCloud Drive.

- **A backup that worked** has the size of the catalog, the time it took, as the Settings window says it, and each part with its time. The catalog is copied once for both places, so the iCloud entry has that part too.
- **One that didn't** has the cause as a name that stays the same, from the same errors as the window, and so nothing of a path. A NAS that isn't connected and iCloud Drive that is off are warnings, all else errors. A canceled one is `stopped`.
- **The same failure again is not another entry.** If the newest entry of the place failed with the same cause at most a day before, that one counts one more and gets the newer times, and the entry of this attempt goes. An automatic backup tries a missing NAS every few minutes. The log looks that up in its own file, so it also works after chidori was opened again.
- **Nothing of the backup depends on it** (S10). The log is only told, at places where nothing waits, and no step or error of the backup changes.

## The events that come next

Designed now, so that the format stays. Their entries work as those above. The same failure in the same folder raises `count` and `last_at` of the entry that is there.

| Kind | Contents | Recorded in |
|---|---|---|
| `check.folders`, `check.chosen-folders` | folders in all and done; new, moved, missing, back; `parts`: name, seconds, count; the part that runs; who started it | `ChangeChecks`, where a check starts, makes way and ends; the parts where `CatalogIndexer+Rescan` changes from one to the next |
| `fingerprints.read` | number, bytes, seconds | `CatalogIndexer+Fingerprints`, one entry for each run of reading what is left |
| `nas.away` | how it was noticed; ended when the NAS answers again | `ConnectionChecker`, through whoever asks it |
| `check.folder-failed`, `chidori.catalog-error` and the like | the folder, the exact cause with its code | where the typed error is caught, before the app turns it into plain text |

## Alternatives not chosen

- **The log of macOS:** it decides itself how long entries stay, and reading them back is slow.
- **Text files:** searching, limits and entries that change are awkward.
- **A table in the catalog:** migrations, larger backups, and a risk to the labels.
- **A general framework for tracing:** much more than one window needs.
