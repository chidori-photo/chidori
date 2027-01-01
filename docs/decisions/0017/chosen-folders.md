# Checking chosen folders

Part of [decision 0017, section 4](../0017-folder-states-and-missing-files.md#4-recognizing-moved-and-renamed-files).

## Chosen folders

Decided and built on 2026-12-27 ([#637](https://github.com/chidori-photo/chidori/issues/637)). The user often knows which folder has changed, and a check of all folders may reach it only after hours. **Check Folder for Changes** looks for changes only in the selected folders and everything inside them, by the same rules as a check of all folders. What it can't do is look at the other folders, so a photo that moved across the edge needs care.

| What happened | What this check does |
|---|---|
| A photo moved from one chosen folder to another | It sees both places, so the photo is recognized at its end |
| A photo moved in | The new file is read. The item with the same fingerprint still counts as present in its old folder, so that one place is looked up on the NAS. Only if it is gone does the label move. So a copy of a photo that is still in its place stays a copy, and the other folder isn't listed. If the photo has moved on to a third folder, see [below](#copy-in-chosen-folders) |
| A copy of a photo from elsewhere came in, and that photo or its folder was away for a while | The photo counts as missing, but may be back. As before [every match](before-a-label-moves.md#original-back) that would move a label, its old place is looked up, and what is back is brought up to date, also outside the chosen folders. The label stays there |
| A photo moved out | It can't be told from a deleted one. Its item goes missing after its own lookup, and keeps everything it has. The message names the number of missing photos and says to check the other folder too: “Checked “Italy”: 3 new photos, 1 missing. If photos were moved to another folder, check that one too.” |

- **Missing is never final here.** The item goes on being a candidate for every later check, whoever starts it. The check saves neither `last_rescan_at` nor `last_full_rescan_at`. So the daily check is due when it was, and [twins](twins.md#twins) of photos that went missing are still followed until a check of all folders has read them.
- **Photos elsewhere that nobody has read hold up a label.** If a photo is missing or new in the chosen folders, all unread photos of the library with its size are read before anything is matched, because each could be the same one. The [limit of 1,000 of one size](checks.md#after-opening-a-folder) holds. If there are more, nothing is decided about that size, and the label stays with the missing item until they had their turn. Otherwise a copy in the chosen folder could get the label of a photo that only moved out.
- **The present twins of photos that are missing in the chosen folders are read,** also in folders that this check doesn't list. A labeled photo that moved to the place of a twin is found there. Twins of photos that are missing elsewhere are left to the daily check, also those in the chosen folders, unless the label of such a photo is about to move (see [the last looks](before-a-label-moves.md#original-back)). A check of chosen folders saves no time, so each one would read all of them again.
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
