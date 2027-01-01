# One photo for each item, and twins

Part of [decision 0017, section 8](../0017-folder-states-and-missing-files.md#8-an-item-stands-for-one-photo).

## 8. An item stands for one photo

Decided and built on 2026-12-23 ([#261](https://github.com/chidori-photo/chidori/issues/261)). It holds for color labels and for keywords ([decision 0021](../0021-keywords-in-the-catalog.md)), and since 2026-12-25 for ratings, rejected included ([decision 0025](../0025-ratings-and-rejected-photos.md)). Wherever this decision speaks of a label, a rating counts like one.

**Why.** Before, a label stayed in its place when the file there changed, because the file might be the same photo with a corrected date. The item remembered the earlier photo and swapped places with a new item once that photo was found. The maintainer never changes a photo file: everything they add or edit is stored in the catalog. So chidori doesn't have to guess.

**The rule.** Other content is another photo, also under the same name, and whatever the capture dates say. When a check finds another file in an item's place:

- **An item with a label or keywords** has the file's fingerprint compared at once, also in an index job and when a folder is opened. These items are few, and it takes one short read each.
  - **The same fingerprint:** it is the same photo. The item only takes over the new time.
  - **Another one, or the item has none:** the item goes missing and keeps what it has, together with its size, time, capture date and fingerprint. The file there gets a new item, which starts empty. Both are written in one transaction.
  - **The file can't be read:** the same as another one. If the volume is gone, the check ends and nothing changes.
- **An item without them takes over the new file.** Nothing the user added depends on it. It counts as new again, so the file is compared even if another cataloged photo was moved over this one.

Nothing is ever shown on a photo it wasn't given to, not even for a while. If the old photo turns up elsewhere, the ordinary matching of missing items brings it back, under any name.

**What counts as the same file:** the same size and, to the second, the same modification time (`KnownFile.isSameFile`), as for missing items that come back ([section 3](missing-files.md#3-missing-files-and-folders)). Every place that asks whether a file changed uses this one comparison. Everything else is another file until the fingerprints say otherwise. If both fingerprints are known and differ, it is another photo in spite of the same size and time ([twins](#twins)).

**A missing item that fits comes first.** If a file has the size and time of a missing item with that name, that item comes back, and the present one follows the rule above: with a label or keywords it goes missing, without them it is removed.

### No exceptions

Each of these could have one. None is worth it: a photo that goes missing with its label can still be found and put right, but nobody notices a label on the wrong photo among thousands.

| Case | What happens | What an exception would risk |
|---|---|---|
| **The file was still being copied** when it was read | If the user hadn't labeled it, the item takes over the finished file. If they had, the label stays with a missing item, because the half file never comes back | An unreadable file is no proof that the next one is the same photo. The label could end up on any photo that takes the name |
| **The file can't be read for a while** | With the same size and time, nothing changes. With others it is another file. If that turns out to be the old photo, a later scheduled rescan brings the item back. The same goes for a NAS that stalls during this one read and answers again right after it | As above |
| **Same capture date, other content**, for example a file that other software has rewritten or an edited photo exported over the old one | The item goes missing with its label | A camera whose clock was reset gives different photos the same date and name, and copies made by an app often have no date of their own. If software ever rewrites many files, the missing items still have folder, name and capture date. A script can then put the labels back in one go |
| **No fingerprint yet**, also if only the time changed | The item goes missing with its label. It only comes back if the same file returns to its place | Without a fingerprint, nothing is known about the old content |
| **Videos** | The same as photos. Many have no capture date, which doesn't matter anymore | None is needed |

The catalog decides this in the transaction that saves the file, from the labels it has then (`KnownFile.owner`). A label that the user sets while the file is read counts too.

### Tests

`OnePhotoPerItemTests` has one test for each case above, for an index job, opening the folder and a scheduled rescan. `RandomLabelSafetyTests` moves, copies, rewrites and replaces photos at random, also while they are read, and checks one thing after every step: **each label is on exactly the content it was given to,** without exceptions. It also interrupts checks at random, by making way, an outage or quitting, and goes on with them. Folders at three levels are renamed and moved with everything inside them. Folders and photos also go and come back while a copy appears elsewhere, some after changing places with a twin, and some get their first label while they are missing or right before the match. No label may leave its photo's place, or go to a copy while the photo is in the place of a twin. Once no later check looks for a missing photo anymore, that photo may not be in the place of a [twin](#twins). The test knows itself which file it served at each read, so a wrong fingerprint in the catalog doesn't mislead it ([#1100](https://github.com/chidori-photo/chidori/issues/1100)).

### Twins

Decided and built on 2026-12-25 ([#513](https://github.com/chidori-photo/chidori/issues/513)). **Twins** are photos in the catalog with the same size and, to the second, the same modification time. If two of them swap names, or one takes the other's place, no listing shows it. Their labels and keywords would stay with the names, on the wrong photos.

- **A scheduled rescan reads labeled or keyworded photos with a twin again,** also if nothing seems to have changed. With the same fingerprint, nothing is written. With another one, it is another photo, and the rule above applies: the item goes missing, the photo there gets a new item, and matching takes the labels to the right places.
- **Missing items count as twins.** If the photo in b takes the place of a deleted one in a, and the user opens the folder of b first, b is missing by the time a is checked.
- **Copies don't.** If all photos with a size and time have the same fingerprint, it doesn't matter which one is where, so none is read. That saves most reads in a library with many copies.
- **A labeled photo that left may be in the place of an unlabeled twin,** where nothing seems to have changed. So its present twins are read again in the same check, also in folders that were checked already or weren't reached. That comes after matching what can be matched, which reads the twins of each photo that it moves by itself, and goes on after an interruption where it was. If there are more than 1,000 for all these photos together, the next check reads the others with their folders.
- **If a photo comes back during a check, these twins are read once more,** because it can be one of them. Two twins can change places while their folder is away. This matters if no new photo looks like the missing one. If one does, the twins are read right before the match in every kind of check ([section 4](before-a-label-moves.md#original-back)). Then two files have the photo, and neither gets the label.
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
- **The new photo always gets a new item,** also in the place of an unlabeled one. The old item is removed then, and the date added starts anew. Otherwise the thumbnail of the old photo would be shown for the new one ([decision 0012](../0012-thumbnail-cache-invalidation.md)).

**The first label or keyword is for the file in that place.** Unlabeled twins can change places without anyone noticing. If the user then labels one, the catalog and the large photo disagree about which photo is there. The user means what they see, so the file decides. Added on 2026-12-25 after three reviews.

- **After the user gives something to a present item that had no label and no keywords, its file is read once more, soon,** if it has a twin. Copies count here too: after an unnoticed swap, the catalog can have the same photo in both places. Undo and redo don't cause such a read. They give photos back what these had.
- **If another photo is there, the item takes it** (`DueReads`), with its fingerprint and details. It keeps its ID and what it was given. That is one transaction, and it happens only if the file is still the listed one and the item has nothing but what it got since. So it doesn't matter how many labels are given quickly, but if undo brings back something older before the read, the item stays with its first photo. An older keyword stays older, also if the user adds it again.
- **A check that comes first follows the same rule,** because the catalog decides this wherever it saves what was read (`KnownFile.owner`).
- **Its pictures are made anew,** in the cache and in the window, because their keys stay the same ([decision 0012](../0012-thumbnail-cache-invalidation.md)). So are those of other items that seemed to have this photo. The window is told which items these are: its own details can be from before a photo was read, and then they don't show that another one is there now. It is told also if the check fails before it is done, or finds nothing else.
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

With 3,500,000 made-up photos, 70,000 of them labeled and 7,000 with a twin, it takes 2.7 s for each check, in steps of 67 ms at most, although 500,000 photos have the same size. With 350,000 photos and 7,000 labels it takes 0.1 s ([move-matching.md](../../benchmarks/move-matching.md#searching-for-twins)). An index of size and time would make it faster, but it would cost a migration and be written with every photo, for a search that runs once a day in the background.
