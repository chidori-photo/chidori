# Changed folders, and what matching needn't look up

Part of [decision 0017, section 4](../0017-folder-states-and-missing-files.md#4-recognizing-moved-and-renamed-files).

## Changed folders

Decided on 2026-12-29 ([#638](https://github.com/chidori-photo/chidori/issues/638)). Listing all folders one after the other takes 3 to 5 hours. A folder has a modification time of its own, which changes when something directly in it is created, deleted, renamed or moved. Asking 48,414 real folders for it, 16 at once, took 85 seconds ([measured](../../benchmarks/folder-times.md)). So a check of all folders asks each for its time first, and lists only those that need it (`FolderLook`).

**The order of a check of all folders:**

1. All folders are asked for their times, 16 at once, and one at a time while the user waits.
2. What earlier checks left over is matched and shown. Since 2026-12-30 it comes after the times, because it [needs them](#asks-folders-first). If a folder seems changed, or [couldn't be read before](before-a-label-moves.md#unread-folders), no label, rating or keyword moves yet.
3. Folders that seem changed are listed, and the missing ones looked up. What that shows is matched and shown at once, together with the labels, ratings and keywords that [waited for it](#waits-for-changed-folders).
4. The other folders whose turn it is are listed.
5. Twins that are left are read, then photos with the size of a missing one, and the library is matched.
6. Minutes later, photos without a fingerprint are read, labeled ones first ([two kinds of checks](checks.md#two-kinds-of-checks)). Before, a check read up to 50,000 of those before it looked at the first folder.

**Which folders are listed:**

| The folder | Listed |
|---|---|
| says another time than the stored one, also an older one | first |
| has no stored time, and says one from after its last check or shortly before | first |
| has no stored time, doesn't say one, or can't be asked | yes |
| is `stale` | yes |
| says the stored time | when it is its turn |

- **A time only decides what is listed, and [what matching needn't look up](#asks-folders-first).** Nothing is ever marked missing, changed or back because of it. Listings, lookups and connection checks decide that, as in [section 3](missing-files.md#3-missing-files-and-folders). A wrong time can only make chidori list too much, or notice something later.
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

<a id="unchanged-is-checked"></a>**Whether an unchanged folder counts as checked** for [safe to move](safe-to-move.md#safe-to-move):

- **For the other folders, yes** (the rule of two days). The rule is about copies that nobody has seen and known ones that are gone. A new file and one that is gone both change the time of their folder. Otherwise nearly all folders would always count as not checked for two days, and the answer would never be yes.
- **For the folder itself and those inside it, no** (the rule of one day). There, only a listing counts, because a photo that was overwritten in place doesn't show. Check Now lists these few folders. The user needs it more often than before.
- **What that gives up:** if another program overwrites a file elsewhere with exactly the content of a labeled photo, nobody knows of that copy for up to a week. If the labeled photo is moved in that time, the label can stay missing or go to the copy, which has the same content.
- **Nothing more is stored for it.** A folder with a stored time was unchanged when the last check of all folders ended (`volumes.last_rescan_at`), or was listed by it. `last_checked_at` stays the time of the last listing.

**Not chosen**

- **Listing only folders with a newer time.** A clock can be set back, and some programs copy a folder's time.
- **Trusting times alone, without the weekly round.** Overwritten files would never be noticed.
- **A time for each look at each folder.** That would write 48,000 rows every 4 hours for something that one time of the volume says.

<a id="asks-folders-first"></a>
## Matching asks folders first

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
- everything in a check of [chosen folders](chosen-folders.md#chosen-folders), in one that only reads what is left, and in the check of a single folder, because these ask for no times.

<a id="waiting-sizes-not-asked"></a>**No photo of a size that has to wait is looked up either** (`CatalogIndexer.canWaitForLookup`, 2026-12-31), if the catalog has a time for its folder. It doesn't matter whether it has a label, rating or keyword, whether its folder seems to have changed, or which kind of check it is. As long as another new photo of the size has no fingerprint, the round decides nothing about any of them, whatever the lookup says. On 2026-12-30, a check of the real library looked up tens of thousands of labeled photos with a new copy three times each. That took most of its time, and all of their sizes had to wait.

- **As soon as something can be decided about the size, everything is looked up and read as before,** in the same round and before the decision. So a label can't be lost because its copy was compared too soon. The three cases under "Not chosen" have tests.
- **What such a lookup still did for others** is made up for before any label, rating or keyword moves, just as for the photos above: another labeled photo can be in that place. The check waits, asks the folder, and looks up everything in it if the time isn't the stored one. This holds for all kinds of checks. The folder may be asked for the first time then.
- **Without a stored time, the photo is looked up,** as after a first index. Otherwise the first label that moves would have nearly the whole library looked up.
- **In a folder that this check has already listed, photos are looked up as before.** A check of chosen folders or of a single one keeps the stored time of what it lists. If such a folder has changed, asking it would have every photo in it looked up, after a wait of 45 seconds. In a check of all folders, this costs one lookup for each such photo in the folders that it has listed, in each matching after that.
- **What the folder said counts only while the size waits,** if the check makes way and goes on. After that, the photo is looked up, because a folder doesn't say that a photo was overwritten in place.
- **If an interrupted round has begun to look up the photos in a changed folder,** those of waiting sizes there are looked up, too, unless that still counts. The folder isn't asked again until it is done, so nothing else would find a photo that was moved there since.
- **What it saves,** in a made-up library with 34,560 photos in 480 folders, 265 of them labeled with a new copy that waits (`aCheckOfALibraryInWhichMostPhotosAreUnreadLooksUpHardlyAny`): a check looked up 795 names before, and none now. If a label moves, it looked up 797, and now 2, but it asks 265 folders once more. With a copy of the real catalog on 2026-12-31, a check looked up 2,372 names instead of the 79,507 of the day before, and the first changes came after 515 s instead of 778 s, although the NAS answered more slowly.
- **What it costs:** if a label is about to move, all folders with such photos are asked, 16 at once, and the check [waits](#wait-for-the-cache) for up to 45 seconds. Until now, checks of chosen folders and reading what is left never did either.
- **What it gives up:** a labeled photo of such a size that is overwritten in place is noticed only [within a week](#changed-folders), as all others are, and one that was moved or deleted only when its folder is listed or its size no longer waits. Its label stays with it until then. A place that the NAS refuses to look up [holds up other labels](before-a-label-moves.md#unknown-places) only if it is looked up.

**Before a label, rating or keyword moves,** the round makes up for what it left out:

- All photos with the same fingerprint are looked up after all, whatever their folders say, and after [the wait](#wait-for-the-cache), too. So a second one that is gone is found, and then nothing moves.
- The folders of all other photos that weren't looked up are asked once more, [after a wait](#wait-for-the-cache). Since the first question, the labeled photo can have been moved over one of them, and then a new one like it may be only a copy. Where the time isn't the stored one, all photos in the folder are looked up and followed, also those like no new photo: the labeled one can be in the place of any of them. What was confirmed counts as [looked up](matching.md#remembered-lookups) if the check makes way.
- If a label turns up only after that, or any photo is found gone, or a new one like the labeled one is found, the match waits for another round. That round looks up everything anew and asks these folders again, also after a wait. Without this, a labeled photo that was found gone while the folders were asked again moved its label at once, although some had been asked too early for it.
- <a id="looks-up-instead"></a>**In that next round, a folder's word replaces no lookup anymore** (`RememberedLookups.looksUpInsteadOfBelieving`). While another computer keeps moving photos out of a folder, each one is found gone only after the folder was asked, so no answer would ever be recent enough, and each round would look up the whole folder again. So the photos that were left out are looked up themselves. The folders are still asked, but that only adds to it: where one has changed, all its photos are looked up. Then only a label that wasn't known before the wait needs one more round, and each needs that only once. So a label that was known from the beginning moves in the third round at the latest, however many photos leave, unless the check is interrupted.
- **A label that turns up late moves in the fourth round.** The third still uses lookups from the second, and those are too old for a label whose new photo was only found then. So one more round looks up everything anew. Each such round takes a wait of up to 45 seconds, asks the folders again and looks up every photo that was left out. With 30,000 of them, that is about 3 minutes, going by the 341 seconds that [#1180](https://github.com/nledford/chidori/issues/1180) measured for 58,814 (an estimate, not measured). Another label that turns up during that takes one more, also one that the user gives meanwhile. That is accepted, because it is rare and only takes time.

<a id="waits-for-changed-folders"></a>**Changed folders are listed before a label, rating or keyword moves.** Once a check of all folders has asked for the times, it knows which folders have changed, but not yet what is new in them. A copy of the labeled photo can be there. The random test found that (seed 681): a labeled photo was moved over another labeled one, which is looked up at once, and its label moved there, although a folder with a copy had already said that it had changed. So a match that would move something the user added waits until all folders that seem changed were listed (`ScheduledRescan.hasChangedFoldersToList`). If the listing finds a copy, there are two new photos, and the label stays with the missing one.

- **Photos without any of that don't wait.** Nothing can end on the wrong photo then.
- **It doesn't wait for good, as long as a check gets past those folders.** The wait ends when the check is through with these folders, also if one can't be read, is gone or was left to an index job. In later checks, one that couldn't be read [is tried again first](before-a-label-moves.md#unread-folders). The library is matched right after that. A check that makes way still knows which folders are left. One that begins anew after an outage, quitting or Stop Checking asks for the times again. If every check ended before it was through with them, for example because the NAS seems to be gone each time one of them is listed, the labels would wait until one gets further.
- **Only a check of all folders waits for that.** One of [chosen folders](chosen-folders.md#chosen-folders) or a single one, and one that reads what is left, ask for no times and know of no such folder. They do know of one that [couldn't be read before](before-a-label-moves.md#unread-folders).
- **What it costs:** labels left over from earlier checks, or from opened folders, follow their photos only after the changed folders were listed, and not at the start of the check. The first check after an update that brings the times does that too: no folder has a stored time then, but only those count as changed that say a time from shortly before their last check or later. The others are listed after the labels have moved. Listing 1,000 folders takes about 5 minutes, going by the 3 to 5 hours for all, and reading the new photos in them comes on top. So it is usually minutes, and longer only after a very large change. In return, the matching at the start needn't wait for the Mac's cache.
- **What it doesn't cover:** a copy that comes to a folder after that was asked, also if the folder says so when it is [asked again](#wait-for-the-cache). Then the photos that chidori knows there are looked up, but it isn't listed for new ones until the next check. The label can go to the photo that is known, which has the same content.

<a id="wait-for-the-cache"></a>**The wait before asking again.** The Mac can say what was so before a change, whoever asked before, such as Finder: a folder's time for up to 10 seconds, and the size and time of a single file for up to 31 ([#1245](https://github.com/nledford/chidori/issues/1245), measured on 2026-12-30; there, folder times were old for only about 3). A review of #1223 found that the label then went to the copy for good. So the check waits until 45 seconds have passed since it last found a photo gone, whichever that was, and since it found the new one (`RememberedLookups.timeUntilFoldersTell`).

- **Why that is enough:** the labeled photo had left its place before chidori found it gone. If it was moved over a photo in one of these folders, that folder had its new time by then, and the place its new file. An old answer was fetched before that, and asking again doesn't make it last longer. So 45 seconds later, there is none anymore, neither from the folder nor for a file that is looked up after the wait. A change after chidori found the photo gone can't be the move that took it away. This rests on the measured times: 30.3 to 31.3 seconds for a file, so about 14 are left to be safe.
- **What it costs:** up to 45 seconds in a round in which a label is about to move and some photos weren't looked up. Whatever time has passed since the last find counts, so a long round waits less or not at all. Another round, because something new turned up, can wait again, and looks up all photos that were left out, which takes minutes for tens of thousands. A check matches up to three times, and each time asks a changed folder again and looks up all its photos if a label is about to move. Photos there with a label, rating or keyword and a twin are read, too. A check without such a label never waits.
- **It gives way every second.** Stopping the check ends it at once. Unmounting the volume ends it within a second, and so does an opened folder if nothing has stopped the check for that. The time counts on while the check makes way, and what is left to look up in a changed folder is remembered. So one that is interrupted every few seconds still gets on, but not always: if an opened folder finds a photo gone, the 45 seconds begin anew, and so they do in the next matching of the same check, because that has forgotten when it found the new photos. Only the time that the Mac is awake counts.
- **What it can't rule out:**
  - The NAS refuses to look up the place of the photo in a changed folder in two checks. The label waits [only in the first one](before-a-label-moves.md#unknown-places).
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
