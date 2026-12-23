# 0021: Keywords in the catalog

- **Status:** Accepted — 2026-12-23. The [last section](#for-the-maintainer) lists what is a matter of taste.
- **Date:** 2026-12-23
- **Decides:** how nested keywords are stored, which photo has them after every kind of change on the NAS, and what undo needs ([#246](https://github.com/chidori-photo/chidori/issues/246); domain invariants D10, D11 and D17).

## Context

Keywords are the user's most important data. They are added by hand and exist only in the catalog. Names and identity are settled in [decision 0004](0004-labels-ratings-keywords.md), comparing names in [0007](0007-path-and-keyword-normalization.md), and moved photos in [0017](0017-folder-states-and-missing-files.md), but that one only covers color labels.

A photo has one label but many keywords, and that changes one rule. Whoever sets a label replaces the old one. Whoever adds a keyword says nothing about the others.

## Decision

### 1. Storage

| Table | Holds |
|---|---|
| `keywords` | Each keyword with its parent, its name, and the name for comparing |
| `media_item_keywords` | Which item has which keyword: exactly what the window shows |
| `replaced_keywords` | Only for items that remember an earlier photo (section 2): the keywords that photo had |

The statements are in section 8.

- **A parent column, not a closure table.** Finding the nested keywords takes 0.08 ms instead of 0.02 ms, which nobody notices, and there is no second table that could contradict the first.
- **Applying a nested keyword stores only that keyword.** "Rome" in "Italy" isn't also stored as "Italy". A search for Italy looks for Italy and everything nested in it. So moving a keyword later changes no photo. If the user gives a photo Italy as well, both are stored, and removing Rome leaves Italy.
- **SQLite refuses to delete an item or a keyword that is still linked** (`RESTRICT`). A match that removes an item has to move its keywords first, or it fails as a whole. No cascade can drop them silently.
- **Folders get no keywords,** and nothing is prepared for them. To the user, a keyword on a folder would mean its photos, which can be selected with subfolders and get it directly. Otherwise every search would have to look in two places, and new photos in the folder would get keywords nobody gave them. A table could be added later without changing these.
- **Which photos have it:** for each photo in the folder, look at that photo's own keywords. This one query is fast for every size:

```sql
WITH RECURSIVE
    inside(folder_id) AS (…),  -- as in CatalogDatabase+Shuffle.swift
    wanted(id) AS (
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

The `+` matters. Without it, SQLite looks up every nested keyword for every photo: 139 ms instead of 2.3 ms for 10,000 photos, and 52 s instead of 0.7 s for the library.

**Measured** on 2026-12-23 on the Mac's SSD: a made-up catalog 4 with 3,500,000 photos in 3,897 folders, plus 2,000 keywords in 6 levels and 5,000,000 links. The most used keyword had 503,648 links, and the largest branch 151 keywords with 686,262. SQLite 3.54 with foreign keys and `synchronous = FULL`, called from a Python script, so without the app's own work. The files were in memory, and the Mac was busy.

| | Median |
|---|---:|
| Photos in the largest branch: folder of 10,000 | 2.3 ms |
| … folder with subfolders, 20,000 | 4.3 ms |
| … group of 100,000 | 24 ms |
| … whole library, 608,822 found | 0.67 s |
| Same with a closure table, without the `+`: folder of 10,000 / library | 140 ms / 48 s, as slow as the parent column without it |
| Add a keyword to 10,000 photos, each compared first: one folder / all over the library | 44 / 169 ms |
| Remove it again | 6 / 93 ms |
| Reading a page of 100 photos meanwhile: median / longest | 0.4 / 1.2 ms, same as without |
| Load all 2,000 keywords for autocomplete | 0.4 ms |
| Keywords of 10,000 selected photos, with how many have each: one folder / all over | 3 / 14 ms |
| Count the photos of the largest branch, each once | 0.12 s |
| Delete the keyword with 503,648 links | 0.3 s |
| Put it back with its links | 1.0 s |
| The migration | 2.4 s |
| Size of the catalog: before / after | 1,063 / 1,187 MB |

Browsing goes on during all of these, because the catalog has a write-ahead log. Autocomplete searches the loaded keywords in memory and never asks the catalog.

### 2. Which photo has them after a change

**An item keeps its keywords as long as it stands for the same photo.** They hang on the item's ID, so nothing has to be copied when 0017 lets an item follow its photo. Two cases need more: two items that turn out to be one photo, and a photo that another one replaced under the same name.

**Two items that are one photo: their keywords are combined.** This happens when a new item turns out to be a missing photo. Both sets were given to this photo, and one can't contradict the other. It would be wrong in these cases, so it isn't done:

- The files only have the same content: copies, or several candidates. 0017 doesn't match those.
- Some of an item's keywords belong to an earlier photo it remembers. Only those given to the file itself are combined.

**A photo that was replaced.** 0017 lets a labeled item remember the earlier photo. This now also holds for an item with keywords, under the same conditions. It then shows the earlier photo's keywords next to the new file, because it may only be an edit with a corrected date. They are **inherited**. The catalog keeps them twice: in `media_item_keywords` as shown, and in `replaced_keywords` as the earlier photo had them.

- **Adding a keyword** gives it to the photo that is there now. If it was inherited, `is_confirmed` becomes 1, and both photos have it for good.
- **Removing one** only takes it from the photo that is there now. The earlier photo keeps it.
- **Neither forgets the earlier photo.** Otherwise, giving a keyword to a refilled inbox would leave all the old photos' keywords on the new ones.
- **Changing the color label** still gives up the earlier photo's label, as in 0017. But the item goes on remembering the photo if that one had keywords. `is_label_for_replacement` then says that the label belongs to the file that is there now.

| What happened | Afterwards |
|---|---|
| **Moved or renamed**, also with its folder | The missing item takes over the new place with its keywords, and gets those of the new item it replaces |
| **Copied** | The original keeps them. The copy is a photo of its own, without keywords |
| **Replaced under the same name**, with another capture date | The item stays there and remembers the earlier photo |
| … and the earlier photo is found (**swapped**) | The item follows it with all keywords that photo had, plus any the user gave it in its new place. The new item takes over the replacement, with only the keywords given to that one |
| … and it is replaced again | The keywords given to the second photo go with it to a missing item of its own, which can be matched. The item still remembers the first photo |
| … and the first photo is back in its place | The same, and the item has the first photo's keywords again |
| **Edited in place**: same capture date, or one has none | The item keeps them |
| **File can't be read yet** | As replaced. If it turns out to be an edit, everything shown stays, and nothing is remembered |
| **Missing**, or its folder is missing or was removed | The item keeps them, and what it remembers. Nothing is deleted |
| **Back again**, same size and time | The same item, with the same keywords |
| **Provisional** | Can get keywords like any item. A missing provisional item with keywords is a candidate, like one with a label |
| **Both items have different color labels** | They aren't matched, as before. But the photo's keywords go to the new item, because the photo is there. If the new item or a missing one also remembers another photo, nothing changes |
| **Several candidates**, or a file without fingerprint | Nothing is matched. The missing item keeps its keywords |

**What changes in 0017,** for labels too:

- **A missing item no longer turns back into the earlier photo.** It keeps its file's details and what it remembers, so that either photo can be found. Until now, a photo whose date was corrected lost its label when it was moved later, because nothing knew its new content anymore. That mustn't happen to keywords.
- So matching looks for a remembering item in this order: the earlier photo under the item's name; the item's own file; and, if the item is missing, the earlier photo under any name. As before, the earlier photo only counts if no missing item has that content itself, and if the item is present, the file in its place must be known to be another photo. The second comes before the third so that `IMG_0001.JPG_original`, which exiftool leaves, can't take the keywords when both files are moved.
- If the earlier photo is found while the item is missing, the new item becomes the missing replacement. It is removed if nothing was given to that.
- If the new item itself remembers another photo, it isn't removed: it becomes that photo's missing item, with its label and keywords. In a swap, the replacement then gets a new item.
- A file with the size and time of the remembered photo, in the item's place, is that photo. It isn't necessary to wait for its fingerprint.
- **A scheduled rescan fingerprints photos with keywords or labels first,** before the 50,000 of a pass are used up. Only a photo with a fingerprint is safe from moves. Finding those without one took 0.14 s.

**The guard is the one for labels.** A change names each photo with its ID, folder, name, size and modification time as the window showed them. The catalog compares all of them (`isStillInPlace`) and writes in the same transaction. If one has changed, nothing is written, and the window reloads. For selected photos that the window hasn't loaded, as after ⌘A, these details are read when they are selected and kept until the change. They must not be read again right before it, or the comparison would prove nothing. As with labels, the catalog decides about keywords itself, in the transaction that changes a file or makes a match.

**Tested with a model** that uses the real schema: 3,000 random libraries with 60 steps each, with moves, copies, edits, refills, unreadable files, undo and two full checks at the end. It followed 1,545 moves and 408 swaps. No keyword was lost, and none was on a photo it wasn't given to, except inherited ones. Leaving out confirming, separating the second photo, keeping removed keywords for the earlier photo, or comparing before an undo each made it fail. So did forgetting the earlier photo on every change, as labels do. The model doesn't replace the test in section 7, because it isn't the real indexer.

### 3. Ratings

Not in this migration. A rating is one column of `media_items`, which a later migration adds within seconds. Preparing it would mean deciding now about its index and its default, for something that comes after the MVP. [#252](https://github.com/chidori-photo/chidori/issues/252) follows section 2 like a label does, with a column of its own like `is_label_for_replacement`.

### 4. Undo

The history stays in memory and ends when chidori quits, so it needs no table. One step holds:

- **For keywords on photos:** each photo's ID, size and modification time, and for each changed keyword what was there before: absent, inherited or given. Photos on which the change did nothing aren't in it, so undoing "add Rome" doesn't take Rome from those that had it before.
- **For labels:** the label before, whose it was, and the earlier photo if the change made the item forget it.
- **For a rename:** the old name.
- **For a new keyword:** the keyword itself. Undo removes it unless something still uses it.
- **For a deleted keyword:** its rows of all three tables, nested keywords included, with each photo's size and time. The most used one took 0.2 s to read and needs about 12 MB.

A deleted keyword comes back **with its old ID**. SQLite never gives an ID out again (`AUTOINCREMENT`), so it is free, and earlier steps that name it still work.

**If a photo has changed since,** undo leaves it out, restores the others in one transaction and says how many it left out. It compares ID, size and time, but not the place: an item only changes its place together with its photo, so a moved photo still gets its keywords back. After a swap, size and time differ, and nothing is written. An inherited keyword only comes back if the item still remembers the earlier photo. Redo follows the same rules.

### 5. Names

- Spaces at the ends are removed, and any other run of spaces, tabs or line breaks becomes one space. Nothing left means no keyword.
- **`,` and `;` separate keywords, `>` and `|` go one level down:** `Italy > Rome, Family`. Lightroom Classic [doesn't allow `,`, `;` and `|` in names](https://helpx.adobe.com/lightroom-classic/desktop/organize-photos-in-lightroom-classic/keywords.html) either, and [reads `>` and `|` as nesting](https://lightroom-tools.com/blog/lightroom-classic-keywords). `<` is refused, so that a path typed the other way round doesn't become a name. None of the five can be part of a name, also when renaming. `/` can.
- An empty part, as in `Italy >`, creates nothing and says so. In a list, empty parts are skipped.
- The spelling is kept as typed, in NFC. Names are compared as `CanonicalText.folded` does for paths, so "rome" finds "Rome" and changes nothing about it. Accents count: "Café" and "Cafe" are two keywords. Suggestions ignore them, so that typing "cafe" offers "Café".
- **Typing a name that exists** uses that keyword, wherever it is nested. If several have the name, the user picks one from the list, which shows their parents. If none has, a new one is created at the top. The first part of a path is found in the same way, and each further part only directly inside the one before.
- **Renaming into a name that exists under the same parent** is refused and changes nothing. Merging comes in v0.2. Changing only the case is a normal rename.
- A new keyword and its links are written in one transaction. If the photos are refused, no keyword is left over.

The domain type `KeywordName` enforces this, and `KeywordTree` the uniqueness. The constraints in SQLite only back them up.

### 6. Grid, large view and deleting

- **In the grid a keyword goes to the whole selection, in the large view only to the photo shown,** even if more are selected. For the catalog, both are the same call with one or more photos. There is nothing to object to: only this keeps a keyword off photos the user can't see.
- **The panel** shows given and inherited keywords alike, with how many of the selected photos have each. It shows the parents as part of the name, not as keywords of their own.
- **Deleting a keyword** also deletes those nested in it, and says first how many keywords and photos that affects, missing photos included. The photos then no longer have its parents either, because those were only implied. The rows of `replaced_keywords` go too. If an item then remembers a photo without keywords and label, it forgets it.

### 7. The randomized label test

`RandomLabelSafetyTests` stays one test, with labels and keywords in the same library, because they share the remembered photo.

- **The user** also adds and removes one of three keywords, on one to three photos the window shows, and undoes earlier steps. A refused change must leave all three tables as they were.
- **A wish** is a photo with a keyword. Adding one makes it, removing it from that photo or undoing it ends it, and removing an inherited keyword from the replacement doesn't.
- **After every step:** each wish is held by an item that stands for this photo or remembers it. Each shown keyword was given to the photo there, or it is inherited, and then the remembered photo had it. No item without a remembered photo has rows in `replaced_keywords`.
- **`staysUnderItsName` gets stricter for keywords:** the catalog has to know that they are inherited. `mayKeepForGood` and `mayFollowACopy` stay as they are.
- **A label may now move along with a replacement,** as long as the item remembers the earlier photo. The test that a replacement never brings its item back (`replacementThatComesBackDoesNotGetTheLabel`) changes accordingly.
- It counts combined keywords, separated photos and undone steps, and fails if there were hardly any. As before, removing any rule of section 2 by hand must make it fail.

Next to it, one plain test for each row of the table in section 2, one for a photo whose date was corrected before it was moved, and one that `RESTRICT` stops a match that forgot the keywords.

### 8. The migration

`v5_keywords`. Version 0.0.6 contains catalog 4, so it is a new one. It adds three tables and a column, and changes no row. Existing items that remember a photo have a label, which belongs to that photo, so 0 is right for all of them.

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

CREATE TABLE media_item_keywords (
    item_id INTEGER NOT NULL REFERENCES media_items(id) ON DELETE RESTRICT,
    keyword_id INTEGER NOT NULL REFERENCES keywords(id) ON DELETE RESTRICT,
    PRIMARY KEY (item_id, keyword_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX idx_media_item_keywords_keyword
    ON media_item_keywords (keyword_id, item_id);

CREATE TABLE replaced_keywords (
    item_id INTEGER NOT NULL REFERENCES media_items(id) ON DELETE RESTRICT,
    keyword_id INTEGER NOT NULL REFERENCES keywords(id) ON DELETE RESTRICT,
    is_confirmed INTEGER NOT NULL DEFAULT 0 CHECK (is_confirmed IN (0, 1)),
    PRIMARY KEY (item_id, keyword_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX idx_replaced_keywords_keyword
    ON replaced_keywords (keyword_id);

ALTER TABLE media_items ADD COLUMN is_label_for_replacement INTEGER NOT NULL DEFAULT 0 CHECK (
    is_label_for_replacement = 0
    OR (is_label_for_replacement = 1 AND color_label IS NOT NULL AND replaced_size IS NOT NULL)
);
```

As decision 0018 asks, it comes with the recorded catalog `catalog-v5.sql` and a test that upgrades a catalog 4 with labels, a remembered photo, missing items and an unfinished job. The migration and the rules of section 2 go into the same release, before the first keyword can be added.

- **Backups** need no change. They copy the whole catalog, so keywords are in them, on the NAS and in iCloud Drive. 5,000,000 links add 124 MB. Checking the 1.2 GB copy took 2.7 s. After quitting, a deleted keyword is only in a backup, for as long as the five newest reach back.
- **The shuffle** needs no change. Its index stays, and keywords aren't a grouping criterion yet; [decision 0019](0019-shuffle-strategies.md) already says how overlapping groups would work. A filter hides photos in the finished order, so clearing it brings the same order back.
- **Invariants:** D10 has no closure table, D11 no links to folders, and D17 covers keywords.

## What this gives up

- **A keyword is only safe from moves once its photo has a fingerprint,** as with labels. If the photo is replaced before that, its keywords stay with the replacement, and nobody can tell. If it is moved, they stay with the missing item.
- **A replacement shows the earlier photo's keywords** until a rescan finds that photo, and for good if it never does.
- **A photo that was moved and also edited** before a rescan, or that took the place of another cataloged photo, isn't recognized. Its keywords stay with the missing item until v0.3 can relink it.
- **A photo that was replaced and got keywords, then had its date corrected,** shows only the first photo's keywords. Its own are on the missing item for the version before.

## Alternatives not chosen

- **A closure table,** as planned until now. See section 1.
- **Storing the parents with each photo.** More rows, and every move of a keyword would have to repair them.
- **Forgetting the earlier photo when its item gets a keyword,** as with labels. The model lost keywords this way and left others on the wrong photos.
- **Hiding the earlier photo's keywords as soon as a file is replaced.** Correcting the clock of a whole trip would make them all disappear.
- **Marking deleted keywords instead of deleting them.** Every query would have to leave them out, to protect against something that undo and backups cover.
- **Saving the undo history.** After a restart, few photos would be known to be unchanged, and nobody expects ⌘Z to reach back to yesterday.

## For the maintainer

These are matters of taste. The recommendation is what the text above says. Only keywords for folders and an undo history that is saved would need another migration.

| Question | Recommendation |
|---|---|
| Should folders have keywords? | No. Select the photos in it and give it to them |
| Deleting "Italy": what about "Rome" inside it? | Delete it too, after a message that says how many keywords and photos that affects |
| Undo when 3 of 10,000 photos have changed? | Undo the other 9,997 and say so. Refusing everything would make the step impossible to undo |
| Should undo work after quitting? | No |
| Typing "Rome" when it only exists inside Italy? | Use that one. A second "Rome" at the top has to be chosen in the list |
| May names contain `,` `;` `>` `<` or a vertical bar? | No, so that what is typed always means the same |
| Should color labels follow the new rule for photos whose date was corrected? | Yes. They keep their label when they are moved later, which they don't today |
