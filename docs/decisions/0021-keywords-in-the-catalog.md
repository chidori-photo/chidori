# 0021: Keywords in the catalog

- **Status:** Accepted — 2026-12-23. Simplified the same day, after a review and the maintainer's answers. Built since then: storage and what becomes of keywords when files change, undo, the filter bar, adding and removing keywords in the panel ([#248](https://github.com/chidori-photo/chidori/issues/248)), the Keyword List ([#268](https://github.com/chidori-photo/chidori/issues/268)), renaming and deleting in it ([#251](https://github.com/chidori-photo/chidori/issues/251)), and moving a keyword that a typed path would otherwise create a second time ([#389](https://github.com/chidori-photo/chidori/issues/389), approved on 2026-12-24), or by itself ([#531](https://github.com/chidori-photo/chidori/issues/531)). Changed on 2026-12-27: photos that no longer fit the filter stay until the user updates them ([section 9](#9-filtering-the-open-view), [#875](https://github.com/chidori-photo/chidori/issues/875)).
- **Date:** 2026-12-23
- **Decides:** how nested keywords are stored, which photo has them after every kind of change on the NAS, and what undo needs ([#246](https://github.com/chidori-photo/chidori/issues/246); domain invariants D10, D11 and D17).

## Context

Keywords are the user's most important data. They are added by hand and exist only in the catalog. Names and identity are settled in [decision 0004](0004-labels-ratings-keywords.md), comparing names in [0007](0007-path-and-keyword-normalization.md), and moved and replaced photos in [0017](0017-folder-states-and-missing-files.md).

**A keyword on the wrong photo is worse than one that waits.** When nobody can tell which photo a file is, its keywords stay with a missing item, where they can still be found.

**Decided by the maintainer** on 2026-12-23:

- Only photos and videos have keywords, never folders.
- Deleting a keyword also deletes those inside it, after a message with the number of keywords and photos. Undo restores them all.
- Undo restores what it can. It leaves out photos whose file has changed since, and says how many.
- Undo ends when chidori quits.
- A typed name that exists in exactly one place means that keyword.
- `,` `;` `<` and `>` can't be part of a name. Every other character can, `|` and `/` included.
- Photo files are never edited, and there are no sidecar files. So other content under the same name is another photo.

## Decision

### 1. Storage

| Table | Holds |
|---|---|
| `keywords` | Each keyword with its parent, its name, and the name for comparing |
| `media_item_keywords` | Which item has which keyword |

The statements are in section 8.

- **A parent column, not a closure table.** Finding the nested keywords takes 0.08 ms instead of 0.02 ms, which nobody notices, and there is no second table that could contradict the first.
- **Applying a nested keyword stores only that keyword.** "Rome" in "Italy" isn't also stored as "Italy". A search for Italy looks for Italy and everything nested in it. So moving a keyword changes no photo. If the user gives a photo Italy as well, both are stored, and removing Rome leaves Italy.
- **Moving a keyword** changes its `parent_id` and nothing else. It is a change of its own (`moveKeyword`), or part of the transaction that gives keywords to photos. The catalog refuses to put it into itself or something inside it, or next to another keyword with its name. A new keyword can't take the place that it has just left either, because undo couldn't put both back. One step moves a keyword only once. A step that gives keywords to photos refuses to move any if it has no keyword or no photos, because the user meant those photos.
- **SQLite refuses to delete an item or a keyword that is still linked** (`RESTRICT`). A match that removes an item has to move its keywords first, or it fails as a whole. No cascade can drop them silently.
- **Which photos in a folder have it,** with or without its subfolders: look at each photo's own keywords.

```sql
WITH RECURSIVE
    inside(folder_id) AS (…),  -- as in CatalogDatabase+Shuffle.swift
    wanted(id) AS (            -- the keyword and everything nested in it
        SELECT :keyword
        UNION SELECT keywords.id FROM wanted JOIN keywords ON keywords.parent_id = wanted.id
    )
SELECT items.id
FROM inside CROSS JOIN media_items AS items ON items.folder_id = inside.folder_id
WHERE EXISTS (
    SELECT 1 FROM media_item_keywords AS links
    WHERE links.item_id = items.id AND +links.keyword_id IN (SELECT id FROM wanted)
)
```

- **In the whole library:** start from the keywords, because no folder has to be compared. A rare keyword is found at once. (Not built yet, see section 9.)

```sql
WITH RECURSIVE wanted(id) AS (…)  -- as above
SELECT DISTINCT links.item_id
FROM wanted CROSS JOIN media_item_keywords AS links ON links.keyword_id = wanted.id
```

The `+` matters. It keeps SQLite from looking up every nested keyword for every photo, which took 115 ms instead of 2 ms for 10,000 photos. The review suggested `CROSS JOIN wanted` instead. That took 31 ms with 151 nested keywords, because it compares each link with all of them. `ANALYZE` changed neither.

**Measured** on 2026-12-23 on the Mac's SSD: a made-up catalog 4 with 3,500,000 photos in 3,897 folders, plus 2,000 keywords in 6 levels and 5,000,000 links. The most used keyword had 503,648 links, and the largest branch 151 keywords with 686,262. SQLite 3.55 with foreign keys and `synchronous = FULL`, called from a Python script, so without the app's own work. The files were in memory, and the Mac was busy. The links had one more small column then, which this version doesn't need.

| | Median |
|---|---:|
| Photos in the largest branch: folder of 10,000 | 2 ms |
| … folder with subfolders, 20,000 | 4 ms |
| … group of 100,000 | 22 ms |
| … whole library, 608,822 found | 0.2 s |
| A keyword with 292 photos in the whole library | 0.05 ms |
| Add a keyword to 10,000 photos, each compared first: one folder / all over the library | 17 / 147 ms |
| Remove it again | 5 / 117 ms |
| Load all 2,000 keywords for autocomplete | 0.5 ms |
| Keywords of 10,000 selected photos, with how many have each: one folder / all over | 3 / 11 ms |
| Count the photos of the largest branch, each once | 0.13 s |
| Delete the keyword with 503,648 links | 0.4 s |
| Put it back with its links | 1.0 s |
| Size of the catalog: before / after | 1,063 / 1,193 MB |

With the app's own work, adding a keyword to 10,000 photos takes about 0.15 s ([keywords.md](../benchmarks/keywords.md)).

Browsing goes on during all of these, because the catalog has a write-ahead log. Autocomplete searches the loaded keywords in memory and never asks the catalog.

### 2. Which photo has them after a change

**An item keeps its keywords, because it always stands for the same photo.** They hang on its ID, so nothing is copied when it follows its photo. [Decision 0017, section 8](0017/twins.md#8-an-item-stands-for-one-photo) has the rules, the reasons why there are no exceptions, and what is built first. They are the same for labels and keywords:

| What happened | Afterwards |
|---|---|
| **Moved or renamed**, also with its folder | The missing item takes over the new place with its keywords |
| … and the new item there already got some | It has both. They were given to the same content, and one can't contradict the other |
| … but the two have different labels | Nothing is matched. Both items keep what they have |
| **Copied** | The original keeps them. The copy is a photo of its own, without keywords |
| **Replaced under the same name** | The item goes missing with its keywords. The photo that is there now has none |
| **Missing**, or its folder is missing or was removed | The item keeps them. Nothing is deleted |
| **Only its time changed** | The same item. Its fingerprint shows that it is the same photo |
| **Back in its place**, same size and time | The same item, with the same keywords. What was given to the photo that was there meanwhile goes missing with that one |
| **Back or found elsewhere**, same content | The next scheduled rescan brings the item back, if it has a fingerprint |
| **Several new copies or several missing items** with the same content, or no fingerprint | Nothing is matched. The missing item keeps its keywords |

**The guard for system invariant [S9](../ARCHITECTURE.md#system-invariants) is the one for labels.** A change names each photo with its ID, folder, name, size and modification time as the window showed them. The catalog compares all of them (`isStillInPlace`) and writes in the same transaction. If one has changed, nothing is written, and the window reloads. A missing item can get keywords like any other, because it still stands for its photo. For selected photos that the window hasn't loaded, as after ⌘A, these details are read when they are selected and kept until the change. They must not be read again right before it, or the comparison would prove nothing.

**Going on with the other photos** ([#1390](https://github.com/nledford/chidori/issues/1390)). After such a refusal the window reads the photos again and deselects those that are others by now (`readRefusedItems`). The message says how many, and has a button that makes the same change for those that stayed selected. Nothing changes before the click.

- **It goes the same way as the change itself** (`AppModel.changeOthers`): the same functions, questions, limits, comparison in the catalog and single step to undo. If one more photo has changed, none of them gets it, and the message has the new numbers.
- **It is only for the photos that the user has in front of him.** A number goes up whenever he selects, opens, filters or sorts something (`SeenPhotos.Moment`), and the button counts only as long as it is the same, so it doesn't come back with the same selection. Photos that chidori itself deselects end it too. Going to another one of the selected photos in Loupe view doesn't.
- **A change of keywords is kept as it was,** with the answers to questions and what is to be moved, and is compared with the keywords once more. Edit > Repeat has only what was added, without moves, and nothing that was taken away, so the button doesn't use it. What it adds is what Repeat adds next.
- **A photo that the catalog couldn't read when it was selected** is deselected too, but the message doesn't say that it changed.

**Unsupported files get no keywords** ([#512](https://github.com/chidori-photo/chidori/issues/512)). chidori can't show them, so nobody can see what a keyword would say. `MediaItem.canGetKeywords` decides that, and the catalog asks it for the items as they are inside the transaction, not as the window showed them. In a mixed selection, photos and videos get the keyword, and a message says how many files were left out. If no item is left, nothing is written: no keyword is created or moved either (`noItemCanGetKeywords`), because moving one was only meant for the photos that get it. "All" in a mark or a number means all photos and videos of the selection, so adding always ends in a check mark; a keyword that is only on an unsupported file is listed too and can be removed.

The window can be behind in both directions. What it knows turns buttons and the field off, but a key always asks the catalog, and after a refusal the window reads the files again. `⌘K` changes nothing, so if the field is off, the panel only reads the files again.

Keywords that are there stay, because a photo that can't be decoded for a while is stored as unsupported too, and is a photo again later. So only adding by the user is refused. Removing, undo, redo and matching moved photos ask nothing of this kind, and undo can put a keyword back on such a file. Color labels are allowed as before.

**How the window does that** (`AppModel.photosToChange`, `UnseenSelection`), for color labels too: whenever the selection changes, it reads the details of those selected photos that aren't loaded and weren't read yet, in the background, and forgets those of photos that are deselected. So a click on a photo in view reads nothing, and a growing selection only what is new. ⌘A with 20,000 photos that nobody scrolled to took 0.23 s in the background and 5 ms on the main thread (debug build, measured once). Beyond 100,000 photos it reads nothing, because so many can't be changed at once. An unselected photo whose context menu opened while it was loading is read at the moment of the change: the window never showed what it was. If a photo is loaded later, what was read when it was selected still counts. A read that nobody needs anymore stops after at most 2,000 photos. If a check recognizes a selected photo in another item, that one is selected instead (`selectInstead`), but with the details that the check found, and only if those are of the photo that the user chose. So a file that was saved in its place, before the check or after it, gets nothing. After a refused change, each of its photos, loaded or not, is read again and compared with what it was when it was selected. An item that stands for another photo by then is deselected, as for labels, and so is one of which nobody knows what it was. Since [#810](https://github.com/chidori-photo/chidori/issues/810) that is every item with another file ([decision 0017, section 8](0017/twins.md#8-an-item-stands-for-one-photo)), also under the same name, and before only one that had moved too. The window also deselects it without a refused change, as soon as it shows the new file in place of one that it had shown before; a selected photo that it never showed (after ⌘A) is deselected with the refused change. The others count as they are from then on. A change made before that is over is still compared with the details from before. Labels still read these details right before the change, and only check that the photo is still in the view.

**What a picture shows counts too** (`SeenPhotos`, 2026-12-29, [#642](https://github.com/chidori-photo/chidori/issues/642), [#1045](https://github.com/chidori-photo/chidori/issues/1045)). The details can be those of the earlier photo while the thumbnail or the large photo already shows a new file in its place. The catalog can't notice that, because the details from the window fit its own. So each picture says whether its file has the size and time that the catalog knows (`PictureSource`), and `photosToChange` treats a photo whose picture shows another file like one that has changed: nothing is written, and the window says so at once.

- **It stays so after the picture is gone from memory,** because the user can remember it, until the catalog has noticed the new file or a check of the folder is over. A check doesn't count for a file that was first seen while it ran, unless it found that very file: it may have listed the folder before. Such a photo waits for the next check.
- **The folder is checked soon** ([decision 0017](0017/checks.md#pictures-of-other-files)), and the photo stays selected meanwhile, so that Loupe view goes on showing it.
- **After the check, the new photo is selected only if it is the one on the screen** (`AppModel.decide`): in Loupe view the large photo, or its thumbnail until that is there; for the other selected photos in the filmstrip and for those in the grid, the thumbnail in view. The item that is in this place by then must have the size and time of the file whose picture that is, to the second as everywhere. It is the same item, or a new one if the earlier photo has a label, rating or keyword and is missing now. Then the user can change it at once. In every other case the item is deselected: the picture was of yet another file, of none or of an unknown one; it is out of view; or Loupe view shows the earlier photo large while only its thumbnail in the filmstrip is new. So is a new item that isn't in view, for example in a smart collection. Otherwise the next label could reach a photo that he never saw.
- **The change isn't passed on to the new photo.** It would have to wait for the check, and nobody would know whether the user chose the photo by its picture, or by the name, the label and everything else that are still those of the earlier one.
- **If the user still sees the earlier photo,** from the cache or because it was read before, the change is for that one, and goes missing with it.
- **An answer to a question, and undo, are about the photos as they were before.** A picture that arrives while the question is open doesn't stop the answer.
- **With more than 100,000 photos selected,** nothing can be changed, and the window releases the details also of selected photos. For when the user selects fewer again, it remembers what those were that were active, which includes each one that Loupe view showed. If another file is in the place of one, it is deselected as soon as its details are read again, whether for the filmstrip, ahead of the next step, or after a refresh, and until then it can't be changed. One that was only moved can. A photo that he goes to for the first time counts as it is then, as with one selected photo, also if he saw an earlier thumbnail in its place.

**Tested with a model** that uses the real schema: 3,000 random libraries with 60 steps each, and 32,000 more. Photos are moved, copied, replaced, rewritten, half copied, put back under their old names and given other times. Inboxes are refilled. The user adds and removes keywords and labels from a window that can be out of date, deletes keywords and undoes, also between the writes of a rescan. chidori quits between two writes, and files change while they are being read. After every write, **each keyword was on exactly the content it was given to**, and none was lost. In the 3,000, 12,149 items went missing because their file was replaced, and 5,193 followed a move. After two complete rescans, 91 % of the keywords whose photo was in exactly one place were on it. The others waited on a missing item: there had been several copies, two labels, or no fingerprint yet. These steps are far harsher than real use, so the share says nothing about a real library.

28 written sequences passed as well, among them those of the review. So did quitting after each of their 164 writes. Then each rule was removed once:

| Rule removed | Result |
|---|---|
| A replaced item with keywords goes missing | Wrong photo in 2,905 of 3,000 libraries |
| It keeps its own size, time and fingerprint | Wrong photo in 2,900 |
| It only comes back for the same size and time | Wrong photo in 2,448 |
| A change is compared with what the window showed | Wrong photo in 824 |
| The catalog looks at the keywords when it saves the file | Wrong photo in 353 |
| Size and time are compared after hashing | Wrong photo in 103 |
| A changed file has no fingerprint until it is read again | Wrong photo in 91 |
| A new item hands over its keywords before it is removed | Lost in 284, or refused by SQLite if only the order is wrong |
| Two different labels are never matched | A label lost in 30 |
| Only one missing and one new item match; wait for files not hashed yet | No wrong photo. chidori would choose between copies, which is the user's to decide |
| Present items are looked up first; wait if that fails; an item with a new file is compared again; a missing item with keywords counts even if it was never compared | No wrong photo. Moves are missed, each shown by a written sequence |

The model isn't the real indexer, so it doesn't replace the tests in section 7.

### 3. Ratings

Built since, with rejected photos: [decision 0025](0025-ratings-and-rejected-photos.md). At first it was left out here. A rating is one column of `media_items`, which a later migration adds within seconds. Preparing it would mean deciding now about its index and its default, for something that comes after the MVP. [#252](https://github.com/chidori-photo/chidori/issues/252) follows the same rule: an item with a rating goes missing with it when its photo is replaced.

### 4. Undo

Undo of color labels and keywords of photos is built, also in the window ([#249](https://github.com/chidori-photo/chidori/issues/249)). So is undo of renaming and deleting keywords ([#251](https://github.com/chidori-photo/chidori/issues/251)). Changes to smart collections and their folders are in the same history ([#1209](https://github.com/nledford/chidori/issues/1209)); [decision 0023](0023-smart-collections.md#5-undo) says what such a step holds and when it no longer fits. So are the color labels of folders, since January 1, 2027. The history stays in memory and ends when chidori quits, so it needs no table. One step holds:

- **For keywords on photos:** the ID, size and modification time of each photo that changed, and which keywords it got or lost. Photos on which the change did nothing aren't in it, so undoing "add Rome" doesn't take Rome from those that had it before.
- **For labels:** the same, with the label before.
- **For labels of folders:** the ID of each folder that changed, with the label before and after. Labeling several is one step.
- **For a rename:** the old name. If another keyword has that name by now, the rename stays, and chidori says so.
- **For a new keyword:** the keyword itself. Undo removes it unless something still uses it.
- **For a moved keyword:** where it was. If it was moved for photos, it is part of the step that gave them keywords, with the new keywords it was moved into.
- **For a deleted keyword:** its row and its links, nested keywords included, each with the size and time of the photo. The most used one took 0.3 s to read and needs about 12 MB.

**If a photo has changed since,** undo leaves it out, restores the others in one transaction and says how many it left out. It compares ID, size and time, but not the place, so photos that were moved or are missing get their keywords back. A new item that a match removed is left out too.

**Undo only takes back what its own step did.** A match gives a missing item the label and keywords of the new one, and nobody can see afterwards that the user gave something to both. So a photo is also left out:

- if its label isn't the one that the step set, or a match has brought it a label since;
- for each keyword that a match has brought since, also if the photo had it already. The step's other keywords are still taken away, and the photo counts as left out once.

**`UndoRule` in the domain decides which photos are left out, and why,** for labels and keywords alike ([#486](https://github.com/chidori-photo/chidori/issues/486)). The catalog reads the photos with one query, asks it and writes the answer, all in one transaction. So the rule has tests of its own, which need no catalog.

The catalog remembers in memory what matches brought (`MatchHistory`), and numbers them. Each change keeps the number of the last match before it, so undo and redo can tell what came later. A change after the match is undone as usual, also if it takes away and gives back the same keyword. It needs no table, because it is only of use to steps that are in memory too. It is written down when the match has been saved, before anything else can be written. A match that fails counts for nothing.

**A deleted keyword always comes back,** with its old ID, its place and its photos. SQLite never gives an ID out again (`AUTOINCREMENT`), so it is free, and earlier steps that name it still work.

- **If its name is taken by now** in that place, it gets the first free number: "Rome 2", then "Rome 3". chidori says so, and the user can rename it. As undo takes the newest step first, this only happens if an undo in between left the other keyword in use.
- **An earlier version gave its photos to the keyword that had the name,** and made all steps mean that one from then on. That needed a second ID in every step, and marks on photos that had the other keyword already. A review still found an order in which undo deleted a keyword that the user had made, after which a step failed for good. A number can't be wrong about anything.
- **A keyword with a photo that was left out isn't deleted again by redo,** because that photo still has it.
- **Deleting the largest branch takes about 2 s,** and so does undoing it ([keywords.md](../benchmarks/keywords.md)). The catalog can be read meanwhile, but not written.

**A moved keyword goes back to where it was,** with its photos and what is inside it: neither was touched. It stays where it is, and chidori says so, if another keyword has its name there by now, or if that place is gone or inside the keyword itself. What the step gave to photos is taken back all the same. Several moves are taken back in the opposite order.

**A folder gets back the label that it had,** if it still has the one from the step. If it has another one by now, or is gone from the catalog, undo leaves it out, restores the others and says so, as for photos. `UndoRule` decides that too.

- **Only the ID counts,** not the name or the place, so a folder that got another name outside chidori gets its label back ([#643](https://github.com/chidori-photo/chidori/issues/643)).
- **A missing folder gets it back too.** It is still in the catalog, keeps its label, and has it when it is found again. So it is treated like a missing photo.
- **If a folder can't get its label, those before it keep theirs,** and that is the step. So ⌘Z takes the label away from these, and doesn't count this as a change that failed.
- **They wait for other changes now.** Until then, folders got their labels beside the changes to photos, and while one was saved, the menu was gray. In one history, the order has to be certain. So a label for a folder can wait for a large change to photos, and one that is chosen meanwhile comes after it.

**A step that can't be done is used up,** so that those before it can still be undone. Undo leaves out what isn't possible with what is in the catalog by now, such as an old name or an old place that is taken. Only if the catalog can't be read or written does the step stay, to be tried again. A keyword that undo deletes because nothing uses it can still be named by newer steps, but not by older ones, and redo creates it again before it comes to those.

**A change that changed nothing leaves no step** ([#538](https://github.com/chidori-photo/chidori/issues/538)), such as a label that all selected photos have already, or removing a keyword that none of them has. It doesn't end redo either. `UndoHistory` decides that for labels and keywords alike, and remembers that such a change came last, because the user may still mean that one with ⌘Z:

- **A message says that nothing changed, and why.** The Edit menu goes on naming the change that ⌘Z would take back.
- **⌘Z before such a change is done undoes nothing,** as when a change fails: nobody could know yet. A message says so. That also holds if another change came between it and ⌘Z. Otherwise a second quick ⌘Z, meant for the change that did nothing, would take back an older one.
- **⌘Z once it is done takes back the older change,** and a message always says which one, also if its photos are in view, where undo otherwise shows no text. `⇧⌘Z` brings it back. Refusing the first ⌘Z was considered, but then the menu would name a change that it doesn't undo.
- **If only some of the photos changed,** the step has only those, as above.
- **Others:** Apple asks apps to [name the change in the menu and to show the result](https://developer.apple.com/design/human-interface-guidelines/undo-and-redo), because people don't always remember which action undo is about. In Lightroom 3, a quick ⌘Z could [undo the change before the one that was meant](https://community.adobe.com/bug-reports-674/p-undo-sometimes-undoes-the-second-previous-action-662918), which was reported as a bug and fixed. What Lightroom Classic does after a change that changed nothing isn't documented.

**Adding keywords never asks, however many photos are selected** ([#890](https://github.com/chidori-photo/chidori/issues/890), decided by the maintainer on 2026-12-27). Until then, chidori asked from 100 photos on, or if some had never been in view, as it still does for labels, ratings and taking a keyword away. Those overwrite something, and adding doesn't. A question that comes with every routine step gets confirmed without reading.

- **What the question protected from are photos that the user forgot were selected.** So the message afterwards begins with the number of photos that got the keyword, and then says how many of them weren't in view when the user acted. It comes in the cases in which the question came, or if any wasn't in view at that moment, also with the panel. Showing or hiding the panel leaves it there, and so does opening another folder or refreshing the library, which end any other message about a change: nobody may have read it yet. If some photos had a part of several keywords before, it says "up to" with the largest number that a photo got.
- **It has Undo,** which does what ⌘Z does, but only for that change. The next change takes the message away, and so does pressing Undo, at once. If another change was already waiting then, nothing is undone and a message says so. If ⌘Z undid the same change right before, the button does nothing more, because the message about ⌘Z says what happened. Each step has a number for that (`UndoHistory.newestStep`).
- **The limit stays:** more than 100,000 photos can't be changed at once.
- **The price:** a keyword on forgotten photos is there until the user notices it in the message.

**Redo** follows the same rules. Every undo records what it changed as a step of its own, so redo takes back exactly that. A new change ends redo. If all photos of an undo were left out, there is nothing to redo.

**Only what `UndoableChanges` changed can be undone.** It writes a change to the catalog and remembers it in one step, so the window makes every change to photos, keywords, labels of folders and smart collections there (`AppModel.makeChange`). If the write fails, the history stays as it is.

**In the window,** changes, undo and redo run one after the other in the order in which the user asked for them, so ⌘Z also takes back a change that is still being written. Holding ⌘Z down undoes one change, because nobody could follow more. The menu names folders, such as "Undo Set Red Label on Folder" or "on 3 Folders". So "Undo Set Red Label" is always about photos.

**The last 100 changes can be undone,** and fewer if they are for more than 1,000,000 photos altogether, but always the last one. A photo takes 32 bytes. As arrays have room to grow, a step for 100,000 photos takes 3 to 6 MB, and the whole history about 60 MB at most. Photos with the same keywords share one list of them. If a deleted keyword had many nested ones, the lists can differ, which takes more.

### 5. Names

- Spaces at the ends are removed, and any other run of spaces, tabs or line breaks becomes one space.
- **Invisible characters are removed, not refused,** because text from the web brings them along, and they would make a second "Rome" that looks the same. These are all other control characters, NUL included, and those that Unicode calls default-ignorable, such as zero-width spaces, soft hyphens and marks for the writing direction.
- **Emoji and some scripts need a few of them,** so these stay in the name: U+200C, U+200D, variation selectors, and the tag characters U+E0020 to U+E007F. For comparing and for suggestions, all of them but the tag characters are ignored, so "❤" in color and in black is one keyword. Only tag characters tell the flags of England and Scotland apart.
- Nothing visible left means no keyword.
- **`,` and `;` separate keywords, `>` nests them while typing:** `Italy > Rome` means Rome inside Italy, and `Italy > Rome, Family` is two keywords. `<` has no meaning, but isn't allowed in names either, so that it can get one later. That also holds when renaming.
- **Every other visible character is ordinary,** `|` and `/` included. `|` has no meaning while typing, unlike in Lightroom.
- An empty part, as in `Italy >`, creates nothing and says so. In a list, empty parts are skipped.
- The spelling is kept as typed, in NFC. Names are compared as `CanonicalText.folded` does for paths, so "rome" finds "Rome" and changes nothing about it. Accents count: "Café" and "Cafe" are two keywords. Suggestions ignore them, so that typing "cafe" offers "Café".
- **Typing a name that exists in exactly one place** uses that keyword, wherever it is nested. A new one with the same name elsewhere is an entry of its own in the list. If several have the name, the user picks one from the list, which shows where each belongs. If none has, a new one is created at the top. The first part of a path is found in the same way, and each further part only directly inside the one before.
- **A path that would create a keyword whose name exists elsewhere asks first.** `Travel > Japan` with a Japan at the top offers to move that one into Travel, or to create a second one. Without the question, the older photos would stay with the first Japan, and nobody would notice. A single name never asks, because it means the one that exists.
    - **Each keyword with the name is offered,** with its place, and with how many keywords inside it and how many photos go with it. It keeps them all, and the selected photos get it too. Travel is created if it is missing.
    - **At most eight are offered,** because more wouldn't be read, and only for these are photos counted and compared. The panel says how many others there are. Their full path can be typed, which uses them where they are. One at the top is always offered, because its path is only its name.
    - **Places and numbers follow from the answers before** in the same text. After Japan goes into Travel, Kyoto goes into `Travel > Japan`. If an earlier part changes what is inside a keyword, its number is left out: counting each photo once would take another query for every answer.
    - **It can't go into itself or into something inside it.** Then only a second one is offered, and the panel says why. One text moves a keyword only once, and the place that it came from still means the same one: with Food in Italy, `Asia > Food, Italy > Food` is one keyword if the user moves it.
    - **What the user read is compared in the actor step that makes the change:** the text is read again from the catalog, with the same answers. If any keyword, place or number that was shown is another one, nothing changes and the question comes again. If nothing is left to ask, the text goes back into the field, because the answer was about something else. The same holds for the question about ambiguous names, and for a text without a question: it never creates a second keyword without asking.
    - **Choosing the keyword for `⇧K` moves nothing.** That field changes neither photos nor keywords, so it offers the keyword that exists, in its place, or the new one.
    - **`⇧K` never creates a second keyword silently.** If a new one is chosen for it, and another keyword has one of its names since then, `⇧K` changes nothing, says so, and asks in the field that chooses the keyword. The answer counts from then on, so a second one that the user wanted isn't asked about again. The actor step compares this too.
    - **Other programs:** none of their manuals mentions such a question. Lightroom Classic takes [`animal > dog`](https://helpx.adobe.com/lightroom-classic/desktop/organize-photos-in-lightroom-classic/keywords.html) and [allows the same name under several parents](https://community.adobe.com/t5/lightroom-classic-discussions/two-parents-for-the-same-keyword/td-p/13410298). digiKam's manual [shows](https://docs.digikam.org/en/left_sidebar/tags_view.html) how three tags called Cat become confusing, and moves a tag only by dragging, after a menu that offers Move. Capture One [moves by dragging](https://support.captureone.com/hc/en-us/articles/360002544338-Hierarchical-keywords) too, and Photo Supreme [advises](https://manualsu.idimager.com/version11/HTMLRoot/cataloging/keywording-and-catalog-labels.html) to move labels or merge duplicates later. So, as far as the manuals say, a second keyword has to be noticed afterwards. Dragging and merging come in 0.2.
- **Several parts are matched in order,** and a name that an earlier part creates counts as existing. So `Italy > Rome, Rome` makes one Rome, and the second part means that one. `Rome, Italy > Rome` makes two, because the first part came when there was none.
- **The user is asked about all parts of a text at once,** and nothing changes before the last answer. `KeywordTree.read` works it out in memory: for each part what the photos get, the questions with their possible answers, and what is moved. A part that depends on an open question is asked about after that one, if it is still unclear: with two Foods, `Food > Pizza, Pizza` asks only which Food, because both parts mean the same Pizza. (Until 2026-12-24, the second part offered a new Pizza in each of the two, so the answers could contradict each other.)
- **Move Keyword… moves a keyword without giving it to a photo** ([#531](https://github.com/chidori-photo/chidori/issues/531)), into a keyword that exists or to the top level. If another one there has its name, it is refused with the reason, as in renaming, and nothing is merged ([#545](https://github.com/chidori-photo/chidori/issues/545)). Dragging will do the same ([#537](https://github.com/chidori-photo/chidori/issues/537)).
- **Renaming into a name that exists under the same parent** is refused and changes nothing. Merging comes later ([#545](https://github.com/chidori-photo/chidori/issues/545)). Changing only the case is a normal rename.
- A new keyword and its links are written in one transaction. If the photos are refused, no keyword is left over.

The domain type `KeywordName` enforces this, and `KeywordTree` the uniqueness. In SQLite, only the uniqueness and empty names are checked again.

Before a move or a new name, the catalog reads the place and the compared name of every keyword and asks `KeywordTree`, all in the transaction that makes the change. That is [fast enough](../benchmarks/keywords.md) with 10,000 keywords. It doesn't ask a finished tree: one keyword that something else damaged would then keep all others from being changed.

### 6. Grid, large view and deleting

- **A keyword goes to the whole selection, in the grid and in Loupe view,** and so do labels and ratings ([#1306](https://github.com/nledford/chidori/issues/1306), decided by the maintainer on 2026-12-30 and 31). Until then, a change in Loupe view was only for the photo shown, to keep it off photos the user can't see. But with ⌘A in the filmstrip all of them look selected, and only one of 962 got the keyword. So the number of selected photos is always in sight there, and a click in the filmstrip selects only that photo.
- **All selected photos can get the keywords of the active one** ([#884](https://github.com/chidori-photo/chidori/issues/884)). That is the same call with several keywords, so it is one step to undo and only adds. The keywords are read from the catalog once the changes before are saved. If another photo took its place by then, its item goes missing and still stands for the photo that the user saw, because it has keywords ([decision 0017](0017-folder-states-and-missing-files.md), section 8), so the others get those. If only its file's time changed, the change is refused like any other. There is no clipboard, because the active photo is marked already.
- **The panel** shows how many of the selected photos have each keyword. It shows the parents as part of the name, not as keywords of their own.
- **Deleting a keyword** also deletes those nested in it, and says first how many keywords and photos that affects, missing photos included. If these numbers have changed by the time the user confirms, nothing is deleted and the question comes again. The photos then no longer have its parents either, because those were only implied. If it was the one for `⇧K`, none is chosen anymore, and `⇧K` doesn't create it again. The recent keywords leave it out. Undo brings both back.

- **The recent keywords keep their numbers while they are used** ([#882](https://github.com/chidori-photo/chidori/issues/882), decided by the maintainer on 2026-12-27). Only a keyword that the user types or ticks becomes number 1, at the next selection. One added by its number doesn't, and neither does the one for `⇧K`, which has a key of its own. Until then, each use put a keyword first, so `⌥5` meant another one on the next photo. The price: a keyword that is only used by its number moves back as others are typed, and is gone after nine of them.
- **Repeat adds all keywords of the last change again** ([#893](https://github.com/chidori-photo/chidori/issues/893)), through the same functions as any other, and so it does with a label or a rating. It keeps the keywords by their IDs, and those that were new by their path too, as `⇧K` does:
    - A renamed or moved keyword is the same one. Repeat moves none, also if the change before did.
    - One that undo took away is created again, because Repeat is still about the same change.
    - One that the user deleted is left out, as in the title, and not created again. If that is undone, it is back, and counts as if it had never been deleted: if undo then takes it away too, it is created again.
    - If one would be new, and another keyword has its name since then, nothing is added and a message says so. Repeat doesn't ask as `⇧K` does, because there is no setting that an answer could change: the user types what he wants, and is asked then. The actor step compares this too.
    - What a typed text means is known only once the changes before are saved. If Repeat is pressed before that, it waits, and adds what was typed or nothing.
    - Chosen in the menu, it does what was last when the menu opened, as its title said then. The key does what is last at the press.
    - A change that was refused while it was made, such as for a photo whose file is another one by now, is remembered all the same: the user asked for it, and can give it to the next photo or try again. One that never began isn't, such as with no photo selected.

### 7. Tests

`RandomLabelSafetyTests` stays one test, with labels, ratings and keywords in the same library.

- **The user** also adds and removes one of three keywords, one of them nested, on one to three photos the window shows, deletes keywords, and undoes earlier steps. A refused change must leave everything as it was.
- **After every step,** the keywords in the catalog are exactly those the user gave, each on the content it was given to. The test knows the content from the size and time it wrote each file with, and doesn't ask the catalog. There are no exceptions to this.
- **What random steps rarely reach gets more weight:** a photo is moved, its new item gets a label or the name of a keyword that was just deleted, chidori recognizes the photo, and all of that is undone.
- It counts combined keywords, replaced photos, refused matches, undone steps and keywords that came back with a number, and fails if there were hardly any.

**A second random test is about moving:** keywords are moved, by themselves and for photos, added, renamed and deleted in random trees, all with undo and redo. A simple model works out by itself what each photo and each keyword must have after every step. In half of the runs, other keywords also take the places that moved ones came from. A third one types random texts, answers whatever is asked, and compares the catalog with what the questions said.

Next to these, plain tests for what random steps rarely reach. Removing any rule of moving, or of [0017, section 8](0017/twins.md#8-an-item-stands-for-one-photo) by hand must make the random test or one of these fail:

- each row of the table in section 2;
- a refilled inbox: three photos follow under the same name and none has the first one's keywords;
- a new item with a keyword and a label that a match removes, and one whose label doesn't allow the match: the rescan finishes, and the next one doesn't compare it again;
- undoing a deletion after its name was taken, and after one of its photos was replaced;
- undoing a move after the old place was taken, is gone or is inside the moved keyword;
- `RESTRICT` stops a match that forgot the keywords;
- `KeywordName` accepts `|` and `/`, refuses `,` `;` `<` and `>`, and reads each name that it made as the same one again.

### 8. The migration

`v6_keywords`, after `v5_one_photo_per_item` of decision 0017, or the next free numbers. It adds two tables and a trigger against cycles, and changes no row.

```sql
CREATE TABLE keywords (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    parent_id INTEGER REFERENCES keywords(id) ON DELETE RESTRICT,
    name TEXT NOT NULL CHECK (length(name) > 0),
    canonical_name TEXT NOT NULL CHECK (length(canonical_name) > 0),
    CHECK (parent_id IS NULL OR parent_id <> id)
) STRICT;

-- Two indexes, because NULL never equals NULL in a unique index.
CREATE UNIQUE INDEX idx_keywords_nested_name
    ON keywords (parent_id, canonical_name) WHERE parent_id IS NOT NULL;
CREATE UNIQUE INDEX idx_keywords_top_level_name
    ON keywords (canonical_name) WHERE parent_id IS NULL;

-- Follows the parents of the new parent upward. The keyword mustn't be among them.
CREATE TRIGGER prevent_keyword_cycle
BEFORE UPDATE OF parent_id ON keywords
WHEN NEW.parent_id IS NOT NULL
BEGIN
    SELECT RAISE(ABORT, 'a keyword cannot be inside itself')
    WHERE NEW.id IN (
        WITH RECURSIVE above(id) AS (
            SELECT NEW.parent_id
            UNION
            SELECT keywords.parent_id FROM above JOIN keywords ON keywords.id = above.id
            WHERE keywords.parent_id IS NOT NULL
        )
        SELECT id FROM above
    );
END;

CREATE TABLE media_item_keywords (
    item_id INTEGER NOT NULL REFERENCES media_items(id) ON DELETE RESTRICT,
    keyword_id INTEGER NOT NULL REFERENCES keywords(id) ON DELETE RESTRICT,
    PRIMARY KEY (item_id, keyword_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX idx_media_item_keywords_keyword
    ON media_item_keywords (keyword_id, item_id);
```

As decision 0018 asks, it comes with the recorded catalog 6 and a test that upgrades the one before it with labels, missing items and an unfinished job.

**Tried** on the recorded catalog 4 after the migration of decision 0017: every row stayed the same, and `integrity_check` and `foreign_key_check` found nothing. SQLite refused cycles, equal names under one parent, and deleting anything still linked. With 3.5 million photos it took 0.1 s.

- **Backups** need no change. They copy the whole catalog, so keywords are in them, on the NAS and in iCloud Drive. 5,000,000 links add 130 MB. Checking the 1.2 GB copy took 2.7 s. After quitting, a deleted keyword is only in a backup, for as long as those of the last five days reach back.
- **The shuffle** needs no change. Its index stays, and keywords aren't a grouping criterion yet; [decision 0019](0019-shuffle-strategies.md) already says how overlapping groups would work. A filter hides photos in the finished order, so clearing it brings the same order back.
- **Invariants:** D10 has no closure table and a trigger against cycles, D11 no links to folders, and D17 covers keywords.

### 9. Filtering the open view

A filter has keywords and color labels. A photo needs all of the keywords, where a nested one counts as those it is in, and any one of the labels, where "no label" is one of the choices. It also has to fit the rating, if one is chosen ([decision 0025](0025-ratings-and-rejected-photos.md)). It covers what the view shows: missing photos and other files too, and subfolders only if the view includes them.

- **The answer is a set of IDs,** and `FilterMediaItems` leaves out the others from the order that is there. Nothing is sorted again, and clearing the filter doesn't ask the catalog. The window keeps the order with all photos and always filters that one.
- **What the window asks again:** the whole filter, whenever it or the order with all photos changes. After ratings, keywords or labels change, undo and deleting included, it asks too, but only to compare the answer with the photos in view (below). Working out what one change does to the filter would repeat its rules in a second place, to save the milliseconds [measured](../benchmarks/keywords.md#filtering).
- **While photos are being indexed,** the order with all photos changes several times a second, and a search in a very large view can take longer than that. A refresh that only brings new photos therefore doesn't cancel a search: the window lets it end and then searches once more. Only what the user asks for cancels it: another filter, folder or sort order, or Update. Each of them cancels only a search that started before it. Otherwise every refresh after a new sort order would restart the search, which would never end. Until 2026-12-27, a check that recognized a selected photo in another place canceled it too. But after Update, the new search would have known labels that the user gave meanwhile, and their photos would have gone as well.
- **The whole library goes through the folders too,** as the root with its subfolders. That takes 0.4 s with a million photos and would take about 1.5 s with 3.5 million, calculated and not measured. Starting from the keywords (section 1) is only faster for the whole library and for rare keywords, so that second query waits until the whole library is really searched.
- **A deleted keyword finds nothing,** because no photo has it. An error would say no more. That is what the filter shows if undo takes away a keyword that was new: it stays as the user set it, and redo brings the same photos back.
- **When the user deletes a keyword,** and when redo does it again, the window takes it out of the filter, with those that were inside it. The user has just confirmed that it is gone, so an empty view would only have to be cleared. As with any other filter, the window then shows what fits the rest of it. Undoing the deletion doesn't filter by it again.
- **Whether photos may be lacking** (decision [0015](0015-index-scope.md)) depends on the folders and not on the filter. `FolderTreeMarks.isPartial` answers it from the folder tree in memory, which also stays right when indexing ends without a change to the photos. It counts the same folders as `IndexCoverage.isPartial`: all that aren't completely indexed, but no missing ones.
- **Canceling interrupts SQLite.** Checking between two results, as the shuffle does, wouldn't help while nothing matches, and a few forgotten searches could take up all connections that browsing reads with.

**In the window** ([#250](https://github.com/chidori-photo/chidori/issues/250)):

- **A photo that no longer fits stays until the user chooses Update,** as in a smart collection ([decision 0023, section 8](0023-smart-collections.md#8-an-open-collection)). The maintainer decided that on 2026-12-27 ([#875](https://github.com/chidori-photo/chidori/issues/875)). Until then it disappeared at once, as in Lightroom Classic, and the next change had to wait for the search. The reasons for the change:
    - The photo went from under the pointer, and in random order that looked like another shuffle.
    - A wrong label couldn't be corrected on the photo, because it was gone.
    - The same key behaved in two ways, depending on whether a folder or a smart collection was open.
    - Labeling waited for the search, which would take about 1.5 seconds in the whole library. A key with `⇧` goes to the next photo just as quickly.

    What is given up is the filter "no keyword" as a list that gets shorter by itself. There is no setting for both.
- **What brings and takes photos:**

    | What happens | In a filtered folder |
    |---|---|
    | The user changes labels, ratings or keywords, undoes or redoes it, or renames or moves a keyword | Nothing comes or goes. The photos are compared, and Update is offered if something no longer fits or newly fits. A new name changes nothing about that |
    | The user chooses Update, another filter, another sort order, a shuffle, or Show Photos in Subfolders, or deletes a keyword of the filter | Everything is found anew |
    | Indexing or a check | What left the folder goes. What is new in the folder comes if it fits, as without a filter, also with the button for new photos above. What was there before stays as it is, in view or hidden, also if a check gave it a label. Another item for the same photo takes its place |
    | A color label gets a name of the user's own | Nothing, because the filter asks for the color |
- **It is one comparison for both** (`PhotoComparison`), with the same button, words and pauses. A search after a refresh compares too, so nothing is searched twice while photos are being indexed. A change that the filter doesn't ask about, such as a label under a filter by keywords only, starts none.
- **A filter right after a change** can be read before that change is saved. So the photos are found once more when it is (`searchAgainAfterEarlierChanges`), unless the user has changed others since, which stay. Waiting with the search instead could lock up: a refused change waits for the filter itself.
- **Photos that aren't in view are not selected.** A label or keyword would change them, and nobody would see it. If Update or another filter hides the active one, the next selected one becomes active. If none is left, the next photo in the order that fits is selected, or else the last one before it, so the user stays where they were. A photo that left the folder has no such successor, as without a filter.
- **Labeling waits only after a refused change,** until the photos have been read again (`readRefusedItems`). Until then, another photo can be in view under an ID that is still selected, and would get the next label ([#806](https://github.com/chidori-photo/chidori/issues/806)). So whatever changes labels, ratings or keywords for the selection asks `AppModel.canChangePhotos` first, runs in `afterEarlierChanges` and ends with `filterAfterChange`.
- **Another folder opens without the filter,** and it isn't there again on the way back. That is [Lightroom Classic's default](https://helpx.adobe.com/lightroom-classic/desktop/viewing-photos/browse-compare-photos.html). Its Lock Filters can come later if the maintainer wants it. Nothing is saved across launches.
- **Hiding the bar leaves the filter on.** Lightroom has [a key of its own](https://helpx.adobe.com/lightroom-classic/desktop/introduction-to-lightroom-classic/keyboard-shortcuts.html) for turning it off, `⌘L`.
- **If a search fails,** the photos and the filter stay as they were, and a message offers to try again. So the photos in view always belong to the filter that is named there. If they couldn't be compared after a change, the message says that some may not fit, but only once and not after each further label. Trying again then moves no photo either, and always tells what came of it. If a refresh found something while the user went from one filter to the next, the one in view is searched once more, because otherwise a new photo that fits would be missing. After an update that failed, a refresh still takes nothing out of view, so the message stays until the photos in view are those that fit. Another order, or the photos of subfolders, are already what the toolbar shows. So the next refresh that succeeds shows them all, or the view would mix photos from before and after.

## What this gives up

- **A keyword is only safe from moves once its photo has a fingerprint,** as with labels. Photos get it in the background right after they are given a keyword. If the photo is moved, replaced or touched before that, its keywords stay with a missing item until v0.3 can relink it.
- **A photo that other software rewrites** goes missing with its keywords, and so does one that got them while it was still being copied ([0017, section 8](0017/twins.md#no-exceptions)).
- **A photo that was moved and also changed** isn't recognized.

## Rejected

- **A JSON array of keyword IDs in each item.** SQLite can't index what is inside it, so every search would read all items, and it can't refuse to delete a keyword that is still used. Two tables and an index do both.
- **A closure table,** as planned until now. See section 1.
- **Storing the parents with each photo.** More rows, and every move of a keyword would have to repair them.
- **Letting a new photo inherit the keywords of the one it replaced,** as an earlier version of this decision did in case only a date was corrected. It needed a third table, two more columns and rules for the second replacement, all for something the maintainer never does.
- **Keywords for folders.** To the user, a keyword on a folder would mean its photos, which can be selected with subfolders and get it directly. Otherwise every search would have to look in two places, and new photos in the folder would get keywords nobody gave them.
- **Marking deleted keywords instead of deleting them.** Every query would have to leave them out, to protect against something that undo and backups cover.
- **Saving the undo history.** After a restart, few photos would be known to be unchanged, and nobody expects ⌘Z to reach back to yesterday.
