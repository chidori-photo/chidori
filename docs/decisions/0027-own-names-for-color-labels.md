# 0027: Own names for the color labels

- **Status:** Accepted — 2026-12-26.
- **Date:** 2026-12-26
- **Decides:** where the user's names for the color labels are stored, which names are allowed, and what is said where ([#471](https://github.com/chidori-photo/chidori/issues/471), domain invariant D8). It adds to [decision 0004](0004-labels-ratings-keywords.md).

## Context

The maintainer uses the labels for things such as "To print". A name of one's own must not turn a label into a mere color for someone who can't tell the colors apart, and most places were made for a word as short as "Purple".

## Decision

### 1. The names are in the catalog

```sql
CREATE TABLE label_names (label …, name …, canonical_name … UNIQUE …)
```

- **They are the user's work,** so they are in the catalog and its backups, not in the app's settings.
- **A label without a row is called by its color.** The labels themselves stay `red` to `purple` everywhere else, also in the rules of smart collections, so a new name changes no photo and no rule.
- **A name that chidori would never write,** after a change by hand, counts as none. It hides no other, and it is removed once it is in the way of a name that is saved. Otherwise it could keep a name from the other labels that nobody sees anywhere. Until then it stays, because a newer version may have written it.

### 2. No two labels are called the same

- **The names are all that tells labels apart without color.** They are compared like the names of keywords ([decision 0007](0007-path-and-keyword-normalization.md)): case doesn't matter, and accents do.
- **Letters that only look different are the same,** such as full-width and mathematical ones: "𝐑𝐞𝐝" is "Red". Names are compared in NFKC and without invisible characters for that, and keep the spelling that was typed. So "10²" is "102" too.
- **Letters of other alphabets that look alike are allowed,** such as a Cyrillic "о" in "Dоne". Nobody types those by mistake, and there is no simple rule for them.
- **The word for another label's color is refused too,** also while that one has a name of its own. It could lose that later.
- **A label's own color is no name of its own.**
- **"No label" is refused,** because the choice without a label is called that in menus and the filter.
- **Any other short text is fine,** up to 50 characters. The limit only keeps a pasted page out of the menus. Characters are counted as SQLite counts them, so some emoji are several.

### 3. What is said where

`ColorLabelText` in the app is the only place that decides that, and nothing can use it without the names.

| Where | Without a name | With one |
|---|---|---|
| Beside a dot, where there is little room: below photos, in the toolbar and the filter bar | Blue | To print |
| Menus, tooltips and VoiceOver | Blue label | To print (blue label) |
| In the folder tree | the dot alone, and the tooltip | the same |
| In a sentence or a title, such as Undo | Set Blue Label | Set Label “To print” |

- **The color stays there as a word** where there is room, because the keys and the settings are about colors, and because VoiceOver has no dot.
- **The letters in a narrow filter bar are always those of the colors.** Names can begin with the same letter, or with none.
- **The folder tree shows only the dot** since 2026-12-28. The maintainer decided that ([#1037](https://github.com/chidori-photo/chidori/issues/1037)), because in a narrow sidebar the names of folders need the room. It is the only place without the name.
- **A name never needs more room than there is.** Cells and bars keep their sizes and cut it off, and the tooltip has all of it.
- **Before a state such as Missing, the name is shortened and not the state.** Below small photos in the grid, that goes for the word for the color too ([#799](https://github.com/chidori-photo/chidori/issues/799)), and the tooltip has it then. In the filmstrip, where even the word for the label's color leaves too little room at its smallest size, a name gets no more room than that word. Its first letter always stays, even if "Missing" is cut off a little more then, because a label is never shown as color alone (PRODUCT.md).

### 4. Typing a name

A name is saved with Return, or when the user leaves the field or the window, closes the settings or quits. Not with each letter: on the way to "Redo", the label would be called "Red". A refused name stays in the field with the reason.

## Alternatives not chosen

- **Allowing equal names.** Two labels would then differ by color alone.
- **Only the user's name everywhere.** VoiceOver couldn't say which color a label has.
