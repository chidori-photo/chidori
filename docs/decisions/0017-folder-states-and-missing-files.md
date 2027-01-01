# 0017: Folder states, missing files and the catalog schema

- **Status:** Accepted — 2026-12-22. Amended the same day: replaced photos (section 4), new folders inside chosen ones (section 6) and a new first migration (section 7). Amended 2026-12-23: [an item stands for one photo](#8-an-item-stands-for-one-photo), also when its file is replaced (section 8), and when checks start by themselves (section 4). Amended 2026-12-24: what `indexing` means while a folder waits (section 1), the order of a job (section 1), and how matching reads new photos and follows them into taken places (section 4). Amended 2026-12-25: [twins](#twins), photos that look alike to a listing (section 8), and checks [without ffprobe](#without-ffprobe) (section 4). Amended 2026-12-26: what is checked [after an outage](#after-an-outage), [two kinds of checks](#two-kinds-of-checks), so that every folder is looked at, which photos others wait for, what follows [after opening a folder](#after-opening-a-folder), and that photos that [can be copies](#copies-first) are read before the rest (section 4). Amended 2026-12-27: an index job tries [slow folders](#slow-folders) once more (section 2). Amended 2026-12-27: a check of [chosen folders](#chosen-folders) (section 4). Amended 2026-12-28: right before a match, chidori looks whether [the original is back](#original-back), and it recognizes a large move [in steps](#steps) (section 4). Amended 2026-12-28: a labeled photo that comes back is also read if it only has [copies](#twins) (section 8). Amended 2026-12-29: a check after a [picture that shows another file](#pictures-of-other-files) (section 4). Amended 2026-12-29: a check of all folders lists only [changed folders](#changed-folders) and a part of the others, and comes every 4 hours (section 4). Amended 2026-12-30: matching [asks folders first](#asks-folders-first) and looks up fewer photos, and a label [waits for changed folders](#waits-for-changed-folders) (section 4). Amended 2026-12-30: a [place that can't be looked up](#unknown-places) holds up labels in one check (section 4). Amended 2026-12-31: photos of sizes that [have to wait](#waiting-sizes-not-asked) are looked up only once something can be decided about them (section 4). Amended 2026-12-31: an index job changes [a few folders at a time](#9-an-index-job-changes-a-few-folders-at-a-time) (section 9). Amended 2026-12-31: after 50,000 photos, reading goes on [a moment later](#a-moment-later) (section 4). Amended 2027-01-01: a [folder that couldn't be read](#unread-folders) holds up labels too (section 4).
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

**The order of a job:** it reads a folder, then everything inside it, and only then the next one, in the order of the folder tree in the window (`RelativePath.isBeforeInTree`). So the first folders can be used while the job goes on. The maintainer decided this on 2026-12-24 ([#401](https://github.com/chidori-photo/chidori/issues/401)); before, a job went level by level, and a folder with several levels was done only near the end. No order is stored: resuming sorts what is left in the same way. The number of folders found keeps growing for longer, because later ones are found later. Rescans keep their own order (section 4).

### 2. One bad folder doesn't stop a job

- When a folder fails and the connection check passes, record the failure and continue, unless it is the first time that it took too long ([slow folders](#slow-folders)). Skip everything inside that folder for the rest of the job, also after resuming; those folders follow the stop rule.
- **A job completes** when no folder in its scope is still `indexing`. Failed folders don't hold it up.
- **Missing folders are never in scope,** and neither is anything inside them. Queuing and resuming skip them, and they don't count as remaining or in a folder's mark (#158).
- After five failed folders in a row, interrupt the job, even if the connection check passes. The five stay recorded as failed.
- **Resuming skips failed folders.** Otherwise the same five would stop it every time. Queuing a job clears the failure of every folder in its scope first. Try Failed Folders Again queues the failed folders, and is offered when no job of the user's is active.
- Everything that isn't about one folder, such as a full disk or damaged catalog data, still interrupts the job.
- **Abandoning a job deletes it.** Its folders follow the stop rule. Every folder in its scope that was never completely indexed is no longer chosen, whatever its state. Only a queued or interrupted job can be abandoned.
- A folder found by a job is in its scope even if the tree already listed it as `notIndexed`, so the job indexes it too.

#### Slow folders

Decided and built on 2026-12-27 ([#859](https://github.com/chidori-photo/chidori/issues/859)). A folder often takes longer than the time limit only because the NAS is busy just then.

- **An index job tries a slow folder once more,** after everything else, one after the other in the order in which they were slow. Only one whose listing passed the time limit while the connection check says that the NAS answers. Any other failure is recorded at once.
- **Until then it isn't a failed folder.** Nothing is recorded in the catalog: it stays `indexing`, and so does everything inside it, which isn't read before it. So the job can't complete, and the folder isn't counted as done. If it takes too long again, it fails as described above.
- **The rule of five in a row counts it like a failure in both tries,** but each folder only once. If the first try of five pauses the job, resuming it reads the other folders first, so it always gets on.
- **An interrupted try doesn't count.** After a pause, an outage or quitting, resuming leaves the slow folders for the end and gives each the one more try that it still has to get. A new job begins anew.
- **Which folders are slow is remembered in the app's settings** (`SlowFolderStore`), with the number of the job, and not in the catalog. That would have taken a migration, for something that matters for minutes and that nothing of the user's depends on. The catalog has what lasts: a folder that took too long twice is a failed one, and resuming skips it. If the settings are lost, an unfinished job tries a slow folder one time more than it had to.
- **The number of the job doesn't say which catalog it is from.** After restoring a backup from the middle of a job, a few folders could be tried once instead of twice. That is accepted: they show up as failed, and Try Again reads them.
- **Checks for changes don't do this.** A folder that is too slow becomes `stale` there, and the next check looks at it again anyway.

### 3. Missing files and folders

A folder's contents are compared with the catalog in the same way by index jobs and rescans.

- An absent file or folder is marked missing only after its own lookup, as decision 0016 requires. "Not found" counts, and so does finding something of another kind under that name, such as a file where a folder was.
- **A file whose size or modification time the NAS doesn't say** counts as one that couldn't be read, never as missing or as another file. Its item stays as it is. A new one gets no item until a listing says both, and other files go on without it. If the connection check fails, it is an outage.
- **A folder is found missing** when its parent is listed, or when listing the folder itself finds nothing there. If decision 0016 can't confirm it, because nothing has been indexed yet, it is recorded as failed (`unreadable`) instead.
- **A missing folder** takes everything inside it along, folders and items. No further lookups are needed below it. An `indexed` folder becomes `stale`; one that was `indexing` follows the stop rule.
- <a id="missing-in-steps"></a>**A large one goes missing in steps** ([#903](https://github.com/nledford/chidori/issues/903), 2026-12-31), of 500 folders and items each. Before, it was one transaction, and a label waited until all of them were marked ([missing-folders.md](../benchmarks/missing-folders.md)). A label, a folder that the user opens or a pause can come in between, and chidori can quit there.
  - **From the inside out:** the folders in it first, then its items, and the folder itself last. So nothing is ever present inside a missing folder, and what is saved at any moment is what a check could also have found: some photos are gone from a folder, or some folders are gone.
  - **Nothing remembers where it was.** The folder still counts as present, so the next check or job finds out again that it is gone, and marks what is left.
  - **A folder of which only some items are missing becomes `stale` at once.** If it is back before the rest was marked, it can have the same modification time as before, and a check would leave it out ([changed folders](#changed-folders)).
  - **All folders inside are read and checked before the first step,** so damaged data still stops it before anything is changed.
- Nothing is deleted: items, labels and IDs stay.
- **Coming back.** Every scheduled rescan looks up each missing folder whose parent isn't missing. If it is there again, it is no longer missing, it is rescanned if it was completely indexed before, and the missing folders inside it are looked up in the same way. Listing the parent brings it back too.
- **Nothing is there inside a missing folder.** The catalog refuses to save a folder or photo as present in one, new or known, also one that was moved there ([#509](https://github.com/chidori-photo/chidori/issues/509)). It would look present, but nothing would ever check it again. So a folder is always found again before what is inside it. If a folder goes missing after it was expanded, its listing isn't followed up on.
- **A missing item comes back** only if a file at its path has the same size and, to the second, the same modification time. If another item took its place meanwhile, that one follows [section 8](#8-an-item-stands-for-one-photo), without a lookup, because its file was replaced. Any other file there becomes a new item next to the missing one, and matching (section 4) decides whether it is the same photo. Camera file names repeat, so a new `IMG_0001.JPG` must not get the label of an earlier one.
- **The tree** shows a missing folder only if it, or something inside it, has a color label or items. Otherwise it is hidden.
- The root folder is never marked missing. If it can't be found, that is reported as a volume problem.

### 4. Recognizing moved and renamed files

Matching covers the whole library instead of one folder. It runs at the start of every scheduled rescan, for what earlier ones left over, and again when it finishes. Reading what is left (below) also ends with it. It replaces the matching inside a single folder.

- **Every newly created item is provisional**, whether an index job or a rescan created it. So is an item that took over another file (section 8). It stays provisional until it has a fingerprint and was compared. Empty files are never provisional and never matched.
- A provisional item is compared with all other items that have the same size and fingerprint. The **candidates** are those that are missing, not counting missing items that are provisional themselves and have neither a color label nor keywords.
- An item that still counts as present is looked up on the NAS first. This way it doesn't matter which of the two folders was rescanned first. If its file is gone, it is marked missing and is a candidate. If it is there with the same size and modification time, it is just a copy and doesn't count, unless its fingerprint has to be read and is another one ([twins](#twins)). If it changed, the change is handled first (section 8), and the item may be missing afterwards. A provisional item is looked up too if it has a label or keywords and another provisional item has its fingerprint.
- **If another photo is in a place that is looked up, matching follows it.** That photo is new there, so items with its size and fingerprint are looked up as well, also if its size had its turn already. What they lead to is followed in the same way, before any label, rating or keyword moves. So photos that swap places or move up one after the other keep their labels, whichever folder is checked first ([#479](https://github.com/chidori-photo/chidori/issues/479)). It happens in the same check, because the next one can be a day away. If a missing copy has the same content as the photo that is found, there are two candidates. Then it gets neither label, as for any two candidates, and both stay with the missing items. It ends, because a place leads further only once, unless its photo is replaced again meanwhile.
- **It is a move** when there is exactly one candidate, and exactly one provisional item that isn't missing has the fingerprint. The candidate takes over the new path and technical details, keeps its ID, color label, keywords and date added, gets the keywords of the provisional item too, and that one is removed, all in one transaction.
- <a id="original-back"></a>**Right before a label, rating or keyword moves, chidori looks once more where that could be wrong** ([#1024](https://github.com/chidori-photo/chidori/issues/1024)). A photo that a check marked missing can be back since, with its folder or alone, and nothing has looked there yet. A new copy in a folder that is opened then looked like the moved photo and got the label for good. The rule is in `CatalogIndexer.match`, the only way to a match, so it holds for every kind of check.
  - **Three looks, in this order:** the places of the missing photo's present [twins](#twins), because it can be in one of them unnoticed; the new place, if that has a twin; and last the old place.
  - **A match that moves nothing the user added needs none of them.** Nothing can end on the wrong photo then, and thousands of moved photos don't wait for a lookup each. If the user gives one of the two something after they were read, the catalog refuses the match in its own transaction. The new photo stays new, and the next check looks.
  - **20 matches at a time are looked up and then saved.** Opening a folder in between loses only the lookups of the last 20. Finding out that the old places are empty goes [in steps](#steps) too.
  - **If the folder is missing too, only the outermost missing folder is looked up,** once for these 20. So a renamed folder takes one lookup for 20 labeled photos. Otherwise each labeled photo takes one.
  - **What is gone is confirmed as in section 3,** with a connection check before and after all lookups in a folder. If nobody can tell, nothing is matched, and the new photo stays new until the next check.
  - <a id="opens-the-file"></a>**What seems to be gone is opened, not only looked up** ([#1246](https://github.com/chidori-photo/chidori/issues/1246), 2026-12-30). After a look, the Mac can give the same answer again for a while ([measured](../benchmarks/folder-times.md#what-the-mac-remembers)). If something asked while the photo was away for a moment, it still looked gone when it was back, and its label went to a copy for good. This holds for every folder before it is marked missing, too.
    - **If the path can't be opened, its names are opened one after the other,** from the volume's folder on. If something looked while a folder in it was away, the Mac says for about 3 seconds that nothing in it is there, also to whoever opens a photo. The name that is opened itself is always asked for ([measured](../benchmarks/folder-times.md#what-opening-says)).
    - **It is only gone if looking it up says so too.** Opening can say "not found" also if the NAS refused to answer, and the last name is always one for which it does. If the two differ, nobody can tell, nothing is matched, and the next check looks again. The answers differ for 30 seconds or so.
    - <a id="not-opened"></a>**What is there but can't be opened is only looked up, and that counts only the second time** (2027-01-01), such as a file or folder without permission, one that another program on this Mac has locked, or a socket. In the old place of a photo, it is something else if it isn't a file or has another size. But the Mac can still say the size of a file that was there before, and what can't be opened can be the photo itself. So the first such answer only makes the label wait. If the NAS says the same when it is asked at least 45 seconds later, that can't be from before the first answer, and the label moves. That is mostly in the next check. Without this, the label would wait for as long as that file is there.
      - **Remembered only while chidori runs,** as for a [place that can't be looked up](#unknown-places): after quitting, the label waits once more. So it does if the photo was found in between and is gone again, or if something else is there than the first time.
      - **What goes on waiting:** the label of a photo whose old place has a file of the same size that can't be opened, because that can be the photo. So does one for which the NAS takes too long to open the file, or doesn't say what is there.
      - **What is left:** if the photo itself is back only after the first answer, can't be opened, and the Mac still says the size of the other file, a copy gets its label. It has the same content.
      - **A folder that a listing no longer shows** isn't marked missing as long as it is there and can't be opened. The one above it is listed in every check.
    - **What it costs:** three round trips instead of one for each photo or folder that is gone, and up to one more for each folder above it (calculated, not measured). A check that finds nothing gone or replaced opens nothing, and neither does labeling.
    - **Photos that seem to be gone are opened only when a label rests on it:** right before a match moves one, and if the photo is a [twin](#twins) of one whose label is about to move. A check that finds photos gone only looks them up, as before. Otherwise, at 30 ms for each answer, 100,000 deleted photos would take at least 100 minutes more. A photo that is wrongly marked missing keeps its label, and is found once its folder is listed, [within a week](#changed-folders).
    - **Shortly after a folder was deleted or renamed, it can still seem to be there,** because macOS doesn't ask the NAS when it opens a folder that it knows. The next check finds out.
    - **What seems to be another file is opened, too** (2026-12-31): the file in the old place before its size decides, and that of a photo that counts as present, such as a [twin](#twins), if looking it up shows another size or time than the known one. For about 30 seconds, the Mac can go on saying those of a file that isn't there anymore. Then a photo that was back counted as gone, and its label went to a copy for good. For the file in an old place, this takes one or two round trips more than looking it up, and one more if it can't be opened. That is only so while a label is about to move. For a photo that counts as present but seems changed, it takes two or three more, because it was looked up before. That is so whenever matching or the check of [twins](#twins) looks at such a place, also if no label is about to move, but the file there is read then anyway. All others cost nothing more (calculated, not measured).
    - **Still only looked up:** whether a photo that counts as present is still in its place, as long as its size and time seem to be the known ones. A labeled photo that the Mac wrongly says is still there doesn't lose its label for that: its fingerprint is read there, because the new photo is like it, and that fails. So nothing is decided until the next check.
  - **What is back counts as present by the usual rules.** A folder is found again and checked, also if chidori only reads what is left, and then everything is compared once more. A photo in a folder that isn't missing comes back alone. Either way, the copy becomes an ordinary item.
  - **Another file in the old place** is the original only if it has its fingerprint, which is read if the size is the same. With another time, the missing item can't come back for it (section 3). The copy gets nothing all the same, and the label returns to the file once its own folder is checked.
  - **A new file in the old place itself,** also under a name with other case, needs no lookup.
  - **What is left:** a photo that comes back between the look at its old place and the save isn't noticed. In between are only the other lookups of the same 20, their connection checks, and reads of files with the same size in old places. How long that takes on the NAS wasn't measured. It is longer if the NAS is slow. For a twin that takes the new place, the reads of the other new places come on top. Twins are read once in each round of matching, so one that changes places later in the same round isn't noticed either. That can take long if there are many matches. A round never goes on after an interruption: the next one reads them again.
  - **Undo doesn't know about this rule.** If a photo lost its label before it went missing, a copy can be taken for it. Undoing that then gives the label back to the copy, which has the same content.
  - <a id="failed-twins"></a>**A twin that can't be read holds up the label, but only in one check** ([#1029](https://github.com/chidori-photo/chidori/issues/1029)). The missing photo can be in its place, and one slow answer of the NAS must not give the label to a copy for good. In the next check in which it fails again, it holds up nothing, because a damaged file would do so for good. Then a copy can still get the label of a photo that is in the place of an unreadable twin. Only the matches of its own missing twins wait, not others of that size. Once it can be read, by matching or by a check of its folder, a later failure is a new one. A check that goes on after an outage is still the same one. This is remembered only while chidori runs, so after quitting it can hold up a label for one more check. In the catalog it would take a migration, for something that delays a label by one check.
  - <a id="unknown-places"></a>**A place that can't be looked up holds up every label, rating and keyword, but only in one check** ([#1274](https://github.com/nledford/chidori/issues/1274), 2026-12-30). Before a label moves, the places of other photos are looked up, because the labeled one can be in any of them. If the NAS refuses that, doesn't say the size or time, or doesn't confirm that a photo is gone, nobody knows even how large the file there is. Before, only photos of the size that had been there waited. A label of another size went to a copy, although either file could be the one that was moved, and one of the same size waited for good if the place could never be looked up.
    - **Which places:** only those that matching looks up: of photos that a new one is like, and of all photos in a folder that says another time when it is [asked again](#wait-for-the-cache). Not those of [twins](#failed-twins), which are looked up only for their own missing photo. A file that is there with its size and time but can't be read can only be a twin, so it holds up only the label of a twin.
    - **What waits:** only a match that would move a label, rating or keyword. Moved photos without any are recognized at once.
    - **Several new copies of a labeled photo wait too** ([#1335](https://github.com/nledford/chidori/issues/1335), 2026-12-31), although its label moves to none of them. Before, they became ordinary photos at once. If the next check found a third one in that place, it was the only new one and got the label, although each of the three can be the moved photo. They wait as long as a single one would, so in one check, however many there are and whatever is added to them.
    - **Until when:** the next check of all folders, or one of chosen folders. Reading what is left counts as the same check, because it lists no folder and may not look at the place again. If the place is looked up after all in the meantime, the label waits no longer. But nothing looks there again only for this label.
    - **Nothing waits for good because of this.** A place that fails again in the next check holds up nothing, until it could be looked up once. And each photo waits in only one check, whichever places fail, because in a large library each check can have another one. Only if a [folder that couldn't be read](#unread-folders) was among them, it waits longer. If it is found and goes missing again, it can wait once more, also if no check saw it there: the catalog has another time for when it went missing, unless the clock of the Mac was set back behind the last complete check. A check that is stopped or fails while it matches doesn't count, neither for the place nor for the photo. After that, a copy can get the label of a photo that is in such a place. It has the same content. Both are remembered only while chidori runs, so after quitting, a label can wait once more.
    - **What the user sees:** the label stays with the missing photo, and the new one has none yet. Checking again moves it. A folder that can't be read at all is marked in the tree.
    - **What it costs:** the first time in a check, everything that a label needs before it moves, but its own last looks: folders are [asked again](#wait-for-the-cache), and what they say is looked up. Each later matching of the same check leaves the label out and does none of this for it. The next check compares it anew. With 20,000 labeled made-up photos, 2,000 of them moved, and a pretend NAS that answers at once, both checks together had 4,006 lookups instead of 4,001, and took 10.5 s instead of 5.0 to 7.2 s (debug build, 2026-12-31, one or two runs, other builds running).
    - **New photos like the one that belongs in that place** wait as long as nobody can tell whether it is there, also if it can't be read. Each can be that photo, which may have a label of its own. So a missing copy of it keeps its label as well. That ends once the place can be looked up, or its folder is found missing.
  - <a id="unread-folders"></a>**A folder that couldn't be read before holds up labels until it was tried again** ([#1386](https://github.com/nledford/chidori/issues/1386), 2027-01-01). It is `stale`, and nobody knows what was moved there since. Before, if a labeled photo was, and a copy of it turned up elsewhere, the copy got the label for good, also if the same check could read the folder a moment later.
    - **A check of all folders tries to list it before a label moves,** as it does [changed folders](#waits-for-changed-folders). It does that each time, however often the folder failed. If both photos are found then, the label goes to neither. If the folder still can't be read, the check goes on without it, also as for changed folders, so nothing waits for good.
    - **For whatever doesn't list it, it is a place that nobody can look up:** a check of other folders, and reading what is left, also after the user has opened a folder. It holds up every label that one of them could move, however many of them come before the next check of all folders. Once that has tried it, it holds up labels again only after it could be read: otherwise, one that can never be read would do so for good. The first version let it hold up labels in one of these checks only, as [other such places](#unknown-places) do. Then the second check gave the label to the copy for good, and so did a check that found the copy of another photo in the same folder later.
    - **Until when:** until the folder was read, whatever did that, is found missing, or is left to an index job, or until a check of all folders has tried it after the label began to wait. That is due at most 4 hours later, or a day after Stop Checking. If another folder couldn't be read meanwhile and holds up labels, those that wait already do so for that one too. A later check finds out quickly that a label still waits, and looks up nothing for it.
    - **A check of all folders that is stopped** counts only for the folders that it had tried by then. So labels would wait for good only if every such check ended before it got to the folder. Folders that seem changed come first, and among the others those whose last check is the oldest. One that couldn't be read keeps that time, so it gets its turn earlier each time.
    - **Quitting:** which labels wait is remembered only while chidori runs, and so is which folders have held one up. So the first check after that begins anew, and the label waits for the next check of all folders again. One that was under way goes on, and tries the folder in any case.
    - **It keeps its turn among the other folders,** and labels wait until all of those are listed. The random test showed why: when it was listed with the changed ones, a label moved to the photo in it, although another new one was in a folder that doesn't say its time.
    - **What it costs: one such folder anywhere delays every label, rating and keyword in every check of all folders,** not only those of photos that could be in it. They follow at the end of the check, and not once the changed folders are listed. All of these numbers are calculated from the 3 to 5 hours for all 48,000 folders, not measured: a daily check lists about 8,000 of them, so labels follow 30 to 50 minutes later. One of those every 4 hours lists about 1,300, so it is 5 to 8 minutes. If an index job of indexed folders is abandoned, all that it hadn't got to are `stale` and listed in the next check. 24,000 of them take about 1.5 to 2.5 hours, and labels wait for that.
    - **What it doesn't cover:** if a check of all folders can't read the folder either, or can't read one that was in order until then, a copy can get the label of a photo that is in there. It has the same content. Waiting for one more check would contradict what was decided for changed folders and for [photos that a check can read although their folder can't be listed](https://github.com/chidori-photo/chidori/issues/640). The same can happen to a label that had waited before because of a place that couldn't be looked up: it doesn't begin to wait for the folder. Nor are folders covered that were never completely indexed, or that wait for an index job, because no check reads those.
  - **Twins after the first 1,000 of a photo aren't read,** and hold up nothing. The limit is for each photo that a match would move. Before, it was for all 20 of a step, so one photo with very many twins could take it from the others, and a copy then got the label of one of those.
- <a id="steps"></a>**A large move is recognized in steps** ([#1029](https://github.com/chidori-photo/chidori/issues/1029), 2026-12-28). Before, all old places were looked up, then all were confirmed, and only then something was saved. With an interruption every 200 lookups, 600 moved photos never got their labels. Now everything that was finished stays, also after quitting:
  - **What is gone is saved after at most 60 places,** which takes up to 120 lookups. A check that lists the old folder saves the missing photos in the same steps, with a connection check after each. That comes before the new and changed files of that folder, so if it ends in between, a photo renamed within the folder can show as missing until the check goes on.
  - **A few file sizes are looked up and done, and then the next ones.** So new copies become ordinary items on the way too, and aren't looked up again, and moved photos without a label, rating or keywords are recognized.
  - **What moves a label, rating or keyword waits until all sizes of the round were looked up,** with everything that this leads to. Any of those places can have the missing photo, and then the new one may be a copy. After that, it goes 20 at a time. The first version of the steps matched each size at once. Then a copy got the label of a photo that had moved into the place of another one, or not, depending on the sizes of the two and on where the check had been interrupted.
  - <a id="remembered-lookups"></a>**What an interrupted round has looked up still counts,** or a check would never get through more old copies than it can look up between two interruptions. What has changed somewhere is in the catalog anyway. Where nothing had changed, that is remembered (`RememberedLookups`), and it is used for a new photo only
    - if that one was known before the lookup. So a photo that arrives with a copy during an interruption is found;
    - and, before a label, rating or keyword moves, if no photo has left its place since, whoever noticed that: matching, a check, opening or expanding a folder, or reading a photo that was just labeled. So the missing photo is also found if it was in a place that wasn't looked up yet, and moved on to one that was.

    Otherwise all these places are looked up once more, also those whose own new photos are done by then, and that is remembered in the same way. All of it is forgotten once matching finishes, when a check of all folders begins (one that goes on after making way keeps it), when an index job starts, when the volume is lost and when chidori quits.
  - **What that can't see:** while a check is interrupted, the missing photo gets from a place that chidori doesn't know, such as a folder outside the library, or from one that wasn't looked at yet, into a place that was looked up. If chidori knows the place that it left, that is noticed, unless the photo that had been there before is put back, with its size and time, before anything looks. If it isn't noticed and the same check goes on, a copy that was new before the interruption can get the label. That is accepted, because the copy has the same content. The same could always happen while a round looks from one place to the next, but interruptions give it more time.
  - <a id="deleted-while-making-way"></a>**A labeled photo that is deleted while a check makes way keeps its label.** It needs a new copy that no check has compared yet, and a check that is interrupted at least twice: the original was looked up before, so the copy is compared by that answer and becomes an ordinary photo. The label then stays with the missing photo, and the copy doesn't get it by itself, also not later. It never reaches a wrong photo, and it isn't lost: the missing photo still has it. Looking each labeled photo up once more was built and given up on 2026-12-31 ([#1326](https://github.com/nledford/chidori/issues/1326)): with 11 to 20 labeled photos of the same content and an interruption every 10 to 15 lookups, a check never got to its end, and then no label followed anywhere. A version of about five lines that leaves such a copy new is described there.
  - **A new copy of a photo that is there hundreds of times** therefore delays the labels of the others, but over several parts it gets done.
  - **Photos with more than 60 unread twins come last,** each alone. One of them gets its label only if the check has time to read all its twins at once: what was read before an interruption can be wrong by the next time. Until then it holds up no other label. But a check of all folders matches before it lists any folder, so while interruptions come faster than those reads, it doesn't get to the folders.
  - **Listing the old folder once was the alternative.** It would save one of three lookups for each photo that is gone, 1,201 instead of 1,800 for 600 photos. But each absent file needs its own lookup all the same ([section 3](#3-missing-files-and-folders)), so without steps nothing would be saved after an interruption either, and it would add a second way to compare a folder. For one photo that left a folder of thousands, it would read the whole folder instead of one name, and each interruption would repeat that.
  - **Counted with made-up photos and a pretend NAS on 2026-12-28.** All photos have a label, and each is found gone, confirmed, and looked up once more right before its label moves. Without interruptions there were as many lookups before the steps, but the connection checks read 62 files for 600 photos and 1,002 for 10,000. With an interruption every 200 lookups, no label had followed after 25 parts.

    | Moved photos | Interrupted | Parts | Lookups | Files read by connection checks |
    |---|---|---|---|---|
    | 600 | never | 1 | 1,800 | 80 |
    | 600 | every 200 lookups | 13 | 2,540 | 93 |
    | 10,000 | never | 1 | 30,000 | 1,334 |
    | 10,000 | every 200 lookups | 218 | 43,580 | 1,582 |
    | 600, each with an old copy | never | 1 | 2,400 | 100 |
    | 600, each with an old copy | every 200 lookups | 19 | 3,720 | 108 |

    Letting each size's labels move at once took fewer: 10 parts and about 2,000 lookups for 600 photos, 167 parts and about 33,400 for 10,000. Besides, a round now reads the sizes of all moved photos from the catalog before the first label moves. If it is interrupted sooner, it only gets on with what comes before that. With 10,000 photos, a part that moved labels took about 4 s in a debug build; a release build wasn't measured.
- If only the new item has a color label, the kept item takes it over. If both have different labels, they aren't matched and both stay.
- Without exactly one match, the new items become ordinary ones.
- **The catalog decides about labels itself,** in the transaction that saves a file or makes a match, because the user can change labels while files are read and compared. If the labels don't allow a match anymore, both items stay as they are.
- **A label is for the photo that the window shows** (system invariant [S9](../ARCHITECTURE.md#system-invariants)). Matching can change an item's place before the window shows it. So setting or clearing a label names each item with its folder, name, size and modification time as the window shows them, and the catalog compares them in the same transaction. If an item has moved or its file was replaced, nothing is written for the whole selection, the window reloads, and the user has to label it again.
- **Selected items that the window hasn't loaded** can get a label too, for example after selecting a whole folder ([#247](https://github.com/chidori-photo/chidori/issues/247)). [Decision 0021](0021-keywords-in-the-catalog.md#2-which-photo-has-them-after-a-change) says how chidori knows what they were. At most 100,000 items get a label at once.
- Wait for the next pass if the photo like the new one couldn't be looked up or read ([what else waits](#unknown-places)), or if another provisional item of the same size hasn't been hashed yet. A file that was tried and couldn't be hashed doesn't hold up others, and neither does a new one whose size or time isn't known yet.
- **Photos in a folder that failed before it was ever completely indexed don't hold up others either** ([#640](https://github.com/chidori-photo/chidori/issues/640)). Nothing reads them, maybe for good, and a label would never come back to a moved photo of the same size. The catalog knows only the name, size and time of those that the job got to, so if one of them is identical to a labeled photo that is gone, and another copy is in a folder that can be read, that copy gets the label for good, although either could be the one that was moved. The maintainer accepted this in the issue.
- **Photos in a folder that failed only later do hold up others,** because the next check of all folders reads them ([below](#two-kinds-of-checks)). Often only the listing fails. If one of them is a copy, the label stays with the missing photo. If one can't be read then either, it holds up nothing from then on, like any file that was tried, and the label can go to a copy in the same way.

**Nearly all photos can be provisional.** After a first index of 3,500,000 photos, each pass gives 50,000 of them a fingerprint, so almost all stay provisional for about 70 passes ([#455](https://github.com/chidori-photo/chidori/issues/455)). Matching therefore never reads all of them:

- An index holds only the present provisional items with a fingerprint. Matching goes through their file sizes one after the other, and reads at most 200 items at once. It gives way before each read, so opening a folder ends it there.
- Lookups on the NAS still come first, with everything they lead to: for a few sizes at once, and for all sizes before a label moves ([steps](#steps)). Following a photo reads only the items with its fingerprint, not all of its size once more, and also at most 200 at once. Each size is then read from the catalog again.
- A size that has a provisional item without a fingerprint waits, also if that item gets its fingerprint while matching runs. Nothing like it was looked up on the NAS yet.
- <a id="waiting-sizes"></a>**A round goes past the sizes that have to wait** ([#1166](https://github.com/chidori-photo/chidori/issues/1166), 2026-12-29). After a first index, hundreds of thousands of them wait for weeks, and each round read all their photos again. Now the catalog says it for many sizes at once (`SizeToMatch`), and the round reads nothing of these. To find it out, the catalog goes through their photos itself, and a step ends with the size that brings it to 200 photos. So it reads fewer than 200 and those of one more size, of which it reads at most 101: 300 at most. Nothing is remembered, so a size has its turn in the next round after its last photo got a fingerprint, couldn't be read or went missing. Three kinds of sizes are still read:
  - **Those with a place to look up,** because a new photo is like one that counts as present. Another photo can be in that place by now, also one whose own size doesn't wait. If nobody looked, its label could go to a copy. Since 2026-12-31, the round looks only if the folder has no stored time. Otherwise it [asks the folder](#waiting-sizes-not-asked), and only once a label is about to move.
  - **Those with more than 100 photos.** Finding out about them could take long, and matching reads them in steps.
  - **Those with a photo that this check couldn't read.** It holds up nothing, but the catalog doesn't know of it and says that the size waits. So a step ends at such a size.
- That can happen at any moment, because a photo is read as soon as the user labels it (section 8), also one that this check couldn't read. So matching counts the items to compare of a size during the lookups, and again before each later read, each match, and before it makes items ordinary. If the number isn't what its own changes explain, the size waits for the next pass.
- Copies are compared together, and become ordinary items in one transaction. If chidori quit after only one of two, the other would look like the only new photo the next time.
- **Only comparing makes an item ordinary,** and only the one that was compared ([#1116](https://github.com/chidori-photo/chidori/issues/1116)). The catalog checks in the same transaction that the item is still there with the same name, size, time and fingerprint, and changes nothing else about it (`markCompared`). Its file can have been replaced since it was read, also by what this check found itself. Saving a file never makes a new item ordinary, except an empty one, which is never compared, because an index job can have read the item before it became new again.

**A fingerprint counts only for the file that was listed.** Another photo may take the name between the listing and the reading, and its fingerprint would later send the label to it. So the open file must have the listed size and modification time both before and after it is read. Otherwise it gets no fingerprint, and the next rescan reads it. The details, such as the capture date, are read before the fingerprint, so this comparison covers them too.

**What reading proves:** size and time can't tell [twins](#twins) apart, so there only the content says which photo is in a place. Until 2026-12-30, it could be that of the photo that was there before: if chidori had read that one, the Mac gave its content from memory ([measured](../benchmarks/folder-times.md#what-the-mac-remembers), [#1246](https://github.com/chidori-photo/chidori/issues/1246)). Now fingerprints, the details of photos, thumbnails and large photos are read past that memory (`F_NOCACHE`). If macOS refuses that, the read fails, because no fingerprint is better than a wrong one. **Not covered:** the details and thumbnails of videos, because ffprobe and ffmpeg read those files themselves. Their fingerprints are.

**"Same modification time" always means to the second,** also when a rescan decides whether a file changed. An unchanged item keeps the time it has, so a smaller difference is never read or saved again. With a label or keywords, the fingerprint has to agree ([twins](#twins)).

**Hashing** is limited to 50,000 files per pass, about one group, counting failed attempts. It never limits which folders are looked at. The number may change once #112 has measured it. No progress is stored: whatever has no fingerprint is still to do. Folders are checked in the order of their last check, oldest first, so a stopped check continues with the folders it didn't reach.

**8 files at once,** since 2026-12-27 ([#147](https://github.com/chidori-photo/chidori/issues/147), [measured](../benchmarks/fingerprint-reads.md)). Reading one after the other, 830,000 labeled photos would have taken more than two days of open chidori. This goes for all files that a check reads: photos without a fingerprint, [twins](#twins), and new or changed files of a folder.

- **Nothing else changes.** What was read is used in the order in which it would have been read one after the other, so what is decided and saved doesn't depend on which read was fastest. Index jobs do the same with 16 (`CatalogIndexer.readTogether`). A random test compares 8 at once with one.
- **The limit stays exact.** Each read counts when it starts, also one whose result is thrown away because the check ends or makes way. Reads run at most 64 ahead of what was used, 8 times as many as are read at once, so no more than that are lost, where it was one before. While one photo takes long, the others go on until then, for about 1.5 seconds. Another photo in the place of a twin is read twice. So near the limit, the next read waits until it is known whether the ones before need that.
- **After an outage,** no new read starts, also if only looking up a file fails: then the check first waits until the NAS is known to answer. Files that were read after the one that failed are read again by the next check.
- **A fingerprint can wait for a slower read before it is saved.** The catalog compares the item with the file that was read in the transaction that saves it, as before.
- **Photos that just got a label** are still read [one at a time](#fingerprints-for-labeled-and-keyworded-photos), beside everything else.

#### Two kinds of checks

Decided and built on 2026-12-26 ([#633](https://github.com/chidori-photo/chidori/issues/633)). Before, one check found changes and read missing fingerprints in the same loop. At 50,000 it stopped, and the folders after that weren't looked at, for up to 70 passes after a first index. It still counted as finished.

1. **Looking for changes** looks at every folder. Since 2026-12-29 it asks each for its modification time and lists those that changed, and a part of the others ([changed folders](#changed-folders)). With those folders it reads the [twins](#twins) and all files that are new or changed, and at the end the twins that are left and the photos with the size of a missing one. Labeled or keyworded photos without a fingerprint are left to the second one, which begins with them. So it still recognizes moved photos that the user has seen in their new folder before. At the limit it goes on without reading. A new file is then saved without a fingerprint, and only a photo that may have taken the place of a labeled one is still read, because nothing could be decided without that.
2. **Reading what is left** takes photos without a fingerprint from the catalog and lists nothing. It replaces the check for new photos, which listed their folders once more. It has the same limit, and starts minutes later as long as something is left. Once it has reached its limit, it goes on [a moment later](#a-moment-later).

**The order of the second one:** first the photos of [opened folders](#after-opening-a-folder), if there are new ones. Then twins that the first one left, labeled or keyworded photos, those with the size of a missing photo that could be matched or of a new one that waits to be compared. All of these can hold up a label. Then come the photos that [can be copies](#copies-first), and at last all others by folder.

- **It ends.** A file that couldn't be read is left out until the next check of all folders begins, by both kinds, unless it changes. It starts only if a photo is left that wasn't tried. That is known in memory only, so after chidori is reopened, each is tried once more. Before, the time of the folder kept that, but only for folders that were just indexed.
- <a id="copies-first"></a>**Photos that can be copies come before the rest** ([#547](https://github.com/chidori-photo/chidori/issues/547)). Only photos with the same size, width and height can have the same content, and in most libraries few do. In the order of the folders, most copies would be known only after the last of about 70 passes. They are read in the order of their size, so copies follow each other. The other photo counts also if it has a fingerprint already, or is in a folder that can't be read now, but not if it is missing. What is compared stays the same, and so does when a label follows.
  - **The search needs no index of its own.** It goes through `idx_media_items_file_size`, 5,000 photos at a time, and gives way before each step. It reads the dimensions only of photos that share their size. A step can end in the middle of a size, and the next one goes on from there without going through the earlier photos of that size again. Otherwise a library in which all photos have one size would take a minute instead of seconds.
  - **After giving way, it goes on where it was.** The check remembers the size that the search was in, and whether it is done, in memory only. It looks through that size again from its beginning, and through no smaller one. So opening a folder every few seconds doesn't keep the rest from being read. A photo that is indexed meanwhile with a smaller size is read with the rest, or found by the next check.
  - **It ends when the next check of all folders is due,** also if it has found nothing to read.
  - **Each check begins it anew.** With 3,500,000 photos that takes seconds in the background ([move-matching.md](../benchmarks/move-matching.md#finding-photos-that-can-be-copies)).
  - **There is no limit for photos of one size,** as there is for [opened folders](#after-opening-a-folder), because no label waits for the ones after them. If very many photos have the same size and dimensions, as in some raw formats, they take many passes. Smaller ones come before them.
- **Asking the catalog every 5 minutes is cheap enough.** If all 3,500,000 photos have a fingerprint, it takes about a second, in steps of 16 ms at most ([move-matching.md](../benchmarks/move-matching.md#finding-photos-without-a-fingerprint)).
- **Everything else goes first,** because it takes hours or days after a first index, and nobody has asked for it. It makes way for opened folders and index jobs, also for those that start by themselves, and goes on once they are done. Check for Changes ends it and starts at once. When the next check of all folders is due, reading ends by itself, and that check starts right away. After both, reading goes on minutes later with what is left. The second kind saves no time for the volume.
- <a id="a-moment-later"></a>**After 50,000 photos, the next ones are read two seconds later** ([#1053](https://github.com/nledford/chidori/issues/1053), 2026-12-31). Until then, it took five minutes, to leave the NAS to other work. But reading makes way for all of that by itself, and with about two million photos left, it stood still for hours.
  - **It holds for any check that starts by itself, got through and reached its limit,** because only then is it known that more is left. After an outage, a failure or Stop Reading Photos, and once nothing is left, chidori looks again after five minutes as before. So it does after a check of all folders that didn't reach its limit.
  - **Each part still ends with matching,** so no label follows its photo later than before. Between two parts, everything that waits for that gets its turn: a check of all folders that is due, folders to be checked, and index jobs.
  - **Stop Reading Photos holds in these two seconds too,** although nothing is read then. The window can still have shown the button.
  - **The limit stays at 50,000.** With 3,500,000 made-up photos, matching takes 15 to 27 seconds and finding out what to read next 2 to 3 ([move-matching.md](../benchmarks/move-matching.md#between-two-parts-of-reading)). Larger parts would hardly read faster, but labels would wait longer.
  - **What it gives up:** if a folder is just being opened or an index job runs when the two seconds are over, chidori looks again only after five minutes, as before.
- Folders that are missing, have a recorded failure or wait for an index job are left out. Looking for changes tries those with a failure again if they were completely indexed before: it lists them, and at its end it reads their photos with the size of a missing one, also if listing them failed. It keeps the failure until one can be read.
- **Photos of an abandoned job are read too,** by both kinds, although no check lists their folders ([#640](https://github.com/chidori-photo/chidori/issues/640)). Otherwise they would hold up moved photos of the same size for good. If one isn't there anymore, reading it fails, and it holds up nothing.
- **The window says "Reading photos to recognize moves",** because no folder is being checked.

<a id="after-opening-a-folder"></a>**After opening a folder with new or changed files,** the next check begins with these ([#634](https://github.com/chidori-photo/chidori/issues/634)). Opening a folder reads no fingerprints and matches nothing. So a photo that was moved there was shown without its label until a whole pass was over, or until the next check of all folders, up to a day later.

- **It reads all photos without a fingerprint that have the size of such a file,** because each could be the same photo, and then matches the whole library. What it recognizes is shown at once, before it goes on with the rest.
- **A size that more than 1,000 unread photos have doesn't come first.** Only photos in folders that this check may read count. The others take no time now, such as those in a folder whose first indexing failed. In some formats all files have the same size. Reading those would use up the limit of one check after the other, before twins and labeled photos get their turn. 1,000 reads should take about half a minute ([8 at once](../benchmarks/fingerprint-reads.md)). Above that, the photos are read in their usual turn, and the label comes back once all of that size are read. There is no limit for all sizes together: an opened folder with 10,000 new photos of different sizes has them read first, but only once.
- **It starts within minutes,** with the next look at whether a check is due. It is part of reading what is left, or of the check of all folders if that is due, also in a catalog that has none finished yet. If nothing else is left to read, it is a small check of only these files.
- **A check that is running takes these files along.** It makes way for the opened folder anyway, and begins with them when it goes on, also if it has looked at the folder already.
- **It starts also if no fingerprint is missing.** A new photo in the place of a labeled one is read while the folder is opened (section 8), and then only waits to be compared.
- **Unchanged files start nothing,** and neither do photos that are only missing or back. The new place of a missing one isn't in this folder.
- **Stop Checking and Stop Reading Photos hold for this too.** The files are read once checks start again.
- The indexer remembers only their sizes, in memory, until they were read and compared. If the hashing limit is used up before, the next check begins with them. After quitting, they are photos without a fingerprint like all others, and those with the size of a missing photo come first.
- The query that finds the photos of these sizes goes through `idx_media_items_file_size` and takes 63 ms at most, if 500,000 photos share one size ([move-matching.md](../benchmarks/move-matching.md#finding-photos-without-a-fingerprint)). Counting them before goes through the same index, and stops at 1,001.

**A check goes on after quitting.** The first one after an index or an update lists everything, which takes 3 to 5 hours, and chidori isn't open that long every day. The start of a check isn't saved, but the time of the last one is. Whatever was listed since then was listed by this check, or by an index job, and is left out, unless its time has changed since. This needs no migration.

- **It is finished once every folder was looked at since it began,** however long that took. First, a folder that was looked at more than a week ago was due again in the same check. With chidori open for less than 20 to 40 minutes a day, such a check would never have finished, and the fingerprints that are left would never have been read. Now those folders are due again in the next check, a day after this one is finished, and that begins with them.
- After an outage it goes on in the same way, also if the user started it. Check for Changes always begins anew.
- A folder with twins that the limit left keeps its old time, so the next check begins with it. If a labeled photo went missing only after the folder of its twin was looked at, that folder is listed again. Every part of a check sees to that, because an earlier part can have ended before it got there.
- **A new catalog has no time yet.** Its first check begins anew after quitting, with the folders checked longest ago. Only after it has finished once are fingerprints read that aren't urgent.

**Taking turns.** Opening a folder or starting an index job doesn't wait for a scheduled rescan to finish: the rescan gives way between folders, and while hashing between files. The user can stop it at the same points. What it already hashed is kept.

**The folder shown at launch** is checked like one that the user opens, once it is there with the restored selection. The launch doesn't wait for this. There is one difference: if the volume isn't there, the check is left out, and no folder becomes `stale`. It is made up for once the NAS is back ([below](#after-an-outage)).

<a id="after-an-outage"></a>**After an outage,** the open folder is checked by itself if it couldn't be when it was opened ([#113](https://github.com/chidori-photo/chidori/issues/113)). chidori repeats the connection check every 30 seconds, or at once when macOS reports the volume, until it passes. So this also works after a stall, when the volume stayed mounted. Only the open folder is checked, because others are when they are opened. If listing it says that the NAS is gone although the check passes, it is tried once more and not again. This check starts by itself, so [the rule about messages](#outage-message) holds for it too.

**Opening a `stale` folder** checks it like an indexed one, unless an index job recorded why it couldn't be read. The window shows that reason, and every opening would only fail again with another message. Scheduled rescans and Try Failed Folders Again try it again. While a job is paused, opening a `stale` folder doesn't check it either, because it may be waiting for that job, and finding out takes reading all folders.

A rescan that gave way continues by itself, whether it was scheduled or started with Check for Changes. Only finishing, Stop Checking, quitting or losing the volume ends it.

- **When:** once no other rescan or index job runs and the user hasn't opened a folder for about 2 seconds. While they keep opening folders, it continues after about 20 seconds anyway, as soon as the last opened folder has been checked. So a burst of clicks interrupts it only once.
- **With what:** the folders it didn't reach, oldest check first. Folders it checked or couldn't read, and missing folders it looked up, aren't tried again.
- **The hashing limit** covers the rescan with all its interruptions. The count and the folders it is done with are kept in memory. After quitting, the count begins anew, and the folders are known from their times ([above](#two-kinds-of-checks)).
- **What it found** is shown after the opened folder has been checked, and only the parts that changed are loaded again. What matching recognizes at the start of a rescan, or after an opened folder with new files, is shown right away. In a check of all folders, that is without the photos whose label, rating or keyword [waits for changed folders](#waits-for-changed-folders).

**The time of the last scheduled rescan** is saved with the volume when a check has looked at all folders, not when it gives way, is stopped or loses the connection. A new catalog has none, so its first rescan is due.

<a id="pictures-of-other-files"></a>**After a picture that shows another file,** the folder of that photo is checked like an opened one, also if it isn't the open one ([#642](https://github.com/chidori-photo/chidori/issues/642), 2026-12-29). A thumbnail or a large photo is of another file if the one that it was read from has another size or time than the catalog knows (`PictureSource`). A large photo whose file is gone while the NAS answers counts too. The picture itself never changes the catalog: the check decides.

- **At most once a minute for each folder,** and one folder after the other, after those that the user opened (`WaitingFolderChecks`). Otherwise a folder into which another program saves photos would be listed for each of them. What is seen within that minute can't be labeled, and the next attempt to do so starts the check once the minute is over.
- **If the NAS doesn't say** which file it is, nothing is checked before the user tries to change the photo, which he can't. It is often the start of an outage, and a check would only fail too. But an outage can also start a check, because macOS sometimes says then that there is no file ([decision 0016](0016-nas-connection-checks.md)). That does no harm: nothing is marked missing unless the connection check passes before and after.
- **While an index job runs,** the folder isn't checked. The next such picture or attempt tries again.
- **Which file it was** ([#1246](https://github.com/chidori-photo/chidori/issues/1246), 2026-12-31): a photo is read from a file that chidori has opened, and that says its size and time itself. That is never an old answer of the Mac ([measured](../benchmarks/folder-times.md#what-the-mac-remembers)), and the picture is surely of this file. Until then, each file was looked up after it was read, and for about 30 seconds, that could give the size and time of the earlier one. Then the thumbnail of another photo was kept for the earlier one, and a label went to that.
- **A video is opened once more,** right after its thumbnail was made, because ffmpeg doesn't say which file it has read. The same goes for a large photo that someone writes to while it is read. If another file is there, it is read and opened twice: otherwise the file could have been replaced once more between the two, and the picture would be of neither. Nothing notices if the video that the catalog knows was put back in the moment between reading and opening: that would take another look before each thumbnail.
- **What it costs:** the thumbnail of a photo takes a lookup less than before. For a large photo, the open file is asked once more whether someone wrote to it, instead of the lookup. For a new thumbnail of a video, one or two round trips more than the lookup before (calculated, not measured). What is in the cache or in memory takes none.

#### Changed folders

Decided on 2026-12-29 ([#638](https://github.com/chidori-photo/chidori/issues/638)). Listing all folders one after the other takes 3 to 5 hours. A folder has a modification time of its own, which changes when something directly in it is created, deleted, renamed or moved. Asking 48,414 real folders for it, 16 at once, took 85 seconds ([measured](../benchmarks/folder-times.md)). So a check of all folders asks each for its time first, and lists only those that need it (`FolderLook`).

**The order of a check of all folders:**

1. All folders are asked for their times, 16 at once, and one at a time while the user waits.
2. What earlier checks left over is matched and shown. Since 2026-12-30 it comes after the times, because it [needs them](#asks-folders-first). If a folder seems changed, or [couldn't be read before](#unread-folders), no label, rating or keyword moves yet.
3. Folders that seem changed are listed, and the missing ones looked up. What that shows is matched and shown at once, together with the labels, ratings and keywords that [waited for it](#waits-for-changed-folders).
4. The other folders whose turn it is are listed.
5. Twins that are left are read, then photos with the size of a missing one, and the library is matched.
6. Minutes later, photos without a fingerprint are read, labeled ones first ([two kinds of checks](#two-kinds-of-checks)). Before, a check read up to 50,000 of those before it looked at the first folder.

**Which folders are listed:**

| The folder | Listed |
|---|---|
| says another time than the stored one, also an older one | first |
| has no stored time, and says one from after its last check or shortly before | first |
| has no stored time, doesn't say one, or can't be asked | yes |
| is `stale` | yes |
| says the stored time | when it is its turn |

- **A time only decides what is listed, and [what matching needn't look up](#asks-folders-first).** Nothing is ever marked missing, changed or back because of it. Listings, lookups and connection checks decide that, as in [section 3](#3-missing-files-and-folders). A wrong time can only make chidori list too much, or notice something later.
- **All folders are listed within a week.** Each check adds a part of the unchanged ones, those checked longest ago first. A round is planned for six days, because a part can wait for the next check. The part depends on the time since the last check, not on how often chidori is opened, and is that of a day at most. So a check after a holiday doesn't take hours. But if chidori is rarely open, a round takes longer than a week, because days without a check don't count in full.
- **The time is stored with the folder** (`folders.listed_modified_at`, migration `v15_folder_times`) after a listing that left nothing undecided. It is the time from **before** the listing. The issue asked for one that is the same before and after. The one before is enough: a change after it gives the folder another time, so it is listed again, whether or not the listing had the change.
- **Only a time that is at least five minutes old is stored.** The Mac keeps listings for up to 40 seconds and times for up to 10, so a new time can come with an old listing. A time in the future isn't stored either. The time is the NAS's and the five minutes are the Mac's: if the clock of the NAS is more than about 4.5 minutes behind, a new time can look old, and a change that the old listing doesn't show is noticed only when it is the folder's turn.
- **It isn't stored if something is left to do in the folder:** a file that couldn't be read or looked up, a video without ffprobe, a twin at the limit, or a file from the last five minutes, which may still be written. Then the next check lists it again. Photos that stay damaged are tried once more, and then when it is the folder's turn.
- **Whatever makes a folder another one than `indexed` forgets the time.** The table has a CHECK for that. So do an index job, and opening a folder in which that finds a change.
- **Check for Changes goes by the times, too,** so it is over within minutes, and begins with the open folder, which it always lists.
- **Check Folder for Changes, Read Them Now and opening a folder ask for no times.** They always list, because the user may know of a change that no time shows.

**Labels.** A label moves by the same rules as before. What is looked up before that is [below](#asks-folders-first).

- **All labeled photos with a twin are read once a day,** also in folders that aren't listed, because no folder's time says that twins changed places (`isDaily`). The checks in between read only those in the folders that they list.
- **A file that is overwritten in place is noticed within a week, or when its folder is opened.** Before, it was within a day. Until then its label is on the new content. The outcome is the same as before, only later. The maintainer accepted this for labeled photos, too (2026-12-29), because he never edits photo files, and most programs save through a temporary file, which does change the folder's time. Looking up all 850,000 labeled files each day would take about 35 minutes, so that isn't done. This is the one case in which a change is noticed later than before.

**When:** 30 seconds after launch, and 4 hours after the last one ended. Stop Checking still means a day. One that goes on after quitting leaves out the folders that were listed since the last one ended, unless they have changed since.

<a id="unchanged-is-checked"></a>**Whether an unchanged folder counts as checked** for [safe to move](#safe-to-move):

- **For the other folders, yes** (the rule of two days). The rule is about copies that nobody has seen and known ones that are gone. A new file and one that is gone both change the time of their folder. Otherwise nearly all folders would always count as not checked for two days, and the answer would never be yes.
- **For the folder itself and those inside it, no** (the rule of one day). There, only a listing counts, because a photo that was overwritten in place doesn't show. Check Now lists these few folders. The user needs it more often than before.
- **What that gives up:** if another program overwrites a file elsewhere with exactly the content of a labeled photo, nobody knows of that copy for up to a week. If the labeled photo is moved in that time, the label can stay missing or go to the copy, which has the same content.
- **Nothing more is stored for it.** A folder with a stored time was unchanged when the last check of all folders ended (`volumes.last_rescan_at`), or was listed by it. `last_checked_at` stays the time of the last listing.

**Not chosen**

- **Listing only folders with a newer time.** A clock can be set back, and some programs copy a folder's time.
- **Trusting times alone, without the weekly round.** Overwritten files would never be noticed.
- **A time for each look at each folder.** That would write 48,000 rows every 4 hours for something that one time of the volume says.

<a id="asks-folders-first"></a>
#### Matching asks folders first

Decided on 2026-12-30 ([#1180](https://github.com/nledford/chidori/issues/1180)). Matching looks up each present photo that has the fingerprint of a new one, because the new one can be that photo after a move. After a first index, tens of thousands of copies wait for weeks to be compared, and every check looked all of them up, twice. Now a check of all folders asks the folders for their times before it matches anything, and the times answer the question for most of them.

**A present photo isn't looked up if all of this is true** (`CatalogIndexer.hasOldPhotosOnly`):

1. It has no label, rating or keyword, and neither has any new photo like it.
2. Its folder said the stored time in this check. So nothing in it was created, deleted, renamed or moved.
3. So did the folder of every new photo like it. So each of those was there before the time that is stored, which was at least five minutes old when it was stored. Had the photo been moved there, its old folder would have another time by now, and the Mac's cache keeps times for 10 seconds only. These five minutes compare the NAS's clock, which a folder's time is from, with the Mac's, so they hold only as long as the two nearly agree. Those of point 4 are by the Mac's clock alone.
4. chidori itself saved no photo in these folders from five minutes before they were asked until now, and their times weren't forgotten since. Opening a folder can be interrupted after it has saved a new photo, and then the time in the catalog is still the old one.

**How long ago a folder was asked doesn't matter within a check,** also if it made way for hours: what the times rule out happened before the first folder was asked. Whatever came later is in a folder that was listed since, and point 4 excludes that. But each check asks anew, also one that goes on after an outage or quitting.

**Looked up as before:**

- photos in folders that are new, seem changed, have no stored time, don't say it, couldn't be asked or couldn't be read;
- twins of missing photos, and the new and the old place right before a label moves;
- what matching follows from a place with another photo;
- everything in a check of [chosen folders](#chosen-folders), in one that only reads what is left, and in the check of a single folder, because these ask for no times.

<a id="waiting-sizes-not-asked"></a>**No photo of a size that has to wait is looked up either** (`CatalogIndexer.canWaitForLookup`, 2026-12-31), if the catalog has a time for its folder. It doesn't matter whether it has a label, rating or keyword, whether its folder seems to have changed, or which kind of check it is. As long as another new photo of the size has no fingerprint, the round decides nothing about any of them, whatever the lookup says. On 2026-12-30, a check of the real library looked up tens of thousands of labeled photos with a new copy three times each. That took most of its time, and all of their sizes had to wait.

- **As soon as something can be decided about the size, everything is looked up and read as before,** in the same round and before the decision. So a label can't be lost because its copy was compared too soon. The three cases under "Not chosen" have tests.
- **What such a lookup still did for others** is made up for before any label, rating or keyword moves, just as for the photos above: another labeled photo can be in that place. The check waits, asks the folder, and looks up everything in it if the time isn't the stored one. This holds for all kinds of checks. The folder may be asked for the first time then.
- **Without a stored time, the photo is looked up,** as after a first index. Otherwise the first label that moves would have nearly the whole library looked up.
- **In a folder that this check has already listed, photos are looked up as before.** A check of chosen folders or of a single one keeps the stored time of what it lists. If such a folder has changed, asking it would have every photo in it looked up, after a wait of 45 seconds. In a check of all folders, this costs one lookup for each such photo in the folders that it has listed, in each matching after that.
- **What the folder said counts only while the size waits,** if the check makes way and goes on. After that, the photo is looked up, because a folder doesn't say that a photo was overwritten in place.
- **If an interrupted round has begun to look up the photos in a changed folder,** those of waiting sizes there are looked up, too, unless that still counts. The folder isn't asked again until it is done, so nothing else would find a photo that was moved there since.
- **What it saves,** in a made-up library with 34,560 photos in 480 folders, 265 of them labeled with a new copy that waits (`aCheckOfALibraryInWhichMostPhotosAreUnreadLooksUpHardlyAny`): a check looked up 795 names before, and none now. If a label moves, it looked up 797, and now 2, but it asks 265 folders once more. With a copy of the real catalog on 2026-12-31, a check looked up 2,372 names instead of the 79,507 of the day before, and the first changes came after 515 s instead of 778 s, although the NAS answered more slowly.
- **What it costs:** if a label is about to move, all folders with such photos are asked, 16 at once, and the check [waits](#wait-for-the-cache) for up to 45 seconds. Until now, checks of chosen folders and reading what is left never did either.
- **What it gives up:** a labeled photo of such a size that is overwritten in place is noticed only [within a week](#changed-folders), as all others are, and one that was moved or deleted only when its folder is listed or its size no longer waits. Its label stays with it until then. A place that the NAS refuses to look up [holds up other labels](#unknown-places) only if it is looked up.

**Before a label, rating or keyword moves,** the round makes up for what it left out:

- All photos with the same fingerprint are looked up after all, whatever their folders say, and after [the wait](#wait-for-the-cache), too. So a second one that is gone is found, and then nothing moves.
- The folders of all other photos that weren't looked up are asked once more, [after a wait](#wait-for-the-cache). Since the first question, the labeled photo can have been moved over one of them, and then a new one like it may be only a copy. Where the time isn't the stored one, all photos in the folder are looked up and followed, also those like no new photo: the labeled one can be in the place of any of them. What was confirmed counts as [looked up](#remembered-lookups) if the check makes way.
- If a label turns up only after that, or any photo is found gone, or a new one like the labeled one is found, the match waits for another round. That round looks up everything anew and asks these folders again, also after a wait. Without this, a labeled photo that was found gone while the folders were asked again moved its label at once, although some had been asked too early for it.
- <a id="looks-up-instead"></a>**In that next round, a folder's word replaces no lookup anymore** (`RememberedLookups.looksUpInsteadOfBelieving`). While another computer keeps moving photos out of a folder, each one is found gone only after the folder was asked, so no answer would ever be recent enough, and each round would look up the whole folder again. So the photos that were left out are looked up themselves. The folders are still asked, but that only adds to it: where one has changed, all its photos are looked up. Then only a label that wasn't known before the wait needs one more round, and each needs that only once. So a label that was known from the beginning moves in the third round at the latest, however many photos leave, unless the check is interrupted.
- **A label that turns up late moves in the fourth round.** The third still uses lookups from the second, and those are too old for a label whose new photo was only found then. So one more round looks up everything anew. Each such round takes a wait of up to 45 seconds, asks the folders again and looks up every photo that was left out. With 30,000 of them, that is about 3 minutes, going by the 341 seconds that [#1180](https://github.com/nledford/chidori/issues/1180) measured for 58,814 (an estimate, not measured). Another label that turns up during that takes one more, also one that the user gives meanwhile. That is accepted, because it is rare and only takes time.

<a id="waits-for-changed-folders"></a>**Changed folders are listed before a label, rating or keyword moves.** Once a check of all folders has asked for the times, it knows which folders have changed, but not yet what is new in them. A copy of the labeled photo can be there. The random test found that (seed 681): a labeled photo was moved over another labeled one, which is looked up at once, and its label moved there, although a folder with a copy had already said that it had changed. So a match that would move something the user added waits until all folders that seem changed were listed (`ScheduledRescan.hasChangedFoldersToList`). If the listing finds a copy, there are two new photos, and the label stays with the missing one.

- **Photos without any of that don't wait.** Nothing can end on the wrong photo then.
- **It doesn't wait for good, as long as a check gets past those folders.** The wait ends when the check is through with these folders, also if one can't be read, is gone or was left to an index job. In later checks, one that couldn't be read [is tried again first](#unread-folders). The library is matched right after that. A check that makes way still knows which folders are left. One that begins anew after an outage, quitting or Stop Checking asks for the times again. If every check ended before it was through with them, for example because the NAS seems to be gone each time one of them is listed, the labels would wait until one gets further.
- **Only a check of all folders waits for that.** One of [chosen folders](#chosen-folders) or a single one, and one that reads what is left, ask for no times and know of no such folder. They do know of one that [couldn't be read before](#unread-folders).
- **What it costs:** labels left over from earlier checks, or from opened folders, follow their photos only after the changed folders were listed, and not at the start of the check. The first check after an update that brings the times does that too: no folder has a stored time then, but only those count as changed that say a time from shortly before their last check or later. The others are listed after the labels have moved. Listing 1,000 folders takes about 5 minutes, going by the 3 to 5 hours for all, and reading the new photos in them comes on top. So it is usually minutes, and longer only after a very large change. In return, the matching at the start needn't wait for the Mac's cache.
- **What it doesn't cover:** a copy that comes to a folder after that was asked, also if the folder says so when it is [asked again](#wait-for-the-cache). Then the photos that chidori knows there are looked up, but it isn't listed for new ones until the next check. The label can go to the photo that is known, which has the same content.

<a id="wait-for-the-cache"></a>**The wait before asking again.** The Mac can say what was so before a change, whoever asked before, such as Finder: a folder's time for up to 10 seconds, and the size and time of a single file for up to 31 ([#1245](https://github.com/nledford/chidori/issues/1245), measured on 2026-12-30; there, folder times were old for only about 3). A review of #1223 found that the label then went to the copy for good. So the check waits until 45 seconds have passed since it last found a photo gone, whichever that was, and since it found the new one (`RememberedLookups.timeUntilFoldersTell`).

- **Why that is enough:** the labeled photo had left its place before chidori found it gone. If it was moved over a photo in one of these folders, that folder had its new time by then, and the place its new file. An old answer was fetched before that, and asking again doesn't make it last longer. So 45 seconds later, there is none anymore, neither from the folder nor for a file that is looked up after the wait. A change after chidori found the photo gone can't be the move that took it away. This rests on the measured times: 30.3 to 31.3 seconds for a file, so about 14 are left to be safe.
- **What it costs:** up to 45 seconds in a round in which a label is about to move and some photos weren't looked up. Whatever time has passed since the last find counts, so a long round waits less or not at all. Another round, because something new turned up, can wait again, and looks up all photos that were left out, which takes minutes for tens of thousands. A check matches up to three times, and each time asks a changed folder again and looks up all its photos if a label is about to move. Photos there with a label, rating or keyword and a twin are read, too. A check without such a label never waits.
- **It gives way every second.** Stopping the check ends it at once. Unmounting the volume ends it within a second, and so does an opened folder if nothing has stopped the check for that. The time counts on while the check makes way, and what is left to look up in a changed folder is remembered. So one that is interrupted every few seconds still gets on, but not always: if an opened folder finds a photo gone, the 45 seconds begin anew, and so they do in the next matching of the same check, because that has forgotten when it found the new photos. Only the time that the Mac is awake counts.
- **What it can't rule out:**
  - The NAS refuses to look up the place of the photo in a changed folder in two checks. The label waits [only in the first one](#unknown-places).
  - No photo in that folder was left out. Then nothing asks the folder again, so the copy is one that [moves the label like any other](#unchanged-is-checked), with the same content.
  - What was looked up before the wait, or without one because nothing was left out, can be an old answer about a file. That is [#1246](https://github.com/nledford/chidori/issues/1246).

**Why no label can go to another photo.** A label still moves only between equal fingerprints, only after its old place was found empty, and only if the catalog agrees. What a time can't show is a file that was overwritten in place. That photo has no label, so none is on the wrong one because of this, or its size [has to wait](#waiting-sizes-not-asked), and then its label is on the new content for at most a week, as in any unchanged folder. If the new content is that of a labeled photo that is gone, a copy elsewhere can get the label. It has the same content, and it is the same case as a [copy that nobody has seen yet](#unchanged-is-checked).

**What it gives up:** a move of a photo without a label, rating or keyword can be missed, and in these cases for good. The photo then goes missing in its old place, and the file in the new place counts as a new photo. Nothing that the user added is affected, because photos with any of that are always looked up.

- **The original is deleted while the check goes on,** after a copy of it was made. The copy counts as a new photo and not as the moved one. That was so before if the original was deleted a moment after its lookup.
- **The original is moved over its own copy** after its folder was asked in this check. The copy's place looks as before, and the original isn't looked up anymore. Before, this could happen only after its lookup. Now it can at any time until the end of matching, also hours later if the check made way.
- **The clock of the NAS is more than about 4.5 minutes behind the Mac's,** and the photo moves while SMB still shows the old listing. The new time of its old folder then looks old enough to be stored, although the listing still had the photo. If the new photo is compared only by a later check, for example because another one of its size had no fingerprint yet, both folders say their stored times by then, and nothing looks up the old place.
- **chidori is quit after it saved the moved photo and before it stored the folder's time,** and is opened again and asks the old folder within the 10 seconds in which the Mac still says the old time. When chidori last saved photos in a folder (point 4) is only known until it is quit. Clearing the folder's time with each save would have many folders listed again for nothing, and waiting five minutes after each launch would lose the gain in just the check at launch.

**Not chosen**

- **Looking up everything once a label is about to move.** The changes would then come as late as before in just those checks in which a labeled photo has moved.
- **Using the times also for reading what is left.** That comes up to four hours after they were asked, and an original that was deleted meanwhile would no longer be recognized as moved. Sizes that [have to wait](#waiting-sizes-not-asked) are different, because nothing is recognized there.
- **Looking up a labeled photo only once something with the same content is about to move,** as for those without a label. A label is lost already when its copy is compared and becomes ordinary, and nothing has to move for that. Three cases were found with a prototype:
  - The labeled photo is deleted right after its folder was asked. The copy becomes an ordinary photo, and the label stays with the missing one for good (`aLabelFollowsToTheCopyIfTheOriginalIsDeletedAfterItsFolderWasAsked`).
  - Another photo with the same size and time is saved in its place. Nobody reads it, and the label stays on the wrong photo (`aLabelFollowsToTheCopyIfTheOriginalWasOverwrittenByATwin`).
  - Another labeled photo is moved over it, and a copy of that appears elsewhere. The first matching has compared the copy of the first one, so the second no longer knows that its place wasn't looked up, and the label goes to the copy elsewhere (`aLabeledPhotoInThePlaceOfALabeledOneIsFoundBeforeItsLabelMoves`).
- **Asking twice, or right away.** Both answers can come from the same cache.
- **Looking up all photos that were left out instead of waiting.** That takes minutes for tens of thousands, and the Mac can keep old answers about files, too.

#### Chosen folders

Decided and built on 2026-12-27 ([#637](https://github.com/chidori-photo/chidori/issues/637)). The user often knows which folder has changed, and a check of all folders may reach it only after hours. **Check Folder for Changes** looks for changes only in the selected folders and everything inside them, by the same rules as a check of all folders. What it can't do is look at the other folders, so a photo that moved across the edge needs care.

| What happened | What this check does |
|---|---|
| A photo moved from one chosen folder to another | It sees both places, so the photo is recognized at its end |
| A photo moved in | The new file is read. The item with the same fingerprint still counts as present in its old folder, so that one place is looked up on the NAS. Only if it is gone does the label move. So a copy of a photo that is still in its place stays a copy, and the other folder isn't listed. If the photo has moved on to a third folder, see [below](#copy-in-chosen-folders) |
| A copy of a photo from elsewhere came in, and that photo or its folder was away for a while | The photo counts as missing, but may be back. As before [every match](#original-back) that would move a label, its old place is looked up, and what is back is brought up to date, also outside the chosen folders. The label stays there |
| A photo moved out | It can't be told from a deleted one. Its item goes missing after its own lookup, and keeps everything it has. The message names the number of missing photos and says to check the other folder too: “Checked “Italy”: 3 new photos, 1 missing. If photos were moved to another folder, check that one too.” |

- **Missing is never final here.** The item goes on being a candidate for every later check, whoever starts it. The check saves neither `last_rescan_at` nor `last_full_rescan_at`. So the daily check is due when it was, and [twins](#twins) of photos that went missing are still followed until a check of all folders has read them.
- **Photos elsewhere that nobody has read hold up a label.** If a photo is missing or new in the chosen folders, all unread photos of the library with its size are read before anything is matched, because each could be the same one. The [limit of 1,000 of one size](#after-opening-a-folder) holds. If there are more, nothing is decided about that size, and the label stays with the missing item until they had their turn. Otherwise a copy in the chosen folder could get the label of a photo that only moved out.
- **The present twins of photos that are missing in the chosen folders are read,** also in folders that this check doesn't list. A labeled photo that moved to the place of a twin is found there. Twins of photos that are missing elsewhere are left to the daily check, also those in the chosen folders, unless the label of such a photo is about to move (see [the last looks](#original-back)). A check of chosen folders saves no time, so each one would read all of them again.
- <a id="copy-in-chosen-folders"></a>**A copy can get the label of a photo that moved elsewhere.** The maintainer accepted this on 2026-12-27. It happens if the labeled photo moved to any folder that nothing has listed since, whether that was indexed before or not, and one identical copy is new in the chosen folders.
  - Both files have the same bytes, so this can't be told from a photo that moved inside the chosen folders, which has to be recognized. The only way out would be to recognize nothing before all folders were checked.
  - The label stays with the copy, also after the next check of all folders. That one alone would have seen two new files and moved the label to neither.
  - The message says only that a photo moved. It doesn't suggest to check the other folder, because that wouldn't move the label back. If the user checks both folders together, both files are seen, and the label stays with the missing item.
- **A photo that was seen before chidori was reopened** and has no fingerprint yet isn't read only because its folder is checked, unless its size is one of the above. After a first index, that would be nearly all photos of the folder. If its old place is outside, it is recognized in the usual turn. If the folder was opened since chidori started, it is read.
- **Folders inside that aren't indexed stay as they are.** Those that wait for a paused job are left to it, and the message says how many. For the root folder, the command is Check for Changes, because everything is inside it.

**It goes first, and only one goes on at a time.**

- A check of all folders, or one that only reads photos, makes way for it as for an opened folder, and goes on afterwards with what is left. What a check of all folders has still to look at, it looks at itself, also if the chosen folders were among it.
- An index job isn't interrupted, and neither is the check of an opened folder. The check comes next, and the window says so. It waits only as long as chidori is open: nothing about it is saved.
- It makes way and goes on like any check, with one hashing limit for all its parts. While it exists, Check for Changes, another check of chosen folders and automatic jobs don't start.
- **Stop Checking** ends only this check, because it is the one that the window shows. A check that made way for it goes on, and nothing is put off. Each Stop says which kind of check it is about (`ChangeChecks.StoppedCheck`). If that one is over by the time the click arrives, nothing is stopped, whatever goes on by then.
- **If the volume goes away,** it goes on with the folders that are left once that is back, before anything that is due. Starting another check drops it. After quitting it doesn't go on. No folder changes its state because of any of this, and the daily check looks at the rest.
- **What it found is a message,** with each photo counted once: one that was new or missing for a moment, until it was recognized, only counts as moved. Only what is in the chosen folders counts, or moved into or out of them, also if a match brought back a folder elsewhere.
  - "No changes" is only said if it could look at a folder, and one that couldn't be read doesn't count as that: “Italy” couldn't be read. If it is only one, the message names it.
  - A chosen folder that is gone itself doesn't count as looked at either: “Italy” is missing. That is said again each time that it is checked. Folders inside the chosen ones are only counted, when they go missing.
  - It suggests to check another folder only if that can help: if photos went missing during this check, or are missing in a folder that did or that was chosen, and weren't recognized elsewhere.

**Check for Changes begins with the open folder,** followed by its subfolders if they are shown. The others come in the order of their last check.

#### When checks start by themselves

While chidori is open, it looks 30 seconds after launch and then every 5 minutes whether a scheduled rescan is due. None starts while an index job runs or the volume is away; it stays due, so it starts within minutes afterwards. It is due:

| When | Because |
|---|---|
| chidori was just opened, or the saved time is 4 hours old | Asking all folders for their times takes a minute or two ([changed folders](#changed-folders)) |
| No time is saved | Nobody knows what has changed |
| The saved time is in the future | The Mac's clock was set back. The rescan saves the new time, so this happens only once |
| The last rescan lost the volume | The NAS is usually back soon |

**If none is due, photos without a fingerprint are read** ([two kinds of checks](#two-kinds-of-checks)), such as those of a new index job or an [opened folder](#after-opening-a-folder). Labels follow a photo only once it has a fingerprint, and a renamed folder gets its labels back only after matching. The limit of 50,000 stays for both kinds, because matching runs at the end of each pass. After a pass that reached it, the next one starts [a moment later](#a-moment-later) and not with the next look.
- The question starts from the folders checked since the saved time, not from the photos. With 1,000,000 synthetic photos in 5,000 folders, all without a fingerprint, it took 0.1 ms if no folder was checked since and 7 ms if all were. If all 1,000,000 had been indexed again and have fingerprints, it takes 0.2 s, off the main thread, until the next daily rescan.

- **Stop Checking** means "not now": nothing starts by itself for a day, not even reading photos. The user can still choose Check for Changes, and then the rules above apply again.
- **Stop Reading Photos** takes its place while only photos are read. It doesn't put off a check of all folders. Reading goes on after the next check of all folders is finished. That holds as well if the click comes in the moment between two passes. The same goes for reading that fails for another reason than an outage.
- **A rescan that fails for another reason,** such as a full disk, also waits a day. Trying again soon would only repeat the message. A missing ffprobe is no such reason ([below](#without-ffprobe)).
- <a id="outage-message"></a>**A message about an outage** stays until the user dismisses it, or until a check or index job gets through. While the NAS keeps disconnecting, checks that start by themselves neither bring it back nor announce it again. One that the user starts always answers.
- **How the last rescan ended is kept in memory only.** Reopening chidori therefore tries a stopped or failed rescan again if the saved time makes it due. After quitting before a group that needs several passes is done, or before its photos were matched, the rest waits until the day is over. Saving it would need a change of the catalog for a wait of at most a day.

#### Without ffprobe

ffprobe can be gone for a while, for example while Homebrew updates it. Then a check still looks at all folders ([#641](https://github.com/chidori-photo/chidori/issues/641)). Before, the first video that it had to read ended it, and the next check began with the same folder and ended there again.

- **A new or changed video is stored like one that can't be read:** as an unsupported file, with its size, time and fingerprint. Its label and keywords follow the usual rules. The old details aren't kept with a new size or time, because the video would then count as read. Until it is read, it can't get more keywords, and smart collections for videos leave it out.
- **A known video whose file is still the same keeps its details,** also if it was missing and is back.
- **The first failed start is enough.** For the rest of the check, also after it gave way, no other video starts ffprobe or a connection check because of it. Only those that are read at the same time, or while the first one waits for its turn, may try too, which reads nothing from the NAS. A missing program says nothing about the NAS.
- **The check says so once, at its end.** It counts as complete and saves its time. Reading the photos that it left needs no ffprobe, and leaves the message where it is.
- **The next check with ffprobe reads these videos,** as it tries all files again that couldn't be read.
- **Opening a folder** does the same for that folder. It stays `indexed`, and its message comes once, because opening a folder never tries unreadable files again.
- **An index job still stops** with its message, and can be resumed.
- Only a program that can't be started counts as missing. If ffprobe starts and fails, that is about the one video.

### 5. Names that differ only by case or Unicode form

- **Two such names in one listing:** use one, and store the other spelling with it so the user can see the pair. Keep the spelling the catalog has, or else take the first in byte order. The job continues. The stored spelling is cleared once a listing no longer shows both.
- **Only one name, but spelled differently than in the catalog:** it is the same path, because the share ignores case. Update the spelling, and treat the file or folder like one whose name didn't change. For a folder, also update the spelling of everything below it.
- A rename keeps IDs, labels and dates added.

### 6. New folders and folders that aren't indexed

**Choosing a folder covers what is added to it later.** Queuing a scope marks every folder in it as chosen, and a newly found folder inherits the mark from its parent. Missing folders inside it are marked too, although the job leaves them out (section 2), so they are indexed once they are there again.

- After a scheduled rescan or after opening a folder, chidori queues an index job for all chosen folders that were never completely indexed, aren't missing, have no failure and aren't inside a missing or failed folder. If another job is queued, running or paused, they wait for it.
- It is an ordinary index job: it shows progress and can be paused or abandoned. Abandoning it takes the mark away, so chidori doesn't start it again.
- **The user's own jobs go first.** Queuing a scope while an automatic job is queued or paused deletes the automatic one. Its folders follow the stop rule but stay chosen, so chidori queues them again later.
- Rescans don't wait for the job to finish; a running one only makes them give way, like any job. Reading what is left, which starts within minutes after the job (section 4), hashes and compares its new items, so a renamed folder gets its labels back then.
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
| `media_items` | `replaced_size`, `replaced_hash`, `replaced_modified_at` and `replaced_capture_date`, all or none, with an index: the earlier photo of a replaced one. Removed again by section 8 | #109 |
| `media_items` | index on `file_size` and `quick_hash` of present provisional items with a fingerprint, in migration `v8_items_to_match`. It replaces the index of all provisional items, which would have an entry for nearly every photo after a first index | #455 |
| `volumes` | `last_rescan_at` | #111, #112 |

Except for the index of #455, these are part of the catalog's first migration. #103 added them as migration v8, on top of seven that were never released. [#177](https://github.com/chidori-photo/chidori/issues/177) replaced all eight with a single one. Since then an item stores only its name, and takes its path and volume from its folder, so a new spelling of a folder changes no item.

**It starts with a new catalog.** Older ones are refused without changing them, and are deleted, as #102 describes. Their folders have no last check and their items aren't provisional, so rescans and matching would skip them.

Tested on synthetic catalogs: SQLite accepts the changes and refuses the forbidden combinations. With 1 million items, finding 20,000 moved files among 50,000 provisional ones took 0.9 s. That was before #455, and with few provisional items; `just bench-move-matching` measures 3,500,000 of them.

#109 added the replaced-fingerprint columns and the indexes for replaced fingerprints and provisional items in migration `v4_move_matching`. Both indexes are gone again, since `v5_one_photo_per_item` and `v8_items_to_match`. #170 added its own columns with an index on chosen folders, and renamed the migration to `v1_chosen_folders`. Version 0.0.1 was released with it, so it stays as it is, and later changes are migrations of their own ([decision 0018](0018-versions-and-releases.md)).

Migration `v10_missing_folder_contents` changes no table. Up to catalog 9, something could be saved as present inside a missing folder, for example a subfolder from a late listing. The migration marks everything inside missing folders as missing, at any depth, just as if the folder had gone missing now ([#509](https://github.com/chidori-photo/chidori/issues/509)). Labels, keywords, fingerprints and dates stay, so these photos come back with their folder like any others. Without it, every scheduled rescan of such a catalog could fail, because the catalog refuses to save a photo in a missing folder.

### 8. An item stands for one photo

Decided and built on 2026-12-23 ([#261](https://github.com/chidori-photo/chidori/issues/261)). It holds for color labels and for keywords ([decision 0021](0021-keywords-in-the-catalog.md)), and since 2026-12-25 for ratings, rejected included ([decision 0025](0025-ratings-and-rejected-photos.md)). Wherever this decision speaks of a label, a rating counts like one.

**Why.** Before, a label stayed in its place when the file there changed, because the file might be the same photo with a corrected date. The item remembered the earlier photo and swapped places with a new item once that photo was found. The maintainer never changes a photo file: everything they add or edit is stored in the catalog. So chidori doesn't have to guess.

**The rule.** Other content is another photo, also under the same name, and whatever the capture dates say. When a check finds another file in an item's place:

- **An item with a label or keywords** has the file's fingerprint compared at once, also in an index job and when a folder is opened. These items are few, and it takes one short read each.
  - **The same fingerprint:** it is the same photo. The item only takes over the new time.
  - **Another one, or the item has none:** the item goes missing and keeps what it has, together with its size, time, capture date and fingerprint. The file there gets a new item, which starts empty. Both are written in one transaction.
  - **The file can't be read:** the same as another one. If the volume is gone, the check ends and nothing changes.
- **An item without them takes over the new file.** Nothing the user added depends on it. It counts as new again, so the file is compared even if another cataloged photo was moved over this one.

Nothing is ever shown on a photo it wasn't given to, not even for a while. If the old photo turns up elsewhere, the ordinary matching of missing items brings it back, under any name.

**What counts as the same file:** the same size and, to the second, the same modification time (`KnownFile.isSameFile`), as for missing items that come back (section 3). Every place that asks whether a file changed uses this one comparison. Everything else is another file until the fingerprints say otherwise. If both fingerprints are known and differ, it is another photo in spite of the same size and time ([twins](#twins)).

**A missing item that fits comes first.** If a file has the size and time of a missing item with that name, that item comes back, and the present one follows the rule above: with a label or keywords it goes missing, without them it is removed.

#### No exceptions

Each of these could have one. None is worth it: a photo that goes missing with its label can still be found and put right, but nobody notices a label on the wrong photo among thousands.

| Case | What happens | What an exception would risk |
|---|---|---|
| **The file was still being copied** when it was read | If the user hadn't labeled it, the item takes over the finished file. If they had, the label stays with a missing item, because the half file never comes back | An unreadable file is no proof that the next one is the same photo. The label could end up on any photo that takes the name |
| **The file can't be read for a while** | With the same size and time, nothing changes. With others it is another file. If that turns out to be the old photo, a later scheduled rescan brings the item back. The same goes for a NAS that stalls during this one read and answers again right after it | As above |
| **Same capture date, other content**, for example a file that other software has rewritten or an edited photo exported over the old one | The item goes missing with its label | A camera whose clock was reset gives different photos the same date and name, and copies made by an app often have no date of their own. If software ever rewrites many files, the missing items still have folder, name and capture date. A script can then put the labels back in one go |
| **No fingerprint yet**, also if only the time changed | The item goes missing with its label. It only comes back if the same file returns to its place | Without a fingerprint, nothing is known about the old content |
| **Videos** | The same as photos. Many have no capture date, which doesn't matter anymore | None is needed |

The catalog decides this in the transaction that saves the file, from the labels it has then (`KnownFile.owner`). A label that the user sets while the file is read counts too.

#### The migration

`v5_one_photo_per_item`. Releases up to 0.0.9 have catalog 4, in which a labeled item can remember an earlier photo.

- **Such an item can always be split,** because its label belongs to the photo it remembers: changing the label makes it forget that photo, and only labeled items remember one. It becomes a missing item for that photo, with its ID and label. The file that is there now gets a new item with its details and without a label, which the next scheduled rescan compares.
- If the earlier photo was only the same one with a corrected date, its label is on the missing item afterwards. The maintainer doesn't correct dates.
- **Nothing else changes.** A label that already stayed with another photo for good, because the old one had no fingerprint or no date, can't be told from a right one. It stays where it is.

```sql
DROP INDEX idx_media_items_replaced;

-- Items that show another photo than the one their label is for.
CREATE TEMP TABLE replaced AS
SELECT * FROM media_items WHERE replaced_size IS NOT NULL AND color_label IS NOT NULL;

-- The item stands for its labeled photo again, which isn't there anymore.
-- Its pixel size, duration and codec aren't known.
UPDATE media_items SET
    file_size = replaced_size,
    modified_at = replaced_modified_at,
    quick_hash = replaced_hash,
    capture_date = CASE WHEN kind = 'unsupported' THEN NULL ELSE replaced_capture_date END,
    width = NULL, height = NULL, orientation = NULL, duration_ms = NULL, codec = NULL,
    other_name = NULL, is_missing = 1
WHERE id IN (SELECT id FROM temp.replaced);

-- The photo that is there now is a new item, without the label.
INSERT INTO media_items (
    folder_id, kind, display_name, canonical_name, other_name,
    capture_date, width, height, orientation, duration_ms, codec,
    file_size, modified_at, date_added, quick_hash, is_provisional
)
SELECT
    folder_id, kind, display_name, canonical_name, other_name,
    capture_date, width, height, orientation, duration_ms, codec,
    file_size, modified_at, date_added, quick_hash, file_size > 0
FROM temp.replaced WHERE is_missing = 0 ORDER BY id;

DROP TABLE temp.replaced;

-- The last column holds the check on all four, so it goes first.
ALTER TABLE media_items DROP COLUMN replaced_capture_date;
ALTER TABLE media_items DROP COLUMN replaced_modified_at;
ALTER TABLE media_items DROP COLUMN replaced_hash;
ALTER TABLE media_items DROP COLUMN replaced_size;
```

Tried on the recorded catalog 4 with SQLite 3.55, filled with labels, items that remember a photo (a photo, a video, an unreadable and an empty file, and a missing one), missing and provisional items, a missing folder and an unfinished job. Every label stayed on its item, each remembered photo and its replacement became two items, and all other rows were unchanged. `integrity_check` and `foreign_key_check` found nothing. With 3.5 million items, 1,750 of which remembered a photo, it took 7 seconds. In the model described in decision 0021, the label followed the earlier photo after the migration, wherever that was found.

#### Tests

`OnePhotoPerItemTests` has one test for each case above, for an index job, opening the folder and a scheduled rescan. `RandomLabelSafetyTests` moves, copies, rewrites and replaces photos at random, also while they are read, and checks one thing after every step: **each label is on exactly the content it was given to,** without exceptions. It also interrupts checks at random, by making way, an outage or quitting, and goes on with them. Folders at three levels are renamed and moved with everything inside them. Folders and photos also go and come back while a copy appears elsewhere, some after changing places with a twin, and some get their first label while they are missing or right before the match. No label may leave its photo's place, or go to a copy while the photo is in the place of a twin. Once no later check looks for a missing photo anymore, that photo may not be in the place of a [twin](#twins). The test knows itself which file it served at each read, so a wrong fingerprint in the catalog doesn't mislead it ([#1100](https://github.com/chidori-photo/chidori/issues/1100)).

#### Twins

Decided and built on 2026-12-25 ([#513](https://github.com/chidori-photo/chidori/issues/513)). **Twins** are photos in the catalog with the same size and, to the second, the same modification time. If two of them swap names, or one takes the other's place, no listing shows it. Their labels and keywords would stay with the names, on the wrong photos.

- **A scheduled rescan reads labeled or keyworded photos with a twin again,** also if nothing seems to have changed. With the same fingerprint, nothing is written. With another one, it is another photo, and the rule above applies: the item goes missing, the photo there gets a new item, and matching takes the labels to the right places.
- **Missing items count as twins.** If the photo in b takes the place of a deleted one in a, and the user opens the folder of b first, b is missing by the time a is checked.
- **Copies don't.** If all photos with a size and time have the same fingerprint, it doesn't matter which one is where, so none is read. That saves most reads in a library with many copies.
- **A labeled photo that left may be in the place of an unlabeled twin,** where nothing seems to have changed. So its present twins are read again in the same check, also in folders that were checked already or weren't reached. That comes after matching what can be matched, which reads the twins of each photo that it moves by itself, and goes on after an interruption where it was. If there are more than 1,000 for all these photos together, the next check reads the others with their folders.
- **If a photo comes back during a check, these twins are read once more,** because it can be one of them. Two twins can change places while their folder is away. This matters if no new photo looks like the missing one. If one does, the twins are read right before the match in every kind of check ([section 4](#original-back)). Then two files have the photo, and neither gets the label.
- **That ends once a scheduled check has finished after the photo went missing** (`last_full_rescan_at`, `missing_since`). By then all its twins were read, or can't be. A check that reached its limit doesn't count, and neither does one that left out twins, or that still has to read one, for example because its folder couldn't be listed. Otherwise the twins of every photo that was ever deleted would be read each day, because missing items stay in the catalog until 0.6. Items that were missing before the update have no time, and aren't followed.
  - If a twin can't be read in that check, it isn't read again for this reason, and the label stays with the missing item. It doesn't get onto another photo that way.
  - The acceptance criterion of #513, that unlabeled photos cause no extra reads, holds with this exception: **the unlabeled twins of a labeled or keyworded photo that went missing are read until one check has finished.**
- **A missing item doesn't come back for its twin.** In every kind of check, a labeled one with a twin comes back only if the fingerprint is its own.
  - **Copies count here too,** since 2026-12-28 ([#1080](https://github.com/chidori-photo/chidori/issues/1080)). If two unlabeled twins change places after only one was read, the catalog has the same photo in both. What the user gives to a present photo has its file read right after. A missing one has no file, so it is read when one is back. Before, a label given meanwhile went to the other twin for good.
  - That is one read for each labeled photo with a copy that was missing, also when its folder is opened. If another photo is there, the label stays with the missing item, also if its photo is in the place of the copy.
- **Matching reads the old place too.** If a new photo has the fingerprint of a labeled one that is still there with the same size and time, that one is read as well. Only then is it a copy. This also covers a photo in its place that the catalog has never seen, also when chidori only reads what is left.
- **So does a match.** The fingerprint of the new item may be from an earlier check, and a twin can be in that place by now. If the new item has one, it is read once more right before a label or keyword moves there. If another photo is there, matching starts over with it. If several new items with the same time have the fingerprint, all of them are read, because only one may still have the photo.
- **A time that differs by less than a second** isn't accepted unseen for a photo with a label or keywords, in any check. Its fingerprint decides. If it is the same photo, the item takes over the new time, so that this happens only once.
- **Without a fingerprint of its own,** a labeled photo is accepted as before: nothing is known about it that could be compared. It is read right after it is labeled, so this is rare.
- **If the file can't be read,** changes meanwhile or the NAS goes away, nothing is decided. The items stay as they are, and a file that may belong to a missing item gets none yet. The next check tries again.
- **The new photo always gets a new item,** also in the place of an unlabeled one. The old item is removed then, and the date added starts anew. Otherwise the thumbnail of the old photo would be shown for the new one ([decision 0012](0012-thumbnail-cache-invalidation.md)).

**The first label or keyword is for the file in that place.** Unlabeled twins can change places without anyone noticing. If the user then labels one, the catalog and the large photo disagree about which photo is there. The user means what they see, so the file decides. Added on 2026-12-25 after three reviews.

- **After the user gives something to a present item that had no label and no keywords, its file is read once more, soon,** if it has a twin. Copies count here too: after an unnoticed swap, the catalog can have the same photo in both places. Undo and redo don't cause such a read. They give photos back what these had.
- **If another photo is there, the item takes it** (`DueReads`), with its fingerprint and details. It keeps its ID and what it was given. That is one transaction, and it happens only if the file is still the listed one and the item has nothing but what it got since. So it doesn't matter how many labels are given quickly, but if undo brings back something older before the read, the item stays with its first photo. An older keyword stays older, also if the user adds it again.
- **A check that comes first follows the same rule,** because the catalog decides this wherever it saves what was read (`KnownFile.owner`).
- **Its pictures are made anew,** in the cache and in the window, because their keys stay the same ([decision 0012](0012-thumbnail-cache-invalidation.md)). So are those of other items that seemed to have this photo. The window is told which items these are: its own details can be from before a photo was read, and then they don't show that another one is there now. It is told also if the check fails before it is done, or finds nothing else.
- **The item counts as new,** so that a missing item of the same photo is found. So do other items that seem to have this photo and the same time, because another photo must be there by now. Without a label or keywords, they also lose their fingerprint, so the next scheduled rescan reads them. Otherwise the two would look like copies, and nobody would notice if they changed places again.
- **A label changes no fingerprint by itself.** So a photo that is moved or touched before it was read is recognized as before.
- **That a read is due is known only while chidori runs.** Nothing about it is in the catalog. After quitting, or if the file can't be read or saved, the item is an ordinary labeled twin: the next check reads it, and moves what it has to the photo that the catalog knows.
- **An item that has a label or keywords already** gets nothing special. All it has belongs to one photo.

The first version divided what an item had between the two photos, and saved what was given since the last read. It needed two columns, 500 lines and rules for undo, and the reviews still found cases that lost a label. A second one cleared the fingerprint of a labeled twin. That lost labels of photos that were moved right after, without any swap.

**How many reads.** They count towards the 50,000 of a pass. Twins are read with their folders, those checked longest ago first. If the limit is reached, those that are left are read a moment later, without listing their folders. After quitting, that memory is gone, but the next check begins with their folders. So all twins are reached. Each day reads each of them once: with 5,000 labeled twins, new files get 45,000 reads in the check of a day. Every read of a file for its fingerprint counts, also the second one of a photo that turned out to be another one, and those of matching. Matching isn't stopped by the limit, because it couldn't decide anything then, and what was begun with a photo is finished. So a pass can read a few more than 50,000. Matching is limited by itself: at most 1,000 twins of photos that left without a match, up to 1,000 for each photo that a match would move, but each twin only once in a round, one read for each labeled photo that a new one looks like, and one for each match with a twin. What the user just labeled is read outside of any check, and counts nowhere.

**Reading what is left reads no other twins again** before it matches, except those of a photo whose label is about to move. It comes after each index job and each opened folder with new files, and the daily check is soon enough.

**Not noticed:** unlabeled photos that change places, because nothing the user added depends on them, and a labeled photo that was replaced by one that was never in the catalog. The catalog check of 0.6 will find the latter.

**The migration.** `v11_twins` adds two empty columns and changes no row. `missing_since` is when an item went missing, and `last_full_rescan_at` belongs to the volume. The catalog sets the time wherever an item goes missing (`markMissingSQL`), and a check on the table refuses an item that is there and still has one. Both times come from the catalog's own clock, and an item that goes missing always gets a later time than the last finished check, also if the clock was set back.

**Finding twins needs no index of its own.** An index of all file sizes exists since the first one (`idx_media_items_file_size`). The search starts from the labeled and keyworded photos, goes through the photos of their sizes, and compares the times. It never reads the whole table (`twinsAreFoundWithIndexes`):

```
SEARCH media_items USING INTEGER PRIMARY KEY (rowid=?)
SEARCH twin USING INDEX idx_media_items_file_size (file_size=?)
SEARCH item USING AUTOMATIC COVERING INDEX (file_size=? AND second=?)
```

With 3,500,000 made-up photos, 70,000 of them labeled and 7,000 with a twin, it takes 2.7 s for each check, in steps of 67 ms at most, although 500,000 photos have the same size. With 350,000 photos and 7,000 labels it takes 0.1 s ([move-matching.md](../benchmarks/move-matching.md#searching-for-twins)). An index of size and time would make it faster, but it would cost a migration and be written with every photo, for a search that runs once a day in the background.

#### Fingerprints for labeled and keyworded photos

Decided and built on 2026-12-23 ([#262](https://github.com/chidori-photo/chidori/issues/262)). A label or keyword follows a moved photo only once that has a fingerprint, so two things make a move safe sooner:

- **Labeled or keyworded photos get their fingerprint right away.** After photos get a label or keywords, also through undo or redo, those without a fingerprint are read in the background (`CatalogIndexer.readFingerprints(ofItems:)`). Those with a twin that had nothing before are read once more, unless it was undo or redo ([twins](#twins)). `UndoableChanges`, which makes all these changes, says which photos got something they didn't have, so that no caller can forget it ([#492](https://github.com/chidori-photo/chidori/issues/492)). Otherwise a photo that is tagged in an inbox and moved on before the next scheduled rescan would lose its label or keywords to a missing item for good.
  - **One file at a time,** also since checks read 8 at once, through the reader that index jobs and rescans use. So it takes at most one of their 16 reads, and makes way for thumbnails in view as they do ([decision 0016](0016-nas-connection-checks.md)). The label is saved before, and never waits. A job or rescan that starts, pauses or stops doesn't end it.
  - **Only the item IDs wait,** each once, so labeling 10,000 photos needs little memory. They are looked through 1,000 at a time, and each one's details are read again when its turn comes, because a check or the user may have changed it since.
  - **After each step, others get their turn,** also if there was nothing to read. With 1,000,000 photos of which 100,000 had just got a label, opening a folder could wait 33 s before. Now a step takes 0.12 s, and up to 0.22 s on a busy Mac (debug build).
  - **It is saved only for the file that was read.** The catalog compares the item's folder, name, size and time once more in the transaction that saves it. An item that went missing meanwhile gets it too: it still stands for that photo, and needs the fingerprint to be found again.
  - **A photo that can't be read is skipped,** however many there are, because a connection check has just shown that the NAS answers. Many may have been moved before their turn, and that must not keep others from being read. Only if the volume is gone, all that are waiting are dropped without a message. None of these is tried again or remembered: the next scheduled rescan finds them in the catalog, as after quitting.
  - **A photo that the catalog refuses to save is read and saved once more,** after the others that were looked through with it, and its read stays due until then. Until 2026-12-31, all that were waiting were dropped, and a first label stayed with the photo that the catalog knew ([#1296](https://github.com/chidori-photo/chidori/issues/1296)). If the second try fails too, it is left to the next scheduled rescan, so chidori doesn't go on reading for a catalog that can't be changed.
- **Reading what is left begins with labeled or keyworded photos,** before the 50,000 files of a pass are used up. Until 2026-12-29, the check of all folders did that before it looked at the first folder, which took hours. In a library of 3.5 million, a photo could otherwise wait for many rescans before moving it is safe. They count towards the limit. One that can't be read is tried once per check: what goes on after the limit or an outage remembers it, in memory only. Otherwise as many as the limit would keep a check from ever reaching anything else. The check on the next day tries it again. Those that the limit left come first again when the rest is read. Files that changed since are left to the check of their folder. Finding them reads an index of each folder, looks for keywords by ID, and reads nothing else of photos without a label or keywords. With 3,500,000 made-up photos in 3,900 folders, most of them without a fingerprint, that takes 0.26 s without keywords and 1.3 s with 206,000 photos that have some. In steps of 50 folders, the longest one takes 23 ms ([keywords.md](../benchmarks/keywords.md)).

**Matching looks at more items because of this.** Such an item can have a fingerprint and still be provisional. If it was moved and only its new folder was checked, two provisional items have the fingerprint, and both seem to be there. Neither would ever be matched. So a labeled or keyworded provisional item that shares its fingerprint with another provisional one is looked up on the NAS first, like an ordinary item (section 4).

#### Safe to move

Decided and built on 2026-12-29 ([#1055](https://github.com/chidori-photo/chidori/issues/1055)). The details of the toolbar button say whether the open folder can be moved or renamed outside chidori. The rules are in `MoveReadinessCount`, and the catalog only finds the rows for it.

**A folder is safe to move** if chidori knows what is in every folder that a check may read, and if after the move exactly one photo would be missing and exactly one new for each labeled photo in it. Whatever isn't known makes the answer no:

| In the way | Why |
|---|---|
| A labeled photo has no fingerprint, or its file has to be read once more after its first label | Nothing could be compared, or the label is for another photo than the catalog knows |
| An unread photo anywhere has the same size | It could be a copy, and new as well |
| A copy elsewhere is provisional | After the move, two would be new. An ordinary copy doesn't matter |
| A copy is in the folder too, or a missing one can still be matched | Two would be missing. Reading more doesn't change that |
| A missing photo that was never read has the same size and time | A file that comes to its place would be taken for it |
| A folder inside was not listed for a day, isn't completely indexed, waits for an index job or couldn't be read | A copy may have come, or a photo may have been replaced |
| Another folder of the library was neither listed nor seen [unchanged](#unchanged-is-checked) for two days, or an index job still has to do it | An unknown copy there could be found before the moved photo, or together with it, or a known one is gone |
| An unread photo of the same size can't be read | The same, as soon as it can |
| A name in it exists in two spellings | After the move, chidori may show the other file |

- **The rule about other folders was found by a random test.** Without it, a copy that nobody had seen yet kept the label from following. Two days and not one, so that the answer isn't no after each day without chidori.
- **Folders that the user never chose, or that never could be read, don't matter,** because nothing in them turns up by itself. Then the answer only holds for the indexed folders, and says so.
- **Where chidori can't look now is a reason too,** although it can last: another folder that couldn't be read for two days, one that waits for an index job, and a photo that can't be read. The first plan was to leave these out, if a label could then at worst wait with the missing photo. But it can go to the wrong place for good. A moved folder is new, so an index job reads it only after a check. If a copy is found before that, it is the only new photo, and gets the label (`aCopyThatChidoriCannotSeeYetTakesTheLabel`). If both are found at once, neither gets it. The details say which reason it is, and offer no button, because trying again changes nothing.
- **One failure doesn't count.** What a check saw in the last two days is known, also if the next one couldn't read the folder. If a known copy is there, the label waits until the folder can be read, and then follows. That a check couldn't read a folder is only remembered while chidori runs. After that, the folder counts as not checked until a check has tried.
- **What stays behind** is said as well: the color labels of folders, and the smart collections with a rule about the folder, one inside it, or a path with its name. For the root folder, only rules about folders count, because its own name doesn't change. A rule about a folder above isn't named, although the photos leave it.
- **Read Them Now** is a check of the folder that also reads all unread photos with the size of a labeled one, without the limit of 1,000 of one size. It also lists the other folders that weren't checked for too long, but reads nothing for them: their labeled photos, twins and new files wait for the daily check and for reading what is left, as if the user had opened these folders. Otherwise, a small folder could take days. If chidori quits during a daily check that hasn't got to such a folder, the rest of that check leaves it out, and the next one reads its twins. It has no hashing limit. Like every check of [chosen folders](#chosen-folders), it goes before the others and not before an index job. A second folder comes after the first one, only as long as chidori is open.
- **Why a photo couldn't be read** is only remembered while chidori runs.
- **Reads that are due** are only known in memory (`DueReads`). The count asks for them before it reads the catalog and once more after that. So a photo that gets its first label or is read in between counts as unread.
- **What it can't know:** what changed since those checks or [right before](#old-answers-and-safe-to-move), a photo that another one with the same size and time replaced, and whether the files can be read after the move. If a file can't be read then, its label waits for that.
- <a id="old-answers-and-safe-to-move"></a>**An old answer of the Mac counts as one from right before** ([#1246](https://github.com/chidori-photo/chidori/issues/1246), 2026-12-31). After something has asked a folder for its time or listed it, the Mac can repeat both for a while: the time for about 3 seconds and the listing for about 30 when [measured on 2026-12-30](../benchmarks/folder-times.md#what-the-mac-remembers), and up to 10 and 40 by the measurement in [#638](https://github.com/chidori-photo/chidori/issues/638). If a copy comes in between, from somewhere else than this Mac, the check doesn't see it, and the answer can be yes. That is the same as if it had come right after the check, which the two days allow anyway, and the next check finds it: the folder's stored time is still the earlier one, or none. So nothing is done about it:
  - **Opening the folder doesn't help,** as it does for a file: macOS doesn't ask the NAS when it opens a folder that it knows.
  - **Asking all folders twice** would: a second answer at least 10 seconds later says what was so at the first question. That is another 85 s for each check of a library with 48,000 folders, to know of 3 to 10 seconds more.
- **Finding it out** takes 2.8 s for a library of 3,500,000 photos with 910,000 labels, and 0.5 s for one folder ([move-matching.md](../benchmarks/move-matching.md#whether-a-folder-can-be-moved)). It is one read in the background, which holds up nobody. So there is no new index.

### 9. An index job changes a few folders at a time

Decided and built on 2026-12-31 ([#903](https://github.com/nledford/chidori/issues/903)). The catalog has one writer, so a label waits for whatever writes before it. Queuing, starting, pausing or abandoning a job read and checked all folders in the transaction that changed them, and could change all of them. With 48,000 folders, a label waited up to 2.0 s ([index-jobs.md](../benchmarks/index-jobs.md)).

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

## What this gives up

- **A label or keyword is only safe from moves once its photo has a fingerprint.** The photo is read right after it got one (section 8), or by the next scheduled rescan if that fails. A photo moved before that becomes missing, with its label, and a new item appears.
- **A labeled photo that other software rewrites** loses its label to a missing item until 0.6 can relink it.
- **A photo labeled while it was still being copied** can lose its label in the same way.
- **A renamed folder's photos show as missing** until chidori has indexed the new name and has read and compared them.
- **Copying a photo and deleting the original later** isn't recognized as a move if a scheduled rescan ran in between, or the one that fingerprints new photos within minutes. The label stays with the missing item.
- **A photo moved into a folder that wasn't chosen** shows as missing until the user indexes that folder.
- **Labels of twins can be on the wrong photo until the next daily check,** which is at most a day while chidori is open.
- **A photo that is overwritten in place** is noticed only when its folder is listed, which can take [a week](#changed-folders).
- **If unlabeled twins changed places, the first label given afterwards** is for the photo in the file. The grid can show the thumbnail of the other one until the file was read, usually within a second. In these cases, accepted because they are rare and a rule for them made two reviews find worse ones, it ends on the other photo ([twins](#twins)):
  1. **chidori quits, or can't read or save the file before the next check,** or the file leaves its place in that time. The label goes to the photo that the catalog knew there.
  2. **A labeled twin that was swapped since the last check gets another label before the next one.** That goes with the first photo.
  3. **Undo across a swap:** undo compares only size and time ([#592](https://github.com/chidori-photo/chidori/issues/592)), so it can give something back to a place that stands for the other photo by now. For example, if a is red and swaps places with b, and before the next check a gets green in its new place and red is removed in the old one, then a single undo puts red on b.
  4. **A twin that chidori has never seen** is in the place of a photo it knows, and gets its first label. The catalog knows no twin, so nothing is read. If a check finds a twin later, the label goes to the photo that the catalog knew there.
- **Not decided yet: a twin that chidori has forgotten.** If unlabeled twins change places, and one of them was never read or is replaced, the catalog can have the same photo in both places. They count as copies then, which no check reads again. A missing one is read when it is back ([twins](#twins)). But a label ends on the other photo for good if undo gives it back there ([#592](https://github.com/chidori-photo/chidori/issues/592)), or if the two change places once more after one got it. Found by the random test on 2026-12-28 ([#1100](https://github.com/chidori-photo/chidori/issues/1100)), which counts these cases.
- **If twins change places between the first label and the read,** which is a moment, the label goes to the photo that is read.
- **A folder's own color label doesn't follow a rename**, except a change of case. The missing folder stays visible with its label, so the user can set it on the new one.
- **Missing items stay in the catalog** until 0.6 adds relinking and removal.
- **Folders that were never completely indexed aren't retried automatically** after a failure. The others are tried again by every scheduled rescan.

- **If chidori quits while it queues a job that indexes folders again,** and the job isn't saved yet, some of these folders are `stale` although nothing changed in them. The next check makes them `indexed` again.

## Alternatives not chosen

- **Letting a label stay when a photo is replaced, until the old one is found.** That was built first, for photos edited in another app and for corrected capture dates. It put labels on the wrong photo for a while, or for good if the old one had no fingerprint, and the maintainer never edits photo files (section 8).
- **Marking only the chosen folder and looking upward from new ones.** Abandoning part of a group couldn't be expressed, and chidori would start the abandoned work again.
- **Letting a scheduled rescan wait for the automatic job.** A paused job would keep the rescan from ever finishing.
- **New folder states such as `failed` or `missing`.** Every combination would need its own state, for example failed but indexed before.
- **Recognizing renamed folders directly.** File IDs over SMB haven't been checked, and matching the files already restores the labels that matter most.
- **Treating a file whose case and content both changed as a conflict.** The old item can't be confirmed missing on a share that ignores case, and the photo would disappear from the app until the user renames it.
