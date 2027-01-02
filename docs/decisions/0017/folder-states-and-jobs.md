# Folder states and index jobs

Part of [decision 0017](../0017-folder-states-and-missing-files.md#decision), sections 1, 2, 6 and 9.

## 1. Folder states stay the same four

`notIndexed`, `indexing`, `indexed` and `stale` remain. Four facts are stored next to the state instead of adding states:

| Fact | Meaning |
|---|---|
| Last checked | When an index job or scheduled rescan last finished the folder. Empty means it was never completely indexed. |
| Failure | Why the folder couldn't be read: no permission, unreadable, or too slow. Empty when the last attempt worked |
| Missing | The folder is gone from the NAS |
| Chosen | The user wants this folder indexed, because they chose it or a folder above it (section 6) |

`indexing` covers every folder of a job from the moment it is queued, so it also means "waits to be read". Which folder is being read now is only known in memory (`IndexProgress.readingFolderIDs`), and only that one and those above it are shown as being indexed ([#400](https://github.com/chidori-photo/chidori/issues/400)). It isn't stored, because that would take another write for each folder and be wrong after a crash.

Two transitions are new:

- `indexing → notIndexed`: indexing stopped before a folder that was never completely indexed got any items. If it has items or was completely indexed before, it becomes `stale` instead. This is the **stop rule** below.
- `stale → indexed`: a rescan succeeded.

**Rescans** accept folders that are not missing, are `indexed` or `stale`, and were completely indexed before. So folders recover without user action, and a rescan never indexes a folder itself: that is always the work of an index job. A disconnect, a stop or quitting the app leaves the state of a rescanned folder unchanged. Only a failure of the folder itself makes it `stale`. If the catalog refuses to save that, for example because the Mac's disk is full, the check ends with the catalog's error. It would refuse the next folder as well, and the folder doesn't count as checked ([#1248](https://github.com/chidori-photo/chidori/issues/1248)).

A paused index job doesn't block rescans; only a running one does. Folders that a queued or paused job still has to index are left to it, though. A rescan would mark them `indexed` without reading every file again, and resuming would then skip them.

**The order of a job:** it reads a folder, then everything inside it, and only then the next one, in the order of the folder tree in the window (`RelativePath.isBeforeInTree`). So the first folders can be used while the job goes on. The maintainer decided this on 2026-12-24 ([#401](https://github.com/chidori-photo/chidori/issues/401)); before, a job went level by level, and a folder with several levels was done only near the end. No order is stored: resuming sorts what is left in the same way. The number of folders found keeps growing for longer, because later ones are found later. Rescans keep their own order ([section 4](checks.md#two-kinds-of-checks)).

## 2. One bad folder doesn't stop a job

- When a folder fails and the connection check passes, record the failure and continue, unless it is the first time that it took too long ([slow folders](#slow-folders)). Skip everything inside that folder for the rest of the job, also after resuming; those folders follow the stop rule.
- **A job completes** when no folder in its scope is still `indexing`. Failed folders don't hold it up.
- **Missing folders are never in scope,** and neither is anything inside them. Queuing and resuming skip them, and they don't count as remaining or in a folder's mark (#158).
- After five failed folders in a row, interrupt the job, even if the connection check passes. The five stay recorded as failed.
- **Resuming skips failed folders.** Otherwise the same five would stop it every time. Queuing a job clears the failure of every folder in its scope first. Try Failed Folders Again queues the failed folders, and is offered when no job of the user's is active.
- Everything that isn't about one folder, such as a full disk or damaged catalog data, still interrupts the job.
- **Abandoning a job deletes it.** Its folders follow the stop rule. Every folder in its scope that was never completely indexed is no longer chosen, whatever its state. Only a queued or interrupted job can be abandoned.
- A folder found by a job is in its scope even if the tree already listed it as `notIndexed`, so the job indexes it too.

### Slow folders

Decided and built on 2026-12-27 ([#859](https://github.com/chidori-photo/chidori/issues/859)). A folder often takes longer than the time limit only because the NAS is busy just then.

- **An index job tries a slow folder once more,** after everything else, one after the other in the order in which they were slow. Only one whose listing passed the time limit while the connection check says that the NAS answers. Any other failure is recorded at once.
- **Until then it isn't a failed folder.** Nothing is recorded in the catalog: it stays `indexing`, and so does everything inside it, which isn't read before it. So the job can't complete, and the folder isn't counted as done. If it takes too long again, it fails as described above.
- **The rule of five in a row counts it like a failure in both tries,** but each folder only once. If the first try of five pauses the job, resuming it reads the other folders first, so it always gets on.
- **An interrupted try doesn't count.** After a pause, an outage or quitting, resuming leaves the slow folders for the end and gives each the one more try that it still has to get. A new job begins anew.
- **Which folders are slow is remembered in the app's settings** (`SlowFolderStore`), with the number of the job, and not in the catalog. That would have taken a migration, for something that matters for minutes and that nothing of the user's depends on. The catalog has what lasts: a folder that took too long twice is a failed one, and resuming skips it. If the settings are lost, an unfinished job tries a slow folder one time more than it had to.
- **The number of the job doesn't say which catalog it is from.** After restoring a backup from the middle of a job, a few folders could be tried once instead of twice. That is accepted: they show up as failed, and Try Again reads them.
- **Checks for changes don't do this.** A folder that is too slow becomes `stale` there, and the next check looks at it again anyway.

## 6. New folders and folders that aren't indexed

**Choosing a folder covers what is added to it later.** Queuing a scope marks every folder in it as chosen, and a newly found folder inherits the mark from its parent. Missing folders inside it are marked too, although the job leaves them out (section 2), so they are indexed once they are there again.

- After a scheduled rescan or after opening a folder, chidori queues an index job for all chosen folders that were never completely indexed, aren't missing, have no failure and aren't inside a missing or failed folder. If another job is queued, running or paused, they wait for it.
- It is an ordinary index job: it shows progress and can be paused or abandoned. Abandoning it takes the mark away, so chidori doesn't start it again.
- **The user's own jobs go first.** Queuing a scope while an automatic job is queued or paused deletes the automatic one. Its folders follow the stop rule but stay chosen, so chidori queues them again later.
- Rescans don't wait for the job to finish; a running one only makes them give way, like any job. Reading what is left, which starts within minutes after the job ([section 4](checks.md#two-kinds-of-checks)), hashes and compares its new items, so a renamed folder gets its labels back then.
- Folders that were never chosen are never indexed automatically, no matter how they were found.

**Finding subfolders.** Expanding a folder stores its subfolders as `notIndexed`, and that its subfolders are known (#158). Index jobs and rescans store the same when they list a folder.

- Expanding shows the stored subfolders at once and lists the folder again in the background, following [sections 3](missing-files.md#3-missing-files-and-folders) and [5](missing-files.md#5-names-that-differ-only-by-case-or-unicode-form).
- It also forgets that the subfolders are known of each `notIndexed` folder directly inside it that has none. Such a folder may have got some since, and can be expanded again.
- A failed listing changes nothing.
- A listing can take long, so it counts only if the catalog has nothing newer by then: the folder has the same path, isn't missing, didn't become indexed and has the same time of its last complete check, and it has the same subfolders under the same names. Otherwise it could add a renamed or deleted folder again ([#1463](https://github.com/chidori-photo/chidori/issues/1463)). A thrown-away listing is repeated, three times at most, unless the folder is indexed or missing by then. After the third, chidori says that it couldn't look inside, and expanding the folder again tries once more. What is looked up after the listing was saved follows the same rule.
- This misses a check or index job that listed the folder meanwhile, found its subfolders as the catalog had them and didn't finish it, because it was still under way or was stopped, and one that finished it before a later check couldn't read it. Then a folder that is gone by now can be saved once more, until the folder is listed again, which marks it as missing. Opening it or a check does that only if a job has finished it once; a folder that a stopped job left unfinished is listed again only by expanding it or by an index job. Closing this would take a migration: the catalog would have to keep when each folder was last listed.
- Marking a folder missing forgets that its subfolders are known.

## 9. An index job changes a few folders at a time

Decided and built on 2026-12-31 ([#903](https://github.com/nledford/chidori/issues/903)). The catalog has one writer, so a label waits for whatever writes before it. Queuing, starting, pausing or abandoning a job read and checked all folders in the transaction that changed them, and could change all of them. With 48,000 folders, a label waited up to 2.0 s ([index-jobs.md](../../benchmarks/index-jobs.md)).

- **All folders are read and checked first, without the writer.** Damaged data still stops everything before anything is changed. What happens to the folders is decided from that (`FolderChanges`).
- **Then 500 folders at a time change,** each step in a transaction of its own. Each folder is read again in it, because a check may have changed it since: one that went missing doesn't start `indexing`. A label goes in between.
- **Only one job change runs at a time.** A second one waits for the first, as it did for the transaction.
- **chidori can quit between two steps.** The job is saved at such a moment that nothing new has to be stored for that:

| | Order | After quitting in between |
|---|---|---|
| Queuing | Folders that a job leaves out when it goes on, because they are `indexed` or failed, become what they would be after a pause. Then the job is saved, and then its folders become `indexing` | Without the job, a check or an automatic job looks at those folders. With it, starting the job does the rest |
| Starting | The folders, then the job | The job is still queued or paused, and starting it does the rest |
| Pausing | The folders, then the job | The job still says that it runs. chidori pauses such a job anyway, which does the rest |
| Abandoning | The folders, then the job is deleted | The job is still there. Abandoning it does the rest. Resuming the user's own job chooses all its folders again |

- **An automatic job names only the outermost of its folders,** because it covers everything inside them anyway. Before, it named each one, which took thousands of rows.
- **Not chosen: all folders in one statement.** Without reading anything, SQLite alone needs 170 to 380 ms to write 48,000 folders.
