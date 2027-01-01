# Missing files, and names that differ only by case

Part of [decision 0017](../0017-folder-states-and-missing-files.md#decision), sections 3 and 5.

## 3. Missing files and folders

A folder's contents are compared with the catalog in the same way by index jobs and rescans.

- An absent file or folder is marked missing only after its own lookup, as decision 0016 requires. "Not found" counts, and so does finding something of another kind under that name, such as a file where a folder was.
- **A file whose size or modification time the NAS doesn't say** counts as one that couldn't be read, never as missing or as another file. Its item stays as it is. A new one gets no item until a listing says both, and other files go on without it. If the connection check fails, it is an outage.
- **A folder is found missing** when its parent is listed, or when listing the folder itself finds nothing there. If decision 0016 can't confirm it, because nothing has been indexed yet, it is recorded as failed (`unreadable`) instead.
- **A missing folder** takes everything inside it along, folders and items. No further lookups are needed below it. An `indexed` folder becomes `stale`; one that was `indexing` follows the stop rule.
- <a id="missing-in-steps"></a>**A large one goes missing in steps** ([#903](https://github.com/nledford/chidori/issues/903), 2026-12-31), of 500 folders and items each. Before, it was one transaction, and a label waited until all of them were marked ([missing-folders.md](../../benchmarks/missing-folders.md)). A label, a folder that the user opens or a pause can come in between, and chidori can quit there.
  - **From the inside out:** the folders in it first, then its items, and the folder itself last. So nothing is ever present inside a missing folder, and what is saved at any moment is what a check could also have found: some photos are gone from a folder, or some folders are gone.
  - **Nothing remembers where it was.** The folder still counts as present, so the next check or job finds out again that it is gone, and marks what is left.
  - **A folder of which only some items are missing becomes `stale` at once.** If it is back before the rest was marked, it can have the same modification time as before, and a check would leave it out ([changed folders](changed-folders.md#changed-folders)).
  - **All folders inside are read and checked before the first step,** so damaged data still stops it before anything is changed.
- Nothing is deleted: items, labels and IDs stay.
- **Coming back.** Every scheduled rescan looks up each missing folder whose parent isn't missing. If it is there again, it is no longer missing, it is rescanned if it was completely indexed before, and the missing folders inside it are looked up in the same way. Listing the parent brings it back too.
- **Nothing is there inside a missing folder.** The catalog refuses to save a folder or photo as present in one, new or known, also one that was moved there ([#509](https://github.com/chidori-photo/chidori/issues/509)). It would look present, but nothing would ever check it again. So a folder is always found again before what is inside it. If a folder goes missing after it was expanded, its listing isn't followed up on.
- **A missing item comes back** only if a file at its path has the same size and, to the second, the same modification time. If another item took its place meanwhile, that one follows [section 8](twins.md#8-an-item-stands-for-one-photo), without a lookup, because its file was replaced. Any other file there becomes a new item next to the missing one, and matching ([section 4](matching.md#4-recognizing-moved-and-renamed-files)) decides whether it is the same photo. Camera file names repeat, so a new `IMG_0001.JPG` must not get the label of an earlier one.
- **The tree** shows a missing folder only if it, or something inside it, has a color label or items. Otherwise it is hidden.
- The root folder is never marked missing. If it can't be found, that is reported as a volume problem.

<a id="renamed-folders"></a>

### Folders that only got another name

Decided in December 2026 and built on 2027-01-01 ([#643](https://github.com/chidori-photo/chidori/issues/643)). If a listing no longer shows a folder and shows a new one next to it, a check finds out whether they are the same. Then the folder gets its new name in the catalog, with everything in it, and nothing goes missing or is read for its details again.

- **When they are the same:** names, sizes and times of everything inside fit (`FolderLikeness`), at least one file has content, and the fingerprint of every labeled, rated or keyworded photo was read in the new folder. Exactly one old folder has to fit exactly one new one. Whatever is uncertain goes the long way as before: the old folder is missing, and the new one is indexed and matched.
- **Only checks compare,** because reading 12,000 labeled photos takes about 6 minutes (calculated from 33 a second, not measured). Opening a folder never does.
- <a id="waiting-folders"></a>**Until it is decided, they wait:** the old folder keeps its name, nothing in it is missing, and the new one isn't added. So it is also if the folder above can't be read or still shows the old name, which can be an old answer of the Mac. A check tries to read the one above twice, and then the long way begins.
- **Without a new folder next to it, nothing waits.** A deleted folder is missing at once. So is one with more than 100 gone or new folders beside it, where nothing is compared.
- **A day at most.** From 24 hours after the first listing on, or if the clock was set back behind it, the next listing goes the long way. That saves each step, so it gets done whatever comes in between. The times are in the app's settings (`WaitingFolderStore`), and after quitting, the next check looks at all of these folders again. If they are lost, the day begins anew. A time is cleared once the folder is decided or missing, so another rename later gets a day of its own.
- **What was compared counts only without an interruption** (`ComparedFolders`). If the check makes way, the NAS goes away, or a last look finds the old folder back, everything that was read is dropped, and the next comparison begins anew. Otherwise, another folder that gets the same name meanwhile could pass for the one that was read, and labels would end on photos that nobody has compared. Keeping it and dropping it at the right moments was tried, and two reviews found ways around that.
- **Expanding any folder in the tree ends a comparison too,** because it is the only listing that doesn't interrupt a check (`CatalogIndexer.treeListings`). Nothing is renamed then, and the folder waits.
- **Three times in one check** (`ScheduledRescan.mostComparisons`), because a large folder could hold up everything else while the user keeps opening folders. Then it waits for the next check, within 5 minutes after this one is over. Only comparisons that were dropped count, so the user can rename any number of folders in the same place during one check. A folder that never gets its few minutes without an interruption goes the long way after the day.
- **What stays possible:** while a folder is compared, it gets its old name back, is deleted, and another one with the same names, sizes and times gets the new name, and chidori lists nothing meanwhile. Or the new folder is exchanged for such a one during the last look at both, which looks at the new one first. Then the labels go to the photos of that one, for good: chidori takes a file with the same name, size and time for the same one everywhere, so no later check finds out. It is the same if a folder that was never renamed is exchanged like that. The time of the new folder wouldn't rule it out, because a copy can keep it.
- **If the folder itself was to be listed and is gone,** the one above is listed, and the one above that if it is gone too. Folders that were never completely indexed are only looked up, because no check lists them. A chosen folder inside a renamed one waits with it.
- **If matching finds a photo gone and its folder too,** it asks the same question first, and the photo waits with its folder. Otherwise a new copy elsewhere would get the label of a photo that only has another path. The random test found that.
- **An index job doesn't compare.** It reads everything in the new folder anyway. Neither does expanding a folder in the tree, which lists only folders that may have changed: then the new one is added, and the long way begins. During a check, expanding marks nothing missing. It only ends the comparison, and the folder goes on waiting.
- **What stays as it is:** the folder's label, IDs, ratings, keywords, dates added, the open folder and the selection. Thumbnails are made again. A folder that moved to another one goes the long way, and its own label stays behind.

## 5. Names that differ only by case or Unicode form

- **Two such names in one listing:** use one, and store the other spelling with it so the user can see the pair. Keep the spelling the catalog has, or else take the first in byte order. The job continues. The stored spelling is cleared once a listing no longer shows both.
- **Only one name, but spelled differently than in the catalog:** it is the same path, because the share ignores case. Update the spelling, and treat the file or folder like one whose name didn't change. For a folder, also update the spelling of everything below it.
- A rename keeps IDs, labels and dates added.
