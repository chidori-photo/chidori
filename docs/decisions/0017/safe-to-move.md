# Whether a folder can be moved

Part of [decision 0017, section 8](../0017-folder-states-and-missing-files.md#8-an-item-stands-for-one-photo).

## Safe to move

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
| Another folder of the library was neither listed nor seen [unchanged](changed-folders.md#unchanged-is-checked) for two days, or an index job still has to do it | An unknown copy there could be found before the moved photo, or together with it, or a known one is gone |
| An unread photo of the same size can't be read | The same, as soon as it can |
| A name in it exists in two spellings | After the move, chidori may show the other file |

- **The rule about other folders was found by a random test.** Without it, a copy that nobody had seen yet kept the label from following. Two days and not one, so that the answer isn't no after each day without chidori.
- **Folders that the user never chose, or that never could be read, don't matter,** because nothing in them turns up by itself. Then the answer only holds for the indexed folders, and says so.
- **Where chidori can't look now is a reason too,** although it can last: another folder that couldn't be read for two days, one that waits for an index job, and a photo that can't be read. The first plan was to leave these out, if a label could then at worst wait with the missing photo. But it can go to the wrong place for good. A moved folder is new, so an index job reads it only after a check. If a copy is found before that, it is the only new photo, and gets the label (`aCopyThatChidoriCannotSeeYetTakesTheLabel`). If both are found at once, neither gets it. The details say which reason it is, and offer no button, because trying again changes nothing.
- **One failure doesn't count.** What a check saw in the last two days is known, also if the next one couldn't read the folder. If a known copy is there, the label waits until the folder can be read, and then follows. That a check couldn't read a folder is only remembered while chidori runs. After that, the folder counts as not checked until a check has tried.
- **What stays behind** is said as well: the color labels of folders if they move to another folder, because with [another name in the same place](missing-files.md#renamed-folders) they stay, and the smart collections with a rule about the folder, one inside it, or a path with its name. If neither the folder nor one inside it has a file with content, chidori can't recognize it after a rename either, and the details say "move or rename". For the root folder, only rules about folders count, because its own name doesn't change. A rule about a folder above isn't named, although the photos leave it.
- **Read Them Now** is a check of the folder that also reads all unread photos with the size of a labeled one, without the limit of 1,000 of one size. It also lists the other folders that weren't checked for too long, but reads nothing for them: their labeled photos, twins and new files wait for the daily check and for reading what is left, as if the user had opened these folders. Otherwise, a small folder could take days. If chidori quits during a daily check that hasn't got to such a folder, the rest of that check leaves it out, and the next one reads its twins. It has no hashing limit. Like every check of [chosen folders](chosen-folders.md#chosen-folders), it goes before the others and not before an index job. A second folder comes after the first one, only as long as chidori is open.
- **Why a photo couldn't be read** is only remembered while chidori runs.
- **Reads that are due** are only known in memory (`DueReads`). The count asks for them before it reads the catalog and once more after that. So a photo that gets its first label or is read in between counts as unread.
- **What it can't know:** what changed since those checks or [right before](#old-answers-and-safe-to-move), a photo that another one with the same size and time replaced, and whether the files can be read after the move. If a file can't be read then, its label waits for that.
- <a id="old-answers-and-safe-to-move"></a>**An old answer of the Mac counts as one from right before** ([#1246](https://github.com/chidori-photo/chidori/issues/1246), 2026-12-31). After something has asked a folder for its time or listed it, the Mac can repeat both for a while: the time for about 3 seconds and the listing for about 30 when [measured on 2026-12-30](../../benchmarks/folder-times.md#what-the-mac-remembers), and up to 10 and 40 by the measurement in [#638](https://github.com/chidori-photo/chidori/issues/638). If a copy comes in between, from somewhere else than this Mac, the check doesn't see it, and the answer can be yes. That is the same as if it had come right after the check, which the two days allow anyway, and the next check finds it: the folder's stored time is still the earlier one, or none. So nothing is done about it:
  - **Opening the folder doesn't help,** as it does for a file: macOS doesn't ask the NAS when it opens a folder that it knows.
  - **Asking all folders twice** would: a second answer at least 10 seconds later says what was so at the first question. That is another 85 s for each check of a library with 48,000 folders, to know of 3 to 10 seconds more.
- **Finding it out** takes 2.8 s for a library of 3,500,000 photos with 910,000 labels, and 0.5 s for one folder ([move-matching.md](../../benchmarks/move-matching.md#whether-a-folder-can-be-moved)). It is one read in the background, which holds up nobody. So there is no new index.
