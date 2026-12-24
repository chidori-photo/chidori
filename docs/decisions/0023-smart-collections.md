# 0023: Smart collections

- **Status:** Accepted for the catalog — 2026-12-24. Nothing in the app uses it yet, and what the maintainer has to decide is [at the end](#open-for-the-maintainer).
- **Date:** 2026-12-24
- **Decides:** which rules a smart collection can have, how they are stored, and what keeps collections that use each other sound ([#300](https://github.com/chidori-photo/chidori/issues/300); domain invariant D15).

## Context

A smart collection is a saved set of rules, such as "Italy, but not in Already printed". The maintainer built smart albums for LightCraft. Its lessons carry over, but not its code: it tests each photo in memory, and chidori asks SQLite.

## Decision

### 1. Rules

A rule tree (`RuleTree`) has groups and rules about an item:

| Rule | Finds |
|---|---|
| All of, any of, not | What the rules inside it say |
| Color label | Items with this label, or without any |
| Keyword | Items with it, with or without those nested in it |
| No keyword | Items without any keyword |
| Capture date | Items taken from one moment until right before another. Either can be missing |
| Kind | Photos, videos or other files |
| Folder | Items directly in it, with or without those in subfolders |
| Smart collection | Items in that one. With "not" around it, items that aren't |

- **A rule is true or false, never unknown.** A photo without a capture date isn't in 2024, so it is in "not in 2024". In SQL, comparing with a missing value is neither, and would lose the photo from both.
- **A group needs a rule.** "All of nothing" would find the whole library, and "any of nothing" no photo.
- **At most 10 levels and 200 rules.** That is more than anyone builds by hand. SQLite limits how deep a query can be, and a damaged catalog mustn't use up the memory. For the same reason, chidori doesn't read rules whose text has more than 200,000 bytes.
- **A date range has no last moment, but a first one after it.** So a range of days can't leave out the last second.

### 2. Storage

| Table | Holds |
|---|---|
| `smart_collections` | Each collection with its name and its rules as JSON |
| `smart_collection_uses` | Which collection names which other one in its rules |

- **JSON, not a table of rules.** Rules are always read and saved as a whole, and SQLite never searches them. A new kind of rule, such as one for ratings, needs no migration.
- **Every rule has its own key,** such as `{"keyword":12,"nested":true}` or `{"label":null}`. `StoredRule` has all of them, and a test has the text of each. Catalogs keep these texts, so a key never changes its meaning.
- **What a version doesn't know, it refuses.** Without a migration, an older version opens a catalog with newer rules. Leaving a rule out would show other photos than the user asked for. So that collection gives an error with its name. It stays in the list and can be renamed, deleted or given new rules, and all others work. It still protects the ones it uses, because the triggers find the key `collection` anywhere in the rules.
- **A name that can't be read hides nothing either.** If a name isn't stored as chidori writes it, for example after a change by hand or with bytes that aren't valid UTF-8, that collection is in the list without a name and can't be opened. A new name repairs it.
- **Triggers write the second table** from the rules, and nothing else does. SQLite refuses to add a row that the rules don't name, and to delete one that they still name. So its foreign keys and its check for loops always see what the rules say, also after a change by hand. If the two differ anyway, reading the collection is an error.
- **This needs foreign keys to be on,** and SQLite has them off unless a program asks for them. chidori always does. Whoever changes the catalog by hand needs `PRAGMA foreign_keys = ON` first, as with the rest of the catalog. Without it, SQLite deletes a collection that others use and saves rules that name none.
- **IDs are never used again** (`AUTOINCREMENT`), so a rule can't come to mean something else.

### 3. Loops

A collection that uses itself, directly or through others, has no meaning.

- **The transaction that saves the rules looks for a loop** (`CollectionUses` in the domain). The error names the collections on a shortest way, each using the next.
- **A trigger refuses it too,** as for keywords. It stops whatever gets around the first check.
- **Two ways to the same collection are no loop,** and neither is a tree that names one twice.

### 4. Deleting what a rule names

| Deleted | What happens | Why |
|---|---|---|
| A smart collection | Refused while others use it. The error names them | "Not in" a deleted collection would find everything. The user can change those few rules first |
| A keyword | Allowed as before. The rules keep its ID, and the collection has to say that the keyword is gone instead of showing photos | Refusing would get in the way of tidying up keywords. Undo brings a keyword back with its old ID, and the collection then works again by itself. Taking the rule out would change what the user asked for, for good |
| A folder | The same as for a keyword | chidori never deletes a folder today: one that is gone from the NAS is only missing, and still finds its photos |

New rules can only name what exists.

There is no table of the keywords and folders that rules name. SQLite doesn't have to refuse anything there, and a window that warns before deleting a keyword can look through the rules of all collections.

### 5. Undo

Not part of this. It fits the history in memory ([decision 0021](0021-keywords-in-the-catalog.md#4-undo)) without a change to the catalog:

- **For a new collection:** the collection. Undo deletes it, unless another one uses it by now.
- **For a new name or new rules:** those from before. Undo leaves them if they would make a loop by now or name a collection that is gone.
- **For a deleted collection:** its ID, name and rules. It comes back with its ID.
- **For a new keyword:** undoing it deletes the keyword if no photo has it. A rule can name it by then, and redo brings it back with its ID, as in section 4.

## Rejected

- **A table with one row for each rule.** Every read would have to put the tree together again, and SQLite would have to be told about each new kind of rule.
- **Dropping rules about a deleted keyword.** "Rome and red" would become "red".
- **Making the triggers the only check.** SQLite's error can't name the collections.

## Open for the maintainer

Nothing of this is built, and all of it can be added without losing anything:

- **Can two collections have the same name?** Today they can. Suggestion: no, compared like the names of keywords. That needs a column with the name for comparing and an index, best before the editor, because later there could already be equal names.
- **Do collections go into folders of their own,** as in Lightroom? Suggestion: not at first. It would be a parent column like that of keywords, and names would then only differ within a folder.
- **Should deleting a keyword say which collections name it?** Suggestion: yes, in the question that is asked already.
