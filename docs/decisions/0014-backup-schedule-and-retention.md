# 0014: Daily catalog backup with five retained versions

- **Status:** Accepted — 2026-12-20.
- **Date:** 2026-12-20
- **Decides:** the backup schedule and retention open decision in [docs/ROADMAP.md](../ROADMAP.md).

## Decision

- **Schedule:** run one automatic catalog backup per day, and [another one after a lot of work](#another-backup-after-a-lot-of-work). Each successful backup creates a new version.
- **Missed backups:** if the NAS is unreachable at the scheduled time, the backup runs once when the NAS becomes reachable again (consistent with [decision 0005](0005-backup-destination.md)).
- **Retention:** keep the backups of the five most recent days: all of the current day, and of each earlier day only the newest. After a new version is successfully written and checked, remove the other chidori-managed backup versions, except [the one with the most labels, ratings, keywords and smart collections](#the-backup-with-the-most-labels-ratings-keywords-and-smart-collections).
- **Scope:** backups go to the NAS ([decision 0005](0005-backup-destination.md)) and exclude thumbnails and caches ([decision 0010](0010-thumbnail-storage.md)). Pruning only touches backup versions managed by chidori inside its backup area, never other files on the NAS.
- **Restore:** the backup must be restorable, and the restore path is tested by hand once ([#70](https://github.com/chidori-photo/chidori/issues/70)).

## How it works

Added on 2026-12-22 with [#210](https://github.com/chidori-photo/chidori/issues/210).

- **Folder:** an existing folder on the NAS that the user chooses once in Settings. It can be on another share than the library, so chidori finds it through its own volume. The app's settings on the Mac hold it as volume identity ([decision 0013](0013-volume-identity-on-smb.md)) and path. Without a folder, or with [its switch](#a-switch-for-each-place) off, no backup goes to the NAS.
- **chidori never creates the folder.** If it is missing, it was renamed, moved or deleted, and a new one would hide that.
- **Refused folders:** one that isn't on an SMB share, because it would be lost together with the Mac, and one inside the library, because backups would be indexed. The second is checked again before each backup.
- **Another folder** starts a new history: its first backup is due at once. If a backup is running, that one ends first, and it doesn't count for the new folder. The files in the earlier folder stay, also the backups.
- **Connection check** ([decision 0016](0016-nas-connection-checks.md)): on a share without the library there is no known photo to read, so chidori reads the start of the newest backup instead. It is the only file there that chidori knows. Before the first backup only the mount is checked. A wrong answer changes just the reason shown and when chidori tries again; nothing is marked or removed because of it.
- **A backup is complete or doesn't look like one.** chidori copies the open catalog with SQLite's backup function to a temporary file on the Mac, checks it with `PRAGMA integrity_check` and `PRAGMA foreign_key_check` and compares its migrations. It sends the copy under a name ending in `.unfinished`, reads it back from the NAS past the Mac's cache, compares SHA-256 checksums and only then renames it. What it sends and what it reads back must also be exactly as long as the temporary file was when it was checked: two copies that end early at the same place have the same checksum. iCloud Drive gets that file only if it still has this length.
- **Names** hold the time in UTC, the catalog number, and [how much of the user's work](#the-backup-with-the-most-labels-ratings-keywords-and-smart-collections) is in the backup: `chidori-20270105T190000Z-catalog-v1-1234-annotations.sqlite`. Before 2026-12-26 they ended after the catalog number. The time comes first, so they sort by time. chidori only removes files with exactly such names.
- **When:** a minute after launch and then every five minutes, chidori checks whether the last backup is a day old, or whether [a lot was changed](#another-backup-after-a-lot-of-work) since. So a missed one is made within minutes after the NAS is back. A missing folder is looked for just as often. After any other failure chidori waits an hour, because each attempt copies the whole catalog.
- **The time of the last backup is remembered on the Mac**, because it matters most while the NAS is away. If the backups are deleted from the NAS, chidori notices nothing and makes the next one a day after the last.
- **A clock that was set back** leaves backups with a time in the future. They count as the oldest, also those from later the same day, or they would push out every new one.
- **Only a release backs up** ([decision 0018](0018-versions-and-releases.md)).

### Damage

Added on 2026-12-25 with [#588](https://github.com/chidori-photo/chidori/issues/588) and [#666](https://github.com/chidori-photo/chidori/issues/666).

- **Checked right after each launch,** besides the check of each copy, because labels given to a damaged catalog are lost when a backup is restored. It runs in the background, without a copy, and [slows nothing down](../benchmarks/catalog-check.md).
- **The check of a copy is thorough, the one after a launch is short** ([#1139](https://github.com/chidori-photo/chidori/issues/1139)). `PRAGMA quick_check` doesn't compare an index with its table. Browsing and following moved photos read some indexes alone, so labels can look as if they were gone, and don't follow a photo that moves. It doesn't notice a row either that names a photo that isn't there. The thorough check finds both. It [takes longer](../benchmarks/catalog-check.md#the-thorough-check-of-a-copy), but the copy is a file of its own, so nothing waits for it. It has no time limit, and quitting ends it.
- **A change that finds damage says so at once** ([#326](https://github.com/chidori-photo/chidori/issues/326)), as if a check had found it. Only the two errors with which SQLite says that the file is damaged or no database count (`SQLITE_CORRUPT`, `SQLITE_NOTADB`), and none that can pass, such as a locked file or a full disk.
- **Only a check that would find the damage takes the message back.** So while the catalog is known to be damaged, the check after a launch is the thorough one. A check that was running already when the damage was found doesn't count.
- **What the last check found is remembered with the number that macOS gave the file.** So the danger is shown as soon as the library is, and a restored backup, which is another file, isn't called damaged.
- **A damaged catalog still opens** if SQLite can read it, because most of the library works and there may be no backup. One that SQLite can't read isn't opened: chidori finds that out with a temporary copy, so the catalog's files stay as they are. The window then helps with restoring.
- **chidori leaves the catalog as it is** (system invariant [S4](../ARCHITECTURE.md#system-invariants)). The user restores a backup, or starts anew as below.

### A catalog that is gone

Added on 2026-12-26 with [#684](https://github.com/chidori-photo/chidori/issues/684).

- **How chidori keeps system invariant [S4](../ARCHITECTURE.md#system-invariants):** before it opens the catalog, it looks at the file without changing anything, because SQLite makes an empty file a new database and deletes the changes that were left next to it. If the file is missing or has no catalog in it, the window says so and helps with restoring.
- **What tells that there was a catalog:** chidori remembers in its settings on the Mac that there was a library. A chosen backup folder, also if it is switched off, a backup or iCloud copy that was made and copies to iCloud Drive that are on count too, because each of them needs a library, and versions before this one remembered nothing else. An empty file, or SQLite's files without the catalog, are enough on their own to ask instead of starting as new, because the settings can be lost too.
- **An interrupted first launch leaves an empty file as well.** If chidori remembers no catalog, the window says only that the file is empty, not that labels are gone.
- **A file that is there but can't be looked at is an error,** never a new catalog: it could be empty.
- **It never looks at the backup folder for that.** The NAS may be away, and the launch doesn't wait for it. If the catalog, its folder and the settings are all gone, as on a new Mac, chidori starts as new, also if there are copies in iCloud Drive.
- **Starting anew is one button in that window.** It makes a new catalog. An empty file, with what is next to it, is moved to a folder `Set aside <time>` beside the new catalog. If a catalog is there again by then, such as a restored backup, that one opens, or the window says that it is damaged.
- **`just release` looks in the same way** before SQLite opens the catalog for the backup, and installs nothing if there is none in the file.
- **Only a release does this.** A development build has no backups, and its catalog is often reset by deleting it.

### The backup with the most labels, ratings, keywords and smart collections

Added on 2026-12-26 with [#684](https://github.com/chidori-photo/chidori/issues/684). Smart collections, their folders and names of labels count since 2026-12-29 ([#1138](https://github.com/chidori-photo/chidori/issues/1138)).

- **Besides the five newest, the backup with the most labels, ratings, keywords and smart collections stays;** the newest of them if several have as many. Otherwise the backups of a catalog that lost some, at once or a few each day, would push out the last good one. While the catalog grows, that is one of the five newest. Otherwise it is one more file, never more.
- **It goes once a newer backup has at least as many,** and is then removed like any other. Whoever doesn't need it, for example after a big clean-up, can delete it: the next one with the most takes its place.
- **What counts:** each label of a photo or folder, each rating, each keyword, each keyword of a photo, each smart collection, each folder for them, and each name of the user's own for a color label. Whatever else the user can add in a later version has to count too.
- **What one number can't show:** what was lost. A catalog with other labels, but as many, counts as much, and whoever adds 40 labels after losing 30 smart collections has more than before, so the last backup with the collections goes after five more days. Changed rules or names count as nothing. The backup of the backup folder on the NAS ([decision 0005](0005-backup-destination.md)) keeps older ones, and covers that.
- **Backups by versions 0.1.17 to 0.2.2** count only labels, ratings and keywords. Their number is lower than it would be now, by as many as there were collections, folders and names of labels. So after the update, a new backup can have the higher number although labels, ratings or keywords were lost since an older one, as long as those are no more than it has collections, folders and names. The older one then isn't kept for having the most, whenever the loss was. It stays only as long as it is one of the five newest days or of the current one.
- **The number is in the file name.** So it needs no settings, which can be lost together with the catalog, holds for a folder that is chosen again, and doesn't make chidori read files from the NAS or from iCloud. It also helps with choosing a backup in Finder.
- **The newest backup from before the names had the number stays until it is deleted by hand.** Nobody knows how much is in it, so no number shows that it is no longer needed. That is at most one more file, so seven in all, besides the earlier ones of the current day.
- **After going back to an earlier version of chidori:** those before 0.1.17 don't recognize names with a number and leave these files alone. Versions 0.1.17 to 0.2.2 read them, but count less themselves. So they keep a backup by a newer version as the one with the most until they count as many without the collections, folders and names. Meanwhile, if as many labels as that or fewer get lost, their own last backup from before the loss isn't kept for having the most.
- **Rejected:** keeping every backup with at least twice as many as the newest. Each clean-up would leave five files for good, and a slow loss would still push out every good one.
- **Rejected:** always keeping the newest backup with any labels or keywords. One label in the new catalog would be enough to lose the old ones.

### Another backup after a lot of work

Added on 2026-12-28 with [#915](https://github.com/chidori-photo/chidori/issues/915). The maintainer decided on 2026-12-27 to try it, and to adjust the number if needed.

- **When:** once about 500 photos were given or lost a label, rating or keyword since the last backup, nothing was changed for 3 minutes, and the last backup is at least an hour old. chidori looks every five minutes, so it comes 3 to 8 minutes after the last change. The numbers are in `CatalogWork`, and in no setting. The daily backup is still due a day after the last one, whatever caused that.
- **Each place has its own count,** as it has its own last backup. With the NAS away, iCloud Drive gets its copy, and the NAS its backup once it is back.
- **What counts:** each photo that a command, an undo or a redo really changed, once for each of them. So a photo that gets a label and then a keyword counts twice, and a command on 10,000 photos is 10,000, but one backup. A change that is about no photo counts as one: to a keyword itself, a smart collection, a folder for them, the label of a folder, or the name of a label. What chidori changes by itself, such as in an index job or when it follows a moved photo, isn't work.
- **Another catalog counts as a lot of work.** chidori remembers the number that macOS gave the file. The takeover from LightCraft puts a new file in its place, and its undo the earlier one. Nobody has counted what is different in it. Restoring a backup also leads to one more backup, minutes after chidori opens the restored catalog.
- **The count is in the app's settings on the Mac,** beside the time of the last backup: how many photos were changed so far, and for each place what that number was when its last backup was begun. It is saved with each change, so it survives quitting. It needs no migration. If the settings are lost, so are the places for backups, and the first backup in a place is due at once. An earlier version of chidori doesn't count, so what is changed with it waits for the daily backup.
- **Of each earlier day only the newest backup stays.** Otherwise a busy day would push out those of the days before. A day begins at the user's midnight, not at that of UTC, which the names have: in New York that is 7 or 8 in the evening, so the last backup of an evening would count as an earlier one of the next day, and go. The rule is the same for Back Up Now and for both places. As before, nothing is removed before the new backup is complete and checked. In iCloud Drive, the newest uploaded copy also stays until a newer one is uploaded.
- **All backups of the current day stay** until there is one from a later day. A mistake that changes many photos, a takeover or a restored catalog soon leads to another backup. If only the newest of the day stayed, that would remove the one from right before, and the number in its name doesn't protect it, because it can be as high or higher afterwards. They are at least an hour apart, unless the user chooses Back Up Now, so there are only a few more files, for a day. The review of [#915](https://github.com/chidori-photo/chidori/issues/915) found this.
- **Rejected:** comparing the number in the name of the last backup with the catalog. It says how much there is. That is the same after 500 photos got another label, or after as many were added as removed. It would also read the whole table of photos every five minutes.
- **Rejected:** counting changed rows with a trigger in the catalog. That takes a migration, and would also count what chidori changes itself.
- **It makes way for thumbnails in view and Loupe view** since December 29, 2026 ([#1110](https://github.com/chidori-photo/chidori/issues/1110)), like every backup to the NAS: one of 8 parts, for two seconds at most ([decision 0016](0016-nas-connection-checks.md)). However long the user scrolls, that makes a backup of 170 parts a minute and a half longer at most. How long it took and the time left include it.

### A second place: iCloud Drive

Added on 2026-12-23 with [#239](https://github.com/chidori-photo/chidori/issues/239), at the maintainer's request.

- **Why:** a copy outside the home that doesn't depend on the NAS or its own backups. It is small, and iCloud Drive is already there. Photos are never copied; the NAS has its own backups.
- **Off until it is turned on in Settings.** It needs no folder on the NAS. chidori uses the folder `Chidori Backups` in iCloud Drive and creates it, because iCloud Drive has no share that could be missing.
- **Never the open catalog.** iCloud could upload a database halfway through a change. The copy is the same checked file on the Mac that is sent to the NAS. It appears in iCloud Drive in one step (`clonefile`), so nothing has to be checked or renamed afterwards.
- **Each place has its own schedule, retries and errors.** With the NAS away, the copy in iCloud Drive is still made, and a problem with iCloud never fails the backup on the NAS. If both are due, the NAS comes first, so that a stalled iCloud Drive can't hold it up.
- **Same names, and the same ones are kept.** The newest uploaded copy always stays too, or copies that never leave the Mac would push it out. While uploads fail, that can be one more file. Removed ones stay in "Recently Deleted" of iCloud Drive for a while.
- **What counts is the upload.** macOS says for each file whether it is uploaded. chidori warns if a copy has waited for three days, or for one day if none was uploaded since iCloud Drive was switched on, and at once if the iCloud storage is full. Settings call the catalog backed up only as of the newest copy that is uploaded, and say so if none is yet.
- **No iCloud entitlement.** iCloud Drive is an ordinary folder on the Mac. chidori has no network code for this.

### A switch for each place

Added on 2026-12-27 with [#960](https://github.com/chidori-photo/chidori/issues/960), at the maintainer's request: over Wi-Fi, the backup to the NAS takes long, because the whole catalog is sent and read back. He wants to try both ways, alone and together.

- **The folder on the NAS and iCloud Drive each have a switch,** in any combination. Choosing a folder switches it on, and switching it on without one asks for a folder. Whoever chose a folder before there was a switch has it on.
- **Off forgets nothing:** neither the folder nor its backups nor when the last one was made. The next one after switching a place on again is due once the last is a day old, or [after a lot of work](#another-backup-after-a-lot-of-work), so switching off and on makes no extra backup. Another folder still starts a new history.
- **The time while a place was off doesn't count as missing backups, and nothing else is left out.** chidori remembers how long there still was until the warning when the place was switched off, at most a day, and goes on from there. So after months without backups there is a day for the next one, as for a first backup. But whatever was overdue still is, and switching off and on, even each day, puts no warning off.
- **An upload from before iCloud Drive was off** doesn't tell whether uploads work now. It counts as the backup it is, for three days, but gives the next copy no more than a day for its own upload. This is so after every switch, however short: at worst the warning comes two days earlier.
- **A backup that is being made when its place is switched off still ends,** and is remembered as the last one. Stopping it would save a few minutes and be one more way to end. A failure is then not reported, and Back Up Now doesn't say that everything worked, because the place is no longer one of them. A copy to iCloud Drive that hasn't begun isn't made.
- **A place that is off never causes a message** and hides none of the other. Only iCloud Drive is a choice like any other, so chidori doesn't ask for a folder then.
- **A catalog that can't be read or copied is about no place.** So chidori says it once, for one place that is on, and goes on saying it if that one is switched off. If it can't be copied, both wait an hour before the next try, unless the user switches one on. Reading it costs nothing, so there is no wait.
- **Both off is allowed.** Settings and the details say that the catalog isn't backed up, and Back Up Now is gray in the menu. `just release` still makes [its own backup](../RELEASING.md#release) on the Mac, because it never uses these places.
- **Restoring looks in both places,** whatever is switched on. If the catalog is damaged or gone, the time of the newest backup is from either as well.
- **How long the last backup took** is shown for each place, from copying the catalog until it is there. A copy on the Mac that both places use counts for both, so that they can be compared. The upload isn't in it, because macOS does that afterwards. The clock for this can't be set and stands still while the Mac sleeps, so neither gets into the time. For backups from before chidori measured this, nothing is shown. The duration is stored with the time of its backup, because an earlier version of chidori notes new backups without it.
- **An earlier version of chidori** has no switch for the folder, so after going back it finds the folder and backs up there again.
- **Rejected:** forgetting the folder instead of a switch. It would have to be chosen again each time, and would start a new history.

### What Settings show while they are open

Added on 2026-12-27 with [#961](https://github.com/chidori-photo/chidori/issues/961): a backup had finished, but Settings showed it only after they were closed and opened again.

- **Each place shows how it ended as soon as that is known.** Before, both waited for the slower one. The first line goes by the older of both as always, so it changes only once both are done. VoiceOver says the result once, at the end. Until then it also holds back what else changes about backups, such as that both places were just switched off: the windows show that at once, and it takes minutes at most.
- **An upload shows by itself.** While Settings are open and macOS hasn't uploaded the newest copy yet, chidori asks it about the files in its folder every five seconds. That reads a few names on the Mac and nothing from iCloud. When the copy is uploaded, iCloud is full, the upload failed, or Settings are closed, it stops. In all cases it still asks every five minutes, which also shows that macOS tries again.
- **Rejected:** waiting until macOS tells. It can tell an app that the state of a file's upload has changed (`NSFilePresenter`), but only for a file in a real iCloud Drive. So no test here can show that this arrives, and if it doesn't, Settings are wrong again without a sign. The search that Apple has for this (`NSMetadataQuery`) covers an app's own iCloud folder, which takes an entitlement.

### How far a backup is

Added on 2026-12-28 with [#963](https://github.com/chidori-photo/chidori/issues/963), at the maintainer's request: over Wi-Fi, a backup to the NAS takes minutes.

- **One bar for the whole backup,** in both places, because they share the copy on the Mac and the NAS comes first. The copy in iCloud Drive then takes a moment. The bar is in Settings, also for the daily backup, and nowhere else.
- **Its row is there for as long as the backup is being made,** so that nothing moves up or down in between. While nobody can say how far it is, macOS's bar moves without a number: at first, until chidori has reached the folder on the NAS, and after a problem. Back Up Now has no spinner in Settings, because Apple advises against changing from one to a bar.
- **Counted, not guessed:** the bytes sent and read back. Copying the catalog on the Mac and checking the copy are one step without a number, "Preparing the backup". It takes about 20 seconds with 3.5 million photos ([measured](../benchmarks/catalog-check.md#the-thorough-check-of-a-copy)) and has about 6% of the bar in a first backup, which stands still meanwhile. SQLite can copy in steps and say how far it is, but that isn't worth a change where the backup has to be right.
- **Sending and reading back have the shares of the bar that they took last time,** which chidori remembers with the backup. In a new folder, they have about half each. The other steps always have the same small share. If the NAS fails, the rest of the bar belongs to the steps for iCloud Drive, so the bar never goes back.
- **The time left** comes from the speed of the last 30 seconds, and only while something is sent or read back: the steps on the Mac are over before it could be known. It assumes that reading back is as much faster or slower than last time as sending is. In the first backup in a folder it can therefore be wrong until the reading begins.
- **Settings ask twice a second while they are open.** The backup only notes its numbers and waits for nobody. Its steps, checks and clean-up are as before.
- **An error, another folder and the switch end the number and the time at once,** also while chidori still looks for the reason, cleans up, or ends a backup that nobody wants anymore. Until that is done, the bar moves without a number.
- **An outage does so once chidori notices it, within a minute.** If macOS reports it, that is at once. If the NAS just stops answering, chidori gives up on the part that it sends or reads after 60 seconds ([decision 0016](0016-nas-connection-checks.md)), and until then the bar stands still. The time goes away sooner: after 10 seconds without a new part, or on a slow NAS after three times as long as a part usually takes.
- **The upload has neither a bar nor a time.** macOS has a percentage (`NSMetadataUbiquitousItemPercentUploadedKey`), but as part of its search, which Apple offers for an app's own iCloud folder, with an entitlement. Whether it also works without one wasn't tried, because only a real iCloud Drive can show it.
- **Rejected:** a bar for each place. Most of the time one of them would stand still, and the copy on the Mac would be in both.

The five are from five days, however many backups there were on each. After that, a mistake is in all of them, and the sixth has the labels, keywords and smart collections from before it only if the mistake left fewer of them all together. So copy a backup you need to another folder first ([how to restore](../RELEASING.md#restore-a-backup-from-the-nas)).

## Why

One backup a day, one more after a lot of work, and versions of five days give bounded storage and a simple recovery window, while the NAS itself is protected off-site by rustic (decision 0005).
