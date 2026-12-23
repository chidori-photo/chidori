# 0021: Keywords in the catalog

- **Status:** Accepted — 2026-12-23, revised the same day after a review. The [last section](#for-the-maintainer) lists what is a matter of taste.
- **Date:** 2026-12-23
- **Decides:** how nested keywords are stored, which photo has them after every kind of change on the NAS, and what undo needs ([#246](https://github.com/chidori-photo/chidori/issues/246); domain invariants D10, D11 and D17).

## Context

Keywords are the user's most important data. They are added by hand and exist only in the catalog. Names and identity are settled in [decision 0004](0004-labels-ratings-keywords.md), comparing names in [0007](0007-path-and-keyword-normalization.md), and moved photos in [0017](0017-folder-states-and-missing-files.md), but that one only covers color labels.

A photo has one label but many keywords, and that changes one rule. Whoever sets a label replaces the old one. Whoever adds a keyword says nothing about the others.

**A keyword on the wrong photo is worse than one that waits.** When nobody can tell which photo a file is, its keywords stay with a missing item, where they can still be found.

## Decision

### 1. Storage

| Table | Holds |
|---|---|
| `keywords` | Each keyword with its parent, its name, and the name for comparing |
| `media_item_keywords` | Which item has which keyword: exactly what the window shows. `is_inherited` marks those that belong to an earlier photo (section 2) |
| `replaced_keywords` | Only for items that remember an earlier photo: the keywords that photo had |

The statements are in section 8.

- **A parent column, not a closure table.** Finding the nested keywords takes 0.08 ms instead of 0.02 ms, which nobody notices, and there is no second table that could contradict the first.
- **Applying a nested keyword stores only that keyword.** "Rome" in "Italy" isn't also stored as "Italy". A search for Italy looks for Italy and everything nested in it. So moving a keyword later changes no photo. If the user gives a photo Italy as well, both are stored, and removing Rome leaves Italy.
- **SQLite refuses to delete an item or a keyword that is still linked** (`RESTRICT`). A match that removes an item has to move its keywords first, or it fails as a whole. No cascade can drop them silently.
- **Folders get no keywords,** and nothing is prepared for them. To the user, a keyword on a folder would mean its photos, which can be selected with subfolders and get it directly. Otherwise every search would have to look in two places, and new photos in the folder would get keywords nobody gave them. A table could be added later without changing these.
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

- **In the whole library:** start from the keywords, because no folder has to be compared. A rare keyword is found at once.

```sql
WITH RECURSIVE wanted(id) AS (…)  -- as above
SELECT DISTINCT links.item_id
FROM wanted CROSS JOIN media_item_keywords AS links ON links.keyword_id = wanted.id
```

The `+` matters. It keeps SQLite from looking up every nested keyword for every photo, which took 115 ms instead of 2 ms for 10,000 photos. The review suggested `CROSS JOIN wanted` instead. That took 31 ms with 151 nested keywords, because it compares each link with all of them. `ANALYZE` changed neither.

**Measured** on 2026-12-23 on the Mac's SSD: a made-up catalog 4 with 3,500,000 photos in 3,897 folders, plus 2,000 keywords in 6 levels and 5,000,000 links. The most used keyword had 503,648 links, and the largest branch 151 keywords with 686,262. SQLite 3.55 with foreign keys and `synchronous = FULL`, called from a Python script, so without the app's own work. The files were in memory, and the Mac was busy.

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
| The migration | 2.3 s |
| Size of the catalog: before / after | 1,063 / 1,193 MB |

Browsing goes on during all of these, because the catalog has a write-ahead log. Autocomplete searches the loaded keywords in memory and never asks the catalog.

### 2. Which photo has them after a change

**An item keeps its keywords as long as it stands for the same photo.** They hang on the item's ID, so nothing has to be copied when 0017 lets an item follow its photo. Two cases need more: another photo takes a photo's place under the same name, and two items turn out to be one photo.

#### Another photo in the same place

A camera uses its file names again, so a new `IMG_0001.JPG` can take the place of an old one. It may also be the old photo with a corrected date. As in 0017, a file with another capture date may be another photo, and so may one that can't be read yet. Otherwise, also if one of the two has no date, it counts as an edit. An item without keywords, label and earlier photo simply takes over the new file, as before.

**The first replacement inherits.** The item remembers the earlier photo, as 0017 lets labeled items do. It goes on showing that photo's keywords next to the new file, now marked `is_inherited`. `replaced_keywords` keeps a copy for the earlier photo.

- **Adding a keyword** gives it to the photo that is there now. If it was inherited, it no longer is, and both photos have it.
- **Removing one** only takes it from the photo that is there now. The earlier photo keeps it.
- **Setting a color label** gives it to the photo that is there now, and gives up the earlier photo's label, as in 0017. `is_label_for_replacement` records that.
- **None of these makes the item forget the earlier photo,** nor does deleting a keyword. Remembering a photo that has nothing left does no harm.

**The next replacement inherits nothing.** The item goes missing and stands for the earlier photo again, with all the keywords that one had. What the user gave to the second photo, a label included, goes to a missing item of its own, with that file's details. The third photo gets a new item with nothing, which is compared like any other. All of this is one transaction. So from then on every keyword is on an item of its photo, and inheriting has ended by itself.

**The same happens at the first replacement if the old photo has no fingerprint.** Nobody could find that photo elsewhere, so nothing would ever take its keywords off the new one. The item goes missing with its keywords, and the new file gets a new item.

**A file that can't be read yet** counts as another photo. If it was the first replacement and turns out to be an edit, the item forgets the earlier photo, and everything shown stays as given. If the item already remembered a photo before, it is a second replacement, and nothing is decided later.

**The rule that must always hold:** an inherited keyword is only on the first replacement, and only while the item remembers an earlier photo that has it. When an item stops remembering, `replaced_keywords` has no rows for it, and none of its keywords is marked as inherited.

#### Two items that are one photo

A scheduled rescan finds that a new item is a photo the catalog already knows. There are two such matches, each in one transaction:

- **A move:** the new item has the file of a missing item. The missing item takes over its place, and **gets the keywords given to the new item**, and its label if it has none itself. If it also remembers an earlier photo, `is_label_for_replacement` is set. Then the new item is removed.
- **A swap:** the new item has the file and the name of an earlier photo that another item remembers, and no missing item has that file. That item, present or missing, follows its photo. It has all keywords the photo had, plus those given to the new item. The new item takes over the replacement, also if that is missing, with only the keywords given to that one. Inherited keywords don't go along. The label stays with the photo it belongs to, which `is_label_for_replacement` tells.

Keywords can be combined because both sets were given to this photo, and one can't contradict the other. Files that only have the same content, such as copies or several candidates, are never matched.

**Some matches are not made.** Both items then keep everything they have:

- One item would need two labels. That is the case if both have different ones for the photo, or if the missing item's label belongs to an earlier photo and the new item has one as well.
- The new item itself remembers an earlier photo. This is rare: it must have been given something and replaced before it was compared.

The catalog checks both before it changes anything, in the transaction that would make the match. It isn't an error, so the rescan goes on with the next photo. The new item becomes an ordinary one and isn't compared again. Only when something is still unknown, such as the file in the old place, does it wait for the next rescan, as in 0017. That costs one lookup per rescan.

**So nothing given to a new item is lost,** even if a match removes it: its keywords and label have moved to the item that stays. If they hadn't, `RESTRICT` would refuse to remove it.

#### All cases

| What happened | Afterwards |
|---|---|
| **Moved or renamed**, also with its folder | The missing item takes over the new place with its keywords, and gets those of the new item it replaces |
| **Copied** | The original keeps them. The copy is a photo of its own, without keywords |
| **Replaced under the same name** | The item stays there, remembers the earlier photo and shows its keywords as inherited |
| … and the earlier photo is found under that name | They swap. Each has its own keywords |
| … and it is back in its place (same size and time) | The item has all keywords that photo had. Those given to the replacement go to a missing item |
| … and it is replaced again, or the old photo had no fingerprint | The old item is missing with its keywords. The new photo has none |
| **Edited in place**: same capture date, or one has none | The item keeps them, and what it remembers |
| **Missing**, or its folder is missing or was removed | The item keeps them, and what it remembers. Nothing is deleted |
| **Back again**, same size and time | The same item, with the same keywords |
| **New and not compared yet** (provisional) | Can get keywords like any item. If it goes missing with keywords, it is a candidate, like one with a label |
| **Labels that don't allow a match**, several candidates, or a file without fingerprint | Nothing is matched. The missing item keeps its keywords |

**The guard is the one for labels.** A change names each photo with its ID, folder, name, size and modification time as the window showed them. The catalog compares all of them (`isStillInPlace`) and writes in the same transaction. If one has changed, nothing is written, and the window reloads. For selected photos that the window hasn't loaded, as after ⌘A, these details are read when they are selected and kept until the change. They must not be read again right before it, or the comparison would prove nothing. As with labels, the catalog decides about keywords itself, in the transaction that changes a file or makes a match.

#### What changes in 0017 for color labels

These rules hold for labels alone. They need no migration, so they can be built before keywords. The first three belong together; the others stand alone.

| # | Change | Done when |
|---|---|---|
| 1 | **A missing item keeps its file's details and what it remembers.** Until now it turned back into the earlier photo, so a photo whose date was corrected lost its label when it was moved later | A labeled photo's date is corrected, a rescan runs, and the photo is moved and renamed. After the next rescan it has its label |
| 2 | **A missing item is found by its own file under any name, and by the earlier photo only under the item's name.** Then it swaps like a present one | exiftool leaves `IMG_0001.JPG_original`, and both files are moved. The label is on the corrected photo, not on the backup |
| 3 | **A file with the size and time of the remembered photo, in the item's place, is that photo,** also if the item is missing. No fingerprint is needed | A labeled photo is replaced, the replacement is deleted, and the photo is put back. An index job is enough to show the same item with its label |
| 4 | **Only the first replacement shows the label.** At the next one the item goes missing and stands for the earlier photo, and the new file gets a new item. If the item already remembers a photo, a file that can't be read counts as the next one | A labeled photo is replaced twice. The third photo has no label, and the first gets it back wherever it is found |
| 5 | **A labeled photo without fingerprint that is replaced goes missing with its label.** Until now the label stayed on the new photo for good | Such a photo is replaced by one with another date. The new one has no label, and the missing item has it |
| 6 | **A match is refused if one item would need two labels, or if the new item remembers a photo** | Both items keep their labels, the rescan finishes, and the next one doesn't compare the new item again |
| 7 | **A scheduled rescan fingerprints labeled photos first,** before the 50,000 of a pass are used up. With keywords, those with keywords too. Finding them took 0.14 s | With a limit of one, the labeled one of two photos gets its fingerprint |

Existing tests that expect the old rules change with them, above all those that find an earlier photo under another name after its replacement went missing. Such a label now waits on the missing item. Until keywords come, changing a label still makes the item forget the earlier photo.

**Tested with a model** that uses the real schema: 3,000 random libraries with 60 steps each, with moves, copies, edits, corrected dates, refills, files that can't be read or come back, deleted keywords, undo, and two full rescans at the end. It followed 1,589 moves and 421 swaps, and ended what an item remembered at 695 later replacements. No keyword or label was lost, and none was on a photo it wasn't given to, except inherited ones on the first replacement. With labels alone, under today's rule for changing them, 3,000 libraries passed too. Where one file had no capture date (840 times), the model accepted what 0017 accepts.

The sequences the review found failed with the first version of these rules and pass now. Of 17 rules taken out by hand, one at a time, 12 made the random libraries fail. The other 5 only failed a sequence written for them, because they are rare or only cost a match: a missing item keeps what it remembers, two labels, the name of the earlier photo, the wait for the file in the old place, and a file that can't be read as a second replacement. The model doesn't replace the tests in section 7, because it isn't the real indexer.

### 3. Ratings

Not in this migration. A rating is one column of `media_items`, which a later migration adds within seconds. Preparing it would mean deciding now about its index and its default, for something that comes after the MVP. [#252](https://github.com/chidori-photo/chidori/issues/252) follows section 2 like a label does, with a column of its own like `is_label_for_replacement`.

### 4. Undo

The history stays in memory and ends when chidori quits, so it needs no table. One step holds:

- **For keywords on photos:** each photo's ID, size and modification time, and for each changed keyword what was there before: absent, inherited or given. Photos on which the change did nothing aren't in it, so undoing "add Rome" doesn't take Rome from those that had it before.
- **For labels:** the label before, and whose it was.
- **For a rename:** the old name. If another keyword has that name by now, the rename stays, and chidori says so.
- **For a new keyword:** the keyword itself. Undo removes it unless something still uses it.
- **For a deleted keyword:** its rows of all three tables, nested keywords included, each with the size and time of the photo it belonged to. The most used one took 0.3 s to read and needs about 12 MB.

**If a photo has changed since,** undo leaves it out, restores the others in one transaction and says how many it left out. It compares ID, size and time, but not the place: an item only changes its place together with its photo, so a moved photo still gets its keywords back. After a swap, size and time differ, and nothing is written. A new item that a match removed is left out too. An inherited keyword only comes back as inherited, and only if the item still remembers an earlier photo that has it.

**A deleted keyword comes back with its old ID.** SQLite never gives an ID out again (`AUTOINCREMENT`), so it is free, and earlier steps that name it still work.

- **If its name is taken by now** under the same parent, its links go to the keyword that has the name. The same goes for each keyword nested in it. A photo that already has that keyword just keeps it. From then on, the history uses that keyword instead of the old one.
- **Each photo gets it back,** also one that an item only remembers by now. It is then in `replaced_keywords` again and shown as inherited. The item can't have forgotten the photo because of the deletion (section 2).

**Redo** follows the same rules. Every undo records what it changed as a step of its own, so redo takes back exactly that, also if links went to another keyword.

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
- **Deleting a keyword** also deletes those nested in it, and says first how many keywords and photos that affects, missing photos included. The photos then no longer have its parents either, because those were only implied. The rows of `replaced_keywords` go too, but no item forgets its earlier photo.

### 7. The randomized label test

`RandomLabelSafetyTests` stays one test, with labels and keywords in the same library, because they share the remembered photo.

- **The user** also adds and removes one of three keywords, on one to three photos the window shows, and undoes earlier steps. A refused change must leave all three tables as they were.
- **A wish** is a photo with a keyword. Adding one makes it, removing it from that photo or undoing it ends it, and removing an inherited keyword from the replacement doesn't.
- **After every step:** each wish is held by an item that stands for this photo or remembers it. Each shown keyword that isn't marked as inherited was given to the photo there.
- **An inherited keyword is only right** if the remembered photo had it, the photo there is the first that replaced it, and the user hasn't removed it from there since. The test keeps its own list of which photos were in that place, and doesn't ask the catalog. Accepting every inherited keyword would hide the worst mistake the review found: a refilled inbox that passes old keywords on to every new photo.
- No item without a remembered photo has rows in `replaced_keywords`.
- **The exceptions for labels get fewer.** `staysUnderItsName` only holds for the first replacement, and `mayKeepForGood` only if one of the two files has no capture date. `mayFollowACopy` stays.
- **A label may now move along with a replacement,** as long as the item remembers the earlier photo. The test that a replacement never brings its item back (`replacementThatComesBackDoesNotGetTheLabel`) changes accordingly.
- It counts combined keywords, second replacements, refused matches and undone steps, and fails if there were hardly any.

Next to it, plain tests for what random steps rarely reach. Removing any rule of section 2 by hand must make the random test or one of these fail:

- each row of the table in section 2;
- both sequences of the review: the user removes an inherited keyword and two more photos follow; the user adds an inherited keyword, another photo follows, and then all are moved;
- a photo whose date was corrected and that is then moved, with the backup exiftool leaves;
- a new item with a keyword and a label that a match removes, and one whose label doesn't allow the match: the rescan finishes, and the next one doesn't compare it again;
- an unreadable file after an earlier replacement, where the user had removed an inherited keyword;
- undoing a deletion after its name was taken, and after the photo was replaced;
- `RESTRICT` stops a match that forgot the keywords.

### 8. The migration

`v5_keywords`. Version 0.0.6 contains catalog 4, so it is a new one. It adds three tables, a column and a trigger against cycles, and changes no row. Existing items that remember a photo have a label, which belongs to that photo, so 0 is right for all of them.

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
    is_inherited INTEGER NOT NULL DEFAULT 0 CHECK (is_inherited IN (0, 1)),
    PRIMARY KEY (item_id, keyword_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX idx_media_item_keywords_keyword
    ON media_item_keywords (keyword_id, item_id);

CREATE TABLE replaced_keywords (
    item_id INTEGER NOT NULL REFERENCES media_items(id) ON DELETE RESTRICT,
    keyword_id INTEGER NOT NULL REFERENCES keywords(id) ON DELETE RESTRICT,
    PRIMARY KEY (item_id, keyword_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX idx_replaced_keywords_keyword
    ON replaced_keywords (keyword_id);

ALTER TABLE media_items ADD COLUMN is_label_for_replacement INTEGER NOT NULL DEFAULT 0 CHECK (
    is_label_for_replacement = 0
    OR (is_label_for_replacement = 1 AND color_label IS NOT NULL AND replaced_size IS NOT NULL)
);
```

As decision 0018 asks, it comes with the recorded catalog `catalog-v5.sql` and a test that upgrades a catalog 4 with labels, a remembered photo, missing items and an unfinished job. The migration and the rules of section 2 go into the same release, before the first keyword can be added. Code that sets a label or makes a match today clears what an item remembers without the new column; SQLite then refuses the write, so it has to change too. `canSwapPlaces` no longer needs a label, and `labelAfterSwap` depends on the new column.

**Tried** on the recorded catalog 4, filled with labels, a remembered photo, a missing folder and item, and an unfinished job: every row stayed the same, and `integrity_check` and `foreign_key_check` found nothing. SQLite refused cycles, equal names under one parent, and deleting anything still linked.

- **Backups** need no change. They copy the whole catalog, so keywords are in them, on the NAS and in iCloud Drive. 5,000,000 links add 130 MB. Checking the 1.2 GB copy took 2.7 s. After quitting, a deleted keyword is only in a backup, for as long as the five newest reach back.
- **The shuffle** needs no change. Its index stays, and keywords aren't a grouping criterion yet; [decision 0019](0019-shuffle-strategies.md) already says how overlapping groups would work. A filter hides photos in the finished order, so clearing it brings the same order back.
- **Invariants:** D10 has no closure table and a trigger against cycles, D11 no links to folders, and D17 covers keywords.

## What this gives up

- **A keyword is only safe from moves once its photo has a fingerprint,** as with labels. If the photo is moved or replaced before that, its keywords stay with a missing item until v0.3 can relink it.
- **The first replacement shows the earlier photo's keywords** until a rescan finds that photo, and for good if it never does and no other photo follows. Searches find it too.
- **A photo whose date was corrected loses its keywords** if it had no fingerprint yet, or if its date is corrected a second time. They are on a missing item.
- **A photo without a capture date can't be told from an edit.** If another file takes its place, or it takes the place of another photo, the keywords stay there for good, as labels do. The same goes for a file that can't be read and is replaced before it ever could be.
- **A photo that was moved and also edited** before a rescan, or that took the place of another cataloged photo, isn't recognized. Neither is an earlier photo that turns up under another name while its replacement is in the catalog. The keywords stay where they are.
- **A photo that was replaced and got keywords, then had its date corrected,** has none afterwards. Its own are on the missing item for the version before.

## Alternatives not chosen

- **A closure table,** as planned until now. See section 1.
- **Storing the parents with each photo.** More rows, and every move of a keyword would have to repair them.
- **Forgetting the earlier photo when its item gets a keyword,** as with labels. The model lost keywords this way and left others on the wrong photos.
- **Hiding the earlier photo's keywords as soon as a file is replaced.** It would be the simplest and safest: the old item goes missing with its keywords, and nothing is ever inherited or remembered. But correcting the clock of a whole trip would make them all disappear until v0.3 can relink missing items.
- **Remembering the first photo through every replacement,** as 0017 does for labels. The old keywords would appear on every later photo, or be hidden where nobody can find them.
- **Moving keywords to the new item when the labels don't allow a match.** They stay on the missing item instead, which needs no rule.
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
