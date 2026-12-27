# 0025: Ratings and rejected photos

- **Status:** Accepted — 2026-12-25. Built in the catalog, with keys, in the menus, in the grid and in Loupe view ([#541](https://github.com/chidori-photo/chidori/issues/541)), and in the filter.
- **Date:** 2026-12-25
- **Decides:** how ratings and rejected photos are stored and what protects them ([#540](https://github.com/chidori-photo/chidori/issues/540), domain invariant D9). It replaces what [decision 0004](0004-labels-ratings-keywords.md) said about ratings.

## Context

- The user wants to mark photos that are to be deleted later. An earlier decision was to have no reject flag (2026-12-22), and another to use a color label for it (2026-12-24).
- `Rating` was in the domain, from 0 to 5, but the catalog had no column for it.
- A rating is given by hand and is only in the catalog, like labels and keywords.

## Decision

### 1. Rejected is a rating

A photo is unrated, is rejected, or has one to five stars. The maintainer knows this from Photo Supreme, where a rejected photo has the rating -1.

- **Rejected means "to be deleted later".** chidori deletes nothing. There are no other flags.
- **It replaces the stars,** and undo brings them back.
- **In the domain it is a case of its own and not a number** (`Rating`). So nothing can include it by mistake, such as a rule "at most 2 stars". Only `Rating.Stars` can be compared.

### 2. Who has a rating

- **Photos and videos.** Folders have none.
- **Nobody can rate or reject an unsupported file,** as with keywords ([decision 0021](0021-keywords-in-the-catalog.md)): `setMediaItemRatings` leaves it out and says how many it left out. A photo that can't be decoded for a while keeps its rating, and the user can still remove it.
- **A selection of only such files isn't an error,** unlike for keywords. There, a refusal keeps keywords from being moved or created for nothing. A rating has nothing like that.

### 3. One column

```sql
ALTER TABLE media_items ADD COLUMN rating INTEGER NOT NULL DEFAULT 0
    CHECK (rating BETWEEN -1 AND 5);
```

- **-1 is rejected, 0 is unrated.** These numbers never change their meaning. Only `CatalogDatabase+Ratings.swift` turns them into a `Rating` and back.
- **Never `NULL`,** because the rule for annotated items could then become `NULL`, which is neither true nor false.
- **No index of its own.** `idx_media_items_shuffle` is made again with the rating, because the search for annotated items reads all it needs from there (section 4). [ratings.md](../benchmarks/ratings.md) has the numbers, and how long the upgrade takes.

### 4. A rated photo is annotated

Everything that protects labels and keywords protects ratings too ([decision 0017, section 8](0017-folder-states-and-missing-files.md#8-an-item-stands-for-one-photo)), and rejected counts like stars:

- `MediaItem.isAnnotated`, and `CatalogDatabase.isAnnotatedSQL` with the same rule in SQL. So the item stands for one photo for good, its fingerprint is read soon, and it is never deleted for another photo.
- **A match keeps the rating of either item.** Two different ratings are never merged, as with labels, and rejected and stars are different: both items then stay.
- **The first rating of a twin** is for the photo that is really there (`DueReads`).
- **Undo and redo** follow `UndoRule`, and `MatchHistory` remembers which ratings a match brought.

`RandomLabelSafetyTests` gives ratings at random too, and checks that none is lost, merged with another one or on another photo.

### 5. Giving ratings in the window

- **A rating goes only to photos that are still as the user saw or selected them,** by the same rule as a label or keyword ([decision 0021, section 2](0021-keywords-in-the-catalog.md)), also in smart collections. One that has another file or place by then refuses the rating for all. The window then shows the photos as they are now.
- **From 100 photos on, or with some that nobody scrolled to, chidori asks first,** as for labels and keywords: after ⌘A, one key would otherwise reject a whole folder without a word.
- **What is changed can be undone in one step,** also if a rating replaced different ones.
- **A photo that no longer fits an open smart collection or the filter stays,** as after a label ([decision 0023](0023-smart-collections.md)).

### 6. The filter and smart collections

The rule "is rejected" is stored as `{"rejected":true}`. "Is not rejected" is "not" around it, and finds photos with stars and unrated ones. So many stars or more is `{"minStars":3}`, and rejected photos never have any.

The filter has one choice at a time: so many stars or more, no rating, rejected, or not rejected (`RatingFilter`). Each excludes or includes others, so choosing several would only say the same in another way. "Exactly three stars" isn't there, because nobody has asked for it. `RatingFilter.rule` says it as a rule for a filter that is saved as a smart collection, and `aFilterFindsPhotosByRating` checks that both find the same photos. "No rating" also finds files that can't have one, as "no label" does.

## Alternatives not chosen

- **A flag of its own for rejected photos.** A photo could then be rejected and have five stars, and every view would have to say which of the two counts.
- **A color label for them.** It would take one of the five labels away, and a photo has only one.
