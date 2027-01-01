# 0017: Folder states, missing files and the catalog schema

- **Status:** Accepted — 2026-12-22. Amended the same day: replaced photos (section 4), new folders inside chosen ones (section 6) and a new first migration (section 7). Amended 2026-12-23: [an item stands for one photo](0017/twins.md#8-an-item-stands-for-one-photo), also when its file is replaced (section 8), and when checks start by themselves (section 4). Amended 2026-12-24: what `indexing` means while a folder waits (section 1), the order of a job (section 1), and how matching reads new photos and follows them into taken places (section 4). Amended 2026-12-25: [twins](0017/twins.md#twins), photos that look alike to a listing (section 8), and checks [without ffprobe](0017/checks.md#without-ffprobe) (section 4). Amended 2026-12-26: what is checked [after an outage](0017/checks.md#after-an-outage), [two kinds of checks](0017/checks.md#two-kinds-of-checks), so that every folder is looked at, which photos others wait for, what follows [after opening a folder](0017/checks.md#after-opening-a-folder), and that photos that [can be copies](0017/checks.md#copies-first) are read before the rest (section 4). Amended 2026-12-27: an index job tries [slow folders](0017/folder-states-and-jobs.md#slow-folders) once more (section 2). Amended 2026-12-27: a check of [chosen folders](0017/chosen-folders.md#chosen-folders) (section 4). Amended 2026-12-28: right before a match, chidori looks whether [the original is back](0017/before-a-label-moves.md#original-back), and it recognizes a large move [in steps](0017/matching.md#steps) (section 4). Amended 2026-12-28: a labeled photo that comes back is also read if it only has [copies](0017/twins.md#twins) (section 8). Amended 2026-12-29: a check after a [picture that shows another file](0017/checks.md#pictures-of-other-files) (section 4). Amended 2026-12-29: a check of all folders lists only [changed folders](0017/changed-folders.md#changed-folders) and a part of the others, and comes every 4 hours (section 4). Amended 2026-12-30: matching [asks folders first](0017/changed-folders.md#asks-folders-first) and looks up fewer photos, and a label [waits for changed folders](0017/changed-folders.md#waits-for-changed-folders) (section 4). Amended 2026-12-30: a [place that can't be looked up](0017/before-a-label-moves.md#unknown-places) holds up labels in one check (section 4). Amended 2026-12-31: photos of sizes that [have to wait](0017/changed-folders.md#waiting-sizes-not-asked) are looked up only once something can be decided about them (section 4). Amended 2026-12-31: an index job changes [a few folders at a time](0017/folder-states-and-jobs.md#9-an-index-job-changes-a-few-folders-at-a-time) (section 9). Amended 2026-12-31: after 50,000 photos, reading goes on [a moment later](0017/checks.md#a-moment-later) (section 4). Amended 2027-01-01: a [folder that couldn't be read](0017/before-a-label-moves.md#unread-folders) holds up labels too (section 4).
- **Date:** 2026-12-22
- **Decides:** what happens when a folder can't be read, disappears, comes back or shares its name with another; when a photo counts as the same photo after a move; and the one schema change these need (domain invariants D4, D5, D17 and D19; step 2 of [issue #102](https://github.com/chidori-photo/chidori/issues/102)).

## Context

The M1 review found that one bad folder blocks all indexing, and that renaming or moving things on the NAS loses color labels. The issues overlap: #103, #104, #108, #109, #112, #113, #118, #119, #128 and #158 all change folder states or how photos are matched. This decision settles them once.

It builds on [decision 0016](0016-nas-connection-checks.md) for telling an outage from a real change, and on [decision 0009](0009-quick-content-hash.md) for fingerprints.

## Decision

Each rule stands here in one sentence. What exactly it says, why, and what it costs is in the file that it links to. Whoever changes a topic reads and changes the file of that topic:

| File | Topic | Sections |
|---|---|---|
| [folder-states-and-jobs.md](0017/folder-states-and-jobs.md) | Folder states, index jobs, folders that fail or are slow, new folders | 1, 2, 6, 9 |
| [missing-files.md](0017/missing-files.md) | When a file or folder is missing or back, and names that differ only by case | 3, 5 |
| [matching.md](0017/matching.md) | When a new photo is a moved one, and how a round of matching goes on | 4 |
| [before-a-label-moves.md](0017/before-a-label-moves.md) | The last looks before a label moves, and what it waits for | 4 |
| [checks.md](0017/checks.md) | The two kinds of checks, their order, when they start, and ffprobe | 4 |
| [changed-folders.md](0017/changed-folders.md) | What the times of folders decide: which are listed, and which photos are looked up | 4 |
| [chosen-folders.md](0017/chosen-folders.md) | Check Folder for Changes | 4 |
| [fingerprints.md](0017/fingerprints.md) | What a fingerprint proves, how many are read, and when labeled photos are | 4, 8 |
| [twins.md](0017/twins.md) | An item stands for one photo, and photos that look alike to a listing | 8 |
| [safe-to-move.md](0017/safe-to-move.md) | Whether a folder can be moved outside chidori | 8 |
| [schema.md](0017/schema.md) | Columns, indexes and migrations | 7, 8 |

### 1. Folder states stay the same four

- **States:** when a folder was last checked, why it failed, and whether it is missing or chosen are stored next to its state ([in full](0017/folder-states-and-jobs.md#1-folder-states-stay-the-same-four)).

### 2. One bad folder doesn't stop a job

- **Failed folders:** a job records the failure and goes on without the folder, and only five in a row interrupt it ([in full](0017/folder-states-and-jobs.md#2-one-bad-folder-doesnt-stop-a-job)).
- **Slow folders:** a folder that took too long gets one more try at the end of the job ([in full](0017/folder-states-and-jobs.md#slow-folders)).

### 3. Missing files and folders

- **Missing:** a file or folder that a listing no longer shows is looked up by itself before it counts as missing, and it keeps its label and everything else ([in full](0017/missing-files.md#3-missing-files-and-folders)).
- **Coming back:** a missing item is back only if a file in its place has its size and time ([in full](0017/missing-files.md#3-missing-files-and-folders)).
- **Another name:** if a folder is gone and a new one next to it has the same content, a check gives it the new name, and everything in it stays. Until then it waits, for a day at most ([in full](0017/missing-files.md#renamed-folders)).
- **In steps:** a large folder goes missing 500 folders and items at a time, from the inside out ([in full](0017/missing-files.md#missing-in-steps)).

### 4. Recognizing moved and renamed files

- **A move** needs exactly one missing and one new photo with the same size and fingerprint, anywhere in the library ([in full](0017/matching.md#4-recognizing-moved-and-renamed-files)).
- **Large moves** are saved in steps, and what moves a label waits until all sizes of the round were looked up ([in full](0017/matching.md#steps)).
- **Waiting sizes:** a size with an unread new photo waits, and matching goes past it without reading its photos ([in full](0017/matching.md#waiting-sizes)).
- **The last looks:** before a label moves, chidori makes sure that the original isn't back ([in full](0017/before-a-label-moves.md#original-back)), and opens what seems to be gone ([in full](0017/before-a-label-moves.md#opens-the-file)).
- **What a label waits for:** an unreadable twin ([in full](0017/before-a-label-moves.md#failed-twins)) or a place that can't be looked up ([in full](0017/before-a-label-moves.md#unknown-places)) delays it by one check, and a folder that couldn't be read until it was tried again ([in full](0017/before-a-label-moves.md#unread-folders)).
- **Fingerprints** count only for the file that was listed, and a pass reads at most 50,000 files, 8 at once ([in full](0017/fingerprints.md#what-a-fingerprint-counts-for-and-how-many-are-read)).
- **Two kinds of checks:** one looks for changes in the folders, and the other reads photos without a fingerprint and lists nothing ([in full](0017/checks.md#two-kinds-of-checks)).
- **What is read first:** after the photos that a label can wait for come those that can be copies, and then the rest ([in full](0017/checks.md#copies-first)), and after 50,000 photos the next part follows two seconds later ([in full](0017/checks.md#a-moment-later)).
- **What starts a check of its own:** opening a folder with new files ([in full](0017/checks.md#after-opening-a-folder)), the end of an outage ([in full](0017/checks.md#after-an-outage)), and a picture of another file than the catalog knows ([in full](0017/checks.md#pictures-of-other-files)).
- **Changed folders:** a check of all folders asks each for its time, lists those that changed first, and lists every other one within a week ([in full](0017/changed-folders.md#changed-folders)).
- **Matching asks folders first:** a photo without a label isn't looked up if neither its folder nor that of the new photo has changed ([in full](0017/changed-folders.md#asks-folders-first)), and neither is one of a size that has to wait ([in full](0017/changed-folders.md#waiting-sizes-not-asked)).
- **Labels wait for folders:** those that changed are listed before a label moves ([in full](0017/changed-folders.md#waits-for-changed-folders)), and others are asked again once the Mac can't repeat an old answer ([in full](0017/changed-folders.md#wait-for-the-cache)).
- **Chosen folders:** the user can have only some folders checked, which goes before every other check and marks nothing as finally gone ([in full](0017/chosen-folders.md#chosen-folders)).
- **When checks start by themselves:** shortly after launch, and 4 hours after the last one ended, but not for a day after Stop Checking ([in full](0017/checks.md#when-checks-start-by-themselves)).
- **Without ffprobe:** a check goes on, and stores new or changed videos like files that can't be read ([in full](0017/checks.md#without-ffprobe)).

### 5. Names that differ only by case or Unicode form

- **Names:** two such names in one folder are one path, and the second spelling is stored so that the user sees both ([in full](0017/missing-files.md#5-names-that-differ-only-by-case-or-unicode-form)).

### 6. New folders and folders that aren't indexed

- **New folders** inside a chosen one are indexed by themselves, and all others only when the user chooses them ([in full](0017/folder-states-and-jobs.md#6-new-folders-and-folders-that-arent-indexed)).

### 7. Schema

- **The catalog** has most of this since its first migration, and whatever came later has a migration of its own ([in full](0017/schema.md#7-schema)).

### 8. An item stands for one photo

- **Replaced photos:** other content under the same name is another photo, so a labeled item goes missing and the file gets a new one ([in full](0017/twins.md#8-an-item-stands-for-one-photo)), without exceptions ([in full](0017/twins.md#no-exceptions)).
- **Older catalogs:** a labeled item that remembered an earlier photo was split into two ([in full](0017/schema.md#the-migration)).
- **Tests:** a random test checks after every step that each label is on the content it was given to ([in full](0017/twins.md#tests)).
- **Twins:** labeled photos that a listing can't tell from others are read again, because only the content says which is which ([in full](0017/twins.md#twins)).
- **The first label** is for the photo that the file has now, also if the catalog still knows another one there ([in full](0017/twins.md#twins)).
- **Labeled photos** get their fingerprint right after the label, and those that were left out come first when the rest is read ([in full](0017/fingerprints.md#fingerprints-for-labeled-and-keyworded-photos)).
- **Safe to move:** chidori says so only if every labeled photo in the folder would surely be recognized afterwards ([in full](0017/safe-to-move.md#safe-to-move)).

### 9. An index job changes a few folders at a time

- **Job changes** are saved 500 folders at a time, so that a label can be saved in between ([in full](0017/folder-states-and-jobs.md#9-an-index-job-changes-a-few-folders-at-a-time)).

## What this gives up

- **A label or keyword is only safe from moves once its photo has a fingerprint.** The photo is read right after it got one (section 8), or by the next scheduled rescan if that fails. A photo moved before that becomes missing, with its label, and a new item appears.
- **A labeled photo that other software rewrites** loses its label to a missing item until 0.6 can relink it.
- **A photo labeled while it was still being copied** can lose its label in the same way.
- **A moved folder's photos show as missing** until chidori has indexed the new place and has read and compared them. So do those of a renamed one if something in it changed too, or if an index job or the tree found the new name first.
- **A renamed folder has its old name** until it was compared, usually for seconds or minutes and for a day at most. A photo of it shown large says that its file is missing.
- **Copying a photo and deleting the original later** isn't recognized as a move if a scheduled rescan ran in between, or the one that fingerprints new photos within minutes. The label stays with the missing item.
- **A photo moved into a folder that wasn't chosen** shows as missing until the user indexes that folder.
- **Labels of twins can be on the wrong photo until the next daily check,** which is at most a day while chidori is open.
- **A photo that is overwritten in place** is noticed only when its folder is listed, which can take [a week](0017/changed-folders.md#changed-folders).
- **If unlabeled twins changed places, the first label given afterwards** is for the photo in the file. The grid can show the thumbnail of the other one until the file was read, usually within a second. In these cases, accepted because they are rare and a rule for them made two reviews find worse ones, it ends on the other photo ([twins](0017/twins.md#twins)):
  1. **chidori quits, or can't read or save the file before the next check,** or the file leaves its place in that time. The label goes to the photo that the catalog knew there.
  2. **A labeled twin that was swapped since the last check gets another label before the next one.** That goes with the first photo.
  3. **Undo across a swap:** undo compares only size and time ([#592](https://github.com/chidori-photo/chidori/issues/592)), so it can give something back to a place that stands for the other photo by now. For example, if a is red and swaps places with b, and before the next check a gets green in its new place and red is removed in the old one, then a single undo puts red on b.
  4. **A twin that chidori has never seen** is in the place of a photo it knows, and gets its first label. The catalog knows no twin, so nothing is read. If a check finds a twin later, the label goes to the photo that the catalog knew there.
- **Not decided yet: a twin that chidori has forgotten.** If unlabeled twins change places, and one of them was never read or is replaced, the catalog can have the same photo in both places. They count as copies then, which no check reads again. A missing one is read when it is back ([twins](0017/twins.md#twins)). But a label ends on the other photo for good if undo gives it back there ([#592](https://github.com/chidori-photo/chidori/issues/592)), or if the two change places once more after one got it. Found by the random test on 2026-12-28 ([#1100](https://github.com/chidori-photo/chidori/issues/1100)), which counts these cases.
- **If twins change places between the first label and the read,** which is a moment, the label goes to the photo that is read.
- **A folder's own color label doesn't follow a move to another folder,** nor a rename that chidori can't be sure of, such as that of an empty folder. The missing folder stays visible with its label, so the user can set it on the new one.
- **Missing items stay in the catalog** until 0.6 adds relinking and removal.
- **Folders that were never completely indexed aren't retried automatically** after a failure. The others are tried again by every scheduled rescan.

- **If chidori quits while it queues a job that indexes folders again,** and the job isn't saved yet, some of these folders are `stale` although nothing changed in them. The next check makes them `indexed` again.

## Alternatives not chosen

- **Letting a label stay when a photo is replaced, until the old one is found.** That was built first, for photos edited in another app and for corrected capture dates. It put labels on the wrong photo for a while, or for good if the old one had no fingerprint, and the maintainer never edits photo files (section 8).
- **Marking only the chosen folder and looking upward from new ones.** Abandoning part of a group couldn't be expressed, and chidori would start the abandoned work again.
- **Letting a scheduled rescan wait for the automatic job.** A paused job would keep the rescan from ever finishing.
- **New folder states such as `failed` or `missing`.** Every combination would need its own state, for example failed but indexed before.
- **Recognizing renamed folders by file IDs.** Those over SMB haven't been checked. Until 2027, renamed folders weren't recognized at all, because matching the files restores the labels that matter most. It leaves the folder's own label behind, and reads every photo again ([#643](https://github.com/chidori-photo/chidori/issues/643)).
- **Giving a folder its new name first and comparing its labeled photos later.** A label could be on another photo meanwhile, and a mistake couldn't be taken back.
- **Comparing small folders while they are opened.** The check starts at once anyway, so it would save nothing.
- **Treating a file whose case and content both changed as a conflict.** The old item can't be confirmed missing on a share that ignores case, and the photo would disappear from the app until the user renames it.
