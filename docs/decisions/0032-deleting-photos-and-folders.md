# 0032: chidori deletes photos and folders when I order it

- **Status:** That chidori deletes files: accepted on 2026-12-30 by the maintainer. How: designed by the agent the same day, after an independent review of a first draft. Nothing is built yet, and the trial on the NAS ([#1227](https://github.com/nledford/chidori/issues/1227)) can still change it.
- **Date:** 2026-12-30
- **Decides:** how photos, videos and folders are deleted from the NAS and from the catalog ([#1226](https://github.com/nledford/chidori/issues/1226)). It changes system invariant S1.

## Context

- Rejected means "to be deleted later" ([decision 0025](0025-ratings-and-rejected-photos.md)), but chidori deleted nothing, on purpose. Finder is the only way today, one photo at a time.
- Deleting is the only thing chidori does that nothing in chidori can take back. Two mistakes count: **another file goes than the one the user meant,** and **the catalog says something else than the NAS.**
- The NAS is backed up apart from chidori, so a file deleted by mistake can still be brought back from there.

## Decision

**chidori deletes a photo, video or folder only when the user orders it, and only what he chose.** Until that is built, it deletes none.

### 1. An order is a fixed list

- **Never by itself.** No check, index job, search for copies or clean-up orders anything.
- **What is on the list:** for each photo its ID, folder and name as spelled on the NAS, size, time, fingerprint, and what the user added. No rule or filter is asked again later. If a photo isn't on the list, it can't go.
- **What never gets on it:** a missing photo; one whose name exists twice in different spellings; anything behind a link; and a photo without a fingerprint, until chidori has read it. The question counts them.
- **Only what looks selected in the window (S9).** In Loupe view too, that is all selected photos, and not only the one shown large (decided by the maintainer on 2026-12-31). At most 100,000 photos, because chidori keeps no details of larger selections.
- **The question says what goes:** how many photos and videos, in Loupe view too, how much space, how many have a label, stars or keywords, and that this can't be undone. Return cancels.

### 2. Right before each file goes, chidori makes sure that it is the one

- The volume is the one of the order: the same server and share, and the same file system as at the start.
- The folder has exactly one entry with this name, spelled as on the list, and it is no link.
- Its size and time are those of the list, **and its fingerprint is read now** and is the same. That finds another photo with the same size and time, and takes about as long as looking at the file.
- chidori ends its own reads of the file first.

Anything else, and the file stays, with the reason.

### 3. Gone means confirmed gone

A call that returns without an error proves nothing, and neither does "not found" once: an outage gives that answer too ([decision 0016](0016-nas-connection-checks.md)). A file counts as gone only if chidori doesn't find it anymore, with a check of the connection before and after.

- **Then, in one transaction,** the photo leaves the catalog with what was added to it, and its entry on the list becomes `gone`.
- **If the call hangs or nobody can tell,** the entry is `in doubt`. The NAS may still carry it out. chidori waits until the call has ended or the volume was mounted again, and then looks.

| State | Means | Goes on to |
|---|---|---|
| `pending` | Nothing has happened | `in doubt` |
| `in doubt` | Saved **before** the call, so a crash can't hide it | `gone` or `kept`, only after a look at the NAS |
| `gone` | The file is gone, and so is the photo in the catalog | – |
| `kept` | The file is there, with the reason | – |

### 4. Nothing else runs meanwhile

From the start of an order until it has ended, also after a crash, no check, index job, matching or reading of fingerprints runs. Otherwise a check could take a deleted photo for a moved one and hand its label to a copy.

The photos on the list can't get labels, stars or keywords, and undo leaves them out. All others can.

### 5. After a crash, chidori looks first and then asks

Before anything else reads the folders, chidori looks at each entry that is `in doubt` and settles it. That deletes nothing. Then it says how many are left, and goes on only if the user says so, with all of section 2.

**A catalog restored from a backup never goes on with an order.** It only settles it.

### 6. Folders

- The folder is listed on the NAS down to the last level right before the question. **Files that chidori doesn't show are named,** and count as chosen only then.
- Files go one by one as above, for the others by size and time. A folder is removed only when it is empty, from the inside out. There is no call that deletes a folder with contents.
- If something new is there, or something was kept, the folder stays, and chidori says why.
- A folder with missing photos that have a label, stars or keywords stays in the catalog as missing, with these. They may only have been moved.
- Never the root folder or a volume.

### 7. Undo, backup, log

- **⌘Z says that deleting can't be undone.** It doesn't take back an older change instead without a word. Older changes of photos that are gone leave the history.
- **The catalog is backed up before the first order of a day,** and each deleted photo counts as work for the next backup ([decision 0014](0014-backup-schedule-and-retention.md)).
- **The event log has each order,** with numbers and without names.

### 8. Where it lives in the code

| Part | Where |
|---|---|
| `DeletionOrder`: who gets on the list, the states and their order | Domain, without any I/O |
| Port that removes one known file or one empty folder, and reports how a call that hung has ended | A port of its own. `FileSystem` stays read-only |
| Orders and their entries | Two tables in the catalog. Triggers refuse other changes of state |
| Carrying out, settling, stopping | One actor in the services |

The triggers that keep photos with labels, stars or keywords let a photo go only if its entry is `in doubt` in the same transaction. So no other place in the code can.

## Alternatives not chosen

- **A trash folder of chidori's own,** which it empties later. It would bring ⌘Z back and is the safest in theory. But each file is then changed twice, moving needs all of 0.5, and no space becomes free until later. Because the NAS has a backup, that is too much for what it adds. If the trial finds that the NAS has a Trash, chidori uses that one.
- **Moving rejected photos into a folder** and deleting that in Finder. The maintainer declined it.
- **Giving the file a name of its own before looking at it for the last time,** so that no other program can replace it in between. That gap is a few milliseconds, and a file that stays would have been changed.
- **The record of file steps from 0.5** (#715, #718). A renamed file can be in two places, and undo needs the way back. A deleted one is there or it isn't, so a list with four states is enough.
- **A missing rejected photo doesn't hand "rejected" to a copy that turns up.** Proposed by the review. A match means the same picture, which the user has rejected, and he sees it before he deletes it.
- **Taking photos only out of the catalog.** The next check would find them again, without their labels.

## Order

Between 0.3 and 0.4, decided by the maintainer on 2026-12-30: protecting labels comes first, because both change how checks work. It doesn't wait for 0.5. First Delete Rejected Photos…, because each of these was marked by hand before, then selected photos, and folders last.
