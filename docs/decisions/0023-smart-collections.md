# 0023: Smart collections

- **Status:** Accepted for the catalog — 2026-12-24. The window can save a filter as a smart collection, list all of them, [open, update](#8-an-open-collection), delete and [edit](#9-the-editor) one while it says how many photos fit, say [how many each has](#11-the-numbers-in-the-list), rename, duplicate and move them, make and delete [folders](#10-folders-in-the-window) for them, and [undo](#5-undo) all of that. What the maintainer has to decide is [at the end](#open-for-the-maintainer). Changed on the same day: collections go into [folders](#7-folders), and names are unique in each folder.
- **Date:** 2026-12-24
- **Decides:** which rules a smart collection can have, how they are stored, what keeps collections that use each other sound, and how folders hold them ([#300](https://github.com/chidori-photo/chidori/issues/300), [#468](https://github.com/chidori-photo/chidori/issues/468) for the text in the path, and [#469](https://github.com/chidori-photo/chidori/issues/469) for folders; domain invariants D15 and D20).

## Context

A smart collection is a saved set of rules, such as "Italy, but not in Already printed". The maintainer built smart albums for LightCraft. Its lessons carry over, but not its code: it tests each photo in memory, and chidori asks SQLite. [Section 6](#6-finding-the-items) and [the notes for the editor](#for-the-editor) say what comes from there.

## Decision

### 1. Rules

A rule tree (`RuleTree`) has groups and rules about an item:

| Rule | Finds |
|---|---|
| All of, any of, not | What the rules inside it say |
| Color label | Items with this label, or without any |
| Rejected | Items that are [rejected](0025-ratings-and-rejected-photos.md). With "not" around it, all others, with and without stars |
| Stars | Items with so many stars or more, never rejected or unrated ones. "No rating" is "not" around one star or more and rejected |
| Keyword | Items with it, with or without those nested in it |
| No keyword | Items without any keyword |
| Number of keywords | Items that were given exactly, fewer than, at most, at least or more than so many keywords, or from one number to another |
| Capture date | Items taken from one moment until right before another. Either can be missing |
| Kind | Photos, videos or other files |
| Folder | Items directly in it, with or without those in subfolders |
| Path contains | Items with [this text in their path](#text-in-the-path) |
| Smart collection | Items in that one. With "not" around it, items that aren't |

- **A rule is true or false, never unknown.** A photo without a capture date isn't in 2024, so it is in "not in 2024". In SQL, comparing with a missing value is neither, and would lose the photo from both.
- **A group needs a rule.** "All of nothing" would find the whole library, and "any of nothing" no photo.
- **At most 10 levels and 200 rules.** That is more than anyone builds by hand. SQLite limits how deep a query can be, and a damaged catalog mustn't use up the memory. For the same reason, chidori doesn't read rules whose text has more than 200,000 bytes.
- **A date range has no last moment, but a first one after it.** So a range of days can't leave out the last second.

#### Number of keywords

The maintainer decided on 2026-12-27 ([#968](https://github.com/chidori-photo/chidori/issues/968)) that a rule can ask for this.

- **What an item stores counts** (D11), and not what is implied: "Places > Rome" is one keyword. LightCraft counts the same way.
- **Whole numbers from 0 to 9,999,** which is more than any photo has. `NumberOfKeywords` can't hold another one. Of the two for "is between", the smaller one is always first.
- **Each comparison is stored as the user chose it,** although "less than 3" and "at most 2" find the same. "Is not" is "not" around "is", as for other rules.
- **"Is 0" finds the same as "no keyword",** also for files that can't get any. Both stay, because catalogs have the older one, and "has none" and "has any" need no number. In the editor they are in the second menu of Keyword.

#### Text in the path

The rule for a folder names one by its ID. "Path contains" finds everything in folders called Winter, wherever they are, and also after one of them moved on the NAS. The rule for one folder stays.

- **The path has the folders below the root folder and the filename, with a slash before each:** `/Winter/Day/a.jpg`. The root folder's own path doesn't count, because every item has it. Of two names in conflict, the one that chidori shows counts.
- **`/Winter/` is a whole folder name,** also of the first folder, and finds the items at any depth inside it. `Winter` also finds "Winterberg" and "winter.jpg", and `Winter/a` spans a folder and the start of a filename.
- **Paths are compared as everywhere in chidori** ([decision 0007](0007-path-and-keyword-normalization.md)): case and how accents are stored don't matter, as for the names of keywords. Unlike there, joiners and variation selectors count, because the catalog's form of a path has them.
- **Accents count:** "Cafe" doesn't find "Café". They are different names for keywords and folders too. The catalog has no form of a filename without accents, so ignoring them would need another column for every photo.
- **All characters are ordinary text,** also `%`, `_` and `*`, and also spaces at either end.
- **A text needs something visible besides slashes.** An empty one or a slash would find everything. Several slashes in a row become one, because no path has them.
- **At most 400 bytes,** so the rules of a collection always stay shorter than what chidori reads.
- **No invisible characters that only come along when pasting:** line breaks, tabs and other control characters, the separators of lines and paragraphs (U+2028, U+2029), and what the names of keywords leave out, such as zero-width spaces, byte order marks and marks for the writing direction. The rule would find nothing, and nobody would see why. It is the same check as for keywords (`KeywordName.isRemoved`), but the text is refused, not changed. Joiners, variation selectors and the letters in flags stay allowed, because filenames with emoji have them. A few filenames do have one of the refused characters. The text before or after it finds them.
- **`PathText` can't hold any other text,** so neither a window nor a damaged catalog can bring one in.

### 2. Storage

| Table | Holds |
|---|---|
| `smart_collections` | Each collection with its name, its folder and its rules as JSON |
| `smart_collection_uses` | Which collection names which other one in its rules |
| `collection_folders` | Each [collection folder](#7-folders) with its name and the one it is in |

- **JSON, not a table of rules.** Rules are always read and saved as a whole, and SQLite never searches them. A new kind of rule needs no migration. Those for the path, for stars and for the number of keywords needed none.
- **Every rule has its own key,** such as `{"keyword":12,"nested":true}` or `{"label":null}`. `StoredRule` has all of them, and a test has the text of each. Catalogs keep these texts, so a key never changes its meaning.
- **What a version doesn't know, it refuses.** Without a migration, an older version opens a catalog with newer rules. Leaving a rule out would show other photos than the user asked for. So that collection gives an error with its name. It stays in the list and can be renamed, deleted or given new rules, and all others work. It still protects the ones it uses, because the triggers find the key `collection` anywhere in the rules.
- **Older rules stay readable,** because a new kind of rule only adds a key, such as `pathContains`, and changes no other. Version 0.1.5 has the same tables but doesn't know this one, so there a collection with it gives that error.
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
| A folder | The same as for a keyword | chidori never deletes a folder today ([decision 0032](0032-deleting-photos-and-folders.md) will change that): one that is gone from the NAS is only missing, and still finds its photos |

New rules can only name what exists.

There is no table of the keywords and folders that rules name. SQLite doesn't have to refuse anything there, and a window that warns before deleting a keyword can look through the rules of all collections.

### 5. Undo

Built for smart collections and their folders ([#1209](https://github.com/nledford/chidori/issues/1209), decided by the maintainer on 2026-12-30): new, duplicated, renamed, moved, edited and deleted. The color labels of folders follow. They share the one history in memory with photos and keywords ([decision 0021](0021-keywords-in-the-catalog.md#4-undo)), so ⌘Z always takes back what was done last, and the catalog needs no migration. One step (`CollectionChange`) holds:

- **For something new:** all of it. Undo deletes it.
- **For another name, place or other rules:** the smart collection or the folder before and after. What the editor saves is one step.
- **For a deleted smart collection:** all of it. It comes back with its ID, so rules can name it again.
- **For a deleted folder:** the same for everything that was in it. Each folder comes back after the one it is in, and each smart collection after those that it uses.

**All of it is what the catalog stores, byte for byte,** and not what chidori reads in it. So a name or rules that this version can't read come back as they were, also after the editor replaced them. For that, a step holds rules of any length until chidori quits, also those that are too long to be read otherwise.

**Undo does all of a step or nothing.** `CollectionTree.checkUndo` decides that in the transaction that writes, with the rules that every change of the list follows. It refuses, and the message says why:

- if anything in the step isn't exactly as the step left it, such as other rules, or is gone. So undo never deletes or replaces what something else has changed since;
- if another smart collection uses one that would go, or there is something else in a folder that would go;
- if the old name is taken, or the old place is gone or inside the folder itself;
- if the rules from before would make a loop, or name a smart collection that is gone.

**A keyword or folder that is gone is no reason,** because saved rules may name one ([section 4](#4-deleting-what-a-rule-names)). After deleting Rome, then the smart collection that names it, and undoing both, the smart collection comes back first and finds its photos once Rome is back.

**As long as only chidori changes the catalog, none of these reasons comes up:** every change goes through the history, so what was there before always fits. A random test makes sure of that. They are for everything else, such as a change by hand. A refused step is used up, as everywhere in the history, so that those before it can still be undone.

**In the window,** undo and redo open the list and scroll to the row, but what is highlighted stays so, because the user didn't go there. There is always a message with the name, because the row can be out of view. If the open smart collection gets its old rules back, it shows what fits those, as after saving. If it goes, the folder from before opens. One that comes back isn't opened again.

### 6. Finding the items

**One query for the collection and all that it uses** (`SmartCollectionQuery`). SQLite goes through all items by ID and tests each one. What the user chose becomes arguments and is never put into the SQL.

- **The cheapest rules are tested first,** whatever order the user put them in: columns of the item, then folders, then filenames, then keywords. SQLite stops at the first rule that decides. The saved rules keep the user's order. This comes from LightCraft ([#2423](https://github.com/storytold/lightcraft/pull/2423)), which needed an exception for loops. Here there are none, and every rule is true or false, so the order can't change the result.
- **The keywords of an "any of" group are looked up together.** One search for each would take that many times as long, and people often choose many keywords.
- **A text in the path is looked for in the folders first,** once for each folder and not for each photo. Filenames are only searched in the other folders. If the text has something after its last slash, it can also begin in the folders and end in the filename: then the folder's path has to end with the first part, and the filename has to start with the rest.
- **The texts in the path of an "any of" group are looked for together.** They share one list of folders, so each photo's folder is looked up once for all of them. Those that can end in the filename share a second one, and most photos are in none of its folders. Only filenames are still searched for each text. With 200,000 synthetic photos, ten texts that no path has took 8.4 million steps of SQLite instead of 26.6, and ten that reach into the filename 4.1 instead of 33.0.
- **A collection that is used once is put in its place,** as if its rules were written there. So it takes part in the order too, and is skipped for items that a cheaper rule has already decided.
- **One that is used more often is worked out once for each item** and passed on as a column (LightCraft [#2422](https://github.com/storytold/lightcraft/pull/2422)). Putting it in each place would double the work with every level. If it uses another shared one, it needs a layer of its own in the query. Each layer passes on only the columns that are read after it.
- **Items are read by ID, not through an index.** The index for shuffling is smaller and has every column that the rules need, but it is in the order of the folders. In a first try with Python, looking up keywords in that order took several times as long.
- **Missing items are included,** as with the filter ([decision 0021](0021-keywords-in-the-catalog.md#9-filtering-the-open-view)).
- **A deleted keyword or folder is an error** that names the collection and what is gone, also if another collection uses it.
- **At most 100 collections and 1,000 rules in one query.** More is an error of its own. A loop, which only a damaged catalog can have, is one too.
- **At most 10 layers of shared collections,** with the same error as for too many. The time grows faster than their number: in a review with 200,000 narrow rows, 10 layers took up to 0.3 seconds and 100 up to 20. With 3,500,000 photos, 10 layers take 1.6 seconds, so more would miss the goal of 2. It is checked when the photos are searched for, not when rules are saved: new rules of one collection can add a layer to all that use it, so saving would have to look at each of those.
- **Canceling interrupts SQLite,** as with the filter.

**With 3,500,000 photos, every kind of rule took less than 1.7 seconds** ([smart-collections.md](../benchmarks/smart-collections.md)). The goal was 2, so there is no index for this. With the [shape of a real library](../benchmarks/smart-collections.md#with-the-shape-of-a-real-library), measured on 2026-12-29, 10 layers take 2.1 seconds and four rules for the number of keywords in one group 3.0. All others stay below 2.

**Tested** with random rules in 250 random catalogs: the real one must find what a simple evaluation finds that asks every rule about every item. Loops, deleted keywords and collections in use are among them.

**The numbers beside each collection** are in [section 11](#11-the-numbers-in-the-list).

### 7. Folders

At first, this decision suggested no folders, and names that are unique among all collections. The maintainer decided both differently on 2026-12-24, after comparing this with how they use smart collections in LightCraft ([#469](https://github.com/chidori-photo/chidori/issues/469)): folders come from the start, and a name only has to be unique in its folder.

- **A collection folder holds smart collections and other collection folders,** never photos. Everything can also be at the top level.
- **Rules never name one.** So moving a collection or a folder never changes what a collection finds.
- **Names are compared like those of keywords** ([decision 0021](0021-keywords-in-the-catalog.md#5-names)): "rome" and "Rome" are one name, "Café" and "Cafe" are two. They still may have every visible character, such as commas.
- **Collections and folders share the names in a folder,** because they are in one list there. The same goes for the top level. The error for a taken name has the collection or folder that has it. Another spelling of its own name is fine.
- **The form for comparing that the catalog stored decides which names are taken,** in the domain and in SQLite. chidori always writes it together with the name. If something else changes only the name, so that it can't be read (section 2), its collection or folder still takes the name it had. The error then has the ID of that one and no name. It can be moved to where that name is free, and a new name frees the old one.
- **A folder can't get into itself,** directly or through others.
- **Deleting a folder deletes everything in it,** folders and collections, but no photo.
    - **The user reads first how many of each that is,** the folder itself included, as for keywords. Which ones they are goes along with the deletion and is compared in its transaction. If anything else would go by then, also if the numbers are the same, nothing is deleted, and the error has what is in it now for asking again. IDs are never used again, so they are enough for that.
    - **It is refused while a collection outside uses one inside,** for the same reason as in [section 4](#4-deleting-what-a-rule-names). The error names those outside, as when deleting a single one. This is looked at first, because agreeing to something else wouldn't help.
    - **Collections inside can use each other,** across all folders in it. SQLite refuses to delete one while another still uses it, also within one statement. So they go one by one, each before those that it uses, and then the folders from the inside out.

`CollectionTree` in the domain has all of these rules, and the catalog asks it. Each change reads all names and places again in its own transaction. There are at most hundreds, so that costs nothing worth saving.

**SQLite checks again** what the domain has decided, in case of a mistake: a trigger refuses a folder inside itself, `RESTRICT` a folder that isn't empty, and equal names are refused by an index for each of the two tables and by triggers that compare one with the other. For this, each name is stored a second time in the form for comparing, which `CollectionTree` uses too. Whoever changes a name by hand has to change both.

**The migration** `v9_collection_folders` puts all collections at the top level. Until then, they could have equal names. The oldest keeps its name, and the others get the first number that is free, such as "rome 3" beside "Rome" and "Rome 2". No collection gets a name that another one had before. All rules stay, because they name collections by ID. SQLite can't compare names as chidori does, so this step is in Swift. A name that chidori can't read stays as it is. It gets no form for comparing, so it takes no name until the collection is renamed.

### 8. An open collection

The maintainer decided on 2026-12-25 ([#542](https://github.com/chidori-photo/chidori/issues/542)) that a photo that no longer fits stays until something is opened again or the user chooses Update. Another sort order or a shuffle reads the photos anew too, so it leaves then as well. Since 2026-12-27, a filtered folder does the same, with the same comparison and button ([decision 0021](0021-keywords-in-the-catalog.md#9-filtering-the-open-view), [#875](https://github.com/chidori-photo/chidori/issues/875)).

- **One thing is open at a time,** a folder or a collection (`PhotoSource`). Everything that asks "is this still the same view?" compares that and never an ID, because folder 5 and collection 5 can both exist. "Nothing is open" is a value of its own: without a folder, a library load would open the root folder.
- **Its photos are read when it opens, gets another sort order, is shuffled or is updated.** Labels, keywords, indexing and checks change what the photos look like, but neither which ones there are nor their order. So nothing moves, and a wrong label can be corrected on the photo in view.
- **Update is offered when it would change something.** After a change of labels, keywords or rules, and when indexing or a check found something, chidori asks the rules again in the background and compares the answer with the photos in view. That begins once the user has changed nothing for a second, and not before ten times as long has passed as the last comparison took, because one can take two seconds. Indexing doesn't start the second again, or it would never end. A comparison only counts: it neither moves a photo nor says which ones. “All photos fit” is said only if nothing has changed since they were read or compared; otherwise nobody knows yet, or it couldn't be found out. An update that fails changes nothing, so it starts no comparison.
- **After an update, the photos are where a refresh would leave them.** In random order, new ones follow at the end. If no selected photo is left, the next one in the order from before is selected, or else the last one before it, as with a filter. So Loupe view goes on.
- **They are found and sorted in one query.** The sorted order is the one of a folder with subfolders: equal names by folder, then by ID. A shuffle that balances folders begins at the root folder.
- **Random order has a seed of its own kind** (D12). The orders of folders stay as they were.
- **A photo belongs to it as long as the catalog has it.** In a folder, a photo that moved away is noticed by its place. Here that proves nothing, so a label for photos that nobody scrolled to is compared with what was read when they were selected, as for keywords ([decision 0021](0021-keywords-in-the-catalog.md)). Folders do the same, because with subfolders an item can take over another photo and stay in view.
- **What needs a folder is off:** the switch for subfolders, Index Folder and the other commands for folders, notices about a folder, and the check on opening, because a collection can span thousands of folders on the NAS. The filter is off until it can ask about a collection.
- **If it can't be opened, what was open stays.** A message names the collection and the reason.
- **The next launch opens the folder from before,** because the saved place has no collection yet. Deleting the open one opens that folder too.

Rejected: a collection as a filter on the root folder. It is less code, but would sort the whole library for ten photos, and each refresh would move them.

### 9. The editor

- **A sheet, because half-finished rules mustn't change what the grid shows.** Nothing is saved before Save, and the name, the [folder](#10-folders-in-the-window) and the rules are saved in one transaction, so neither changes without the other. If that is refused, the sheet stays and says why.
- **While they are edited, rules are a `RuleDraft`,** whose values can be missing. Only saving makes a `RuleTree` of it, which checks them. A group also says "none of" and "not all of": both are stored as "not" around a group. The outermost rule is always a group. A stored rule alone gets one, which finds the same.
- **A rating has the words and the order of the filter** ([decision 0025](0025-ratings-and-rejected-photos.md)): so many stars or more, no rating, rejected. The filter's "not rejected" is "is not" and "rejected" here. "No rating" is several rules in the catalog, but one in the editor, so none of one star or more and rejected in a group is shown as that too. With "is not" before stars, a line says that rejected and unrated photos are found as well.
- **A number of keywords is typed.** A new rule begins with "is 1", so that it can be saved and counted at once. A line below says what counts, with an example. "Is not" is only offered for "is", because each of the others has an opposite in the same menu.
- **What the editor can't change, it shows in words and saves as it was:** capture dates that aren't whole days, with their times.
- **Rules that this version can't read are replaced only after a question.** If the name can't be read, the rules may be good, so the editor doesn't open.
- **Cancel takes back a save that still waits** for earlier changes, because one of them can wait for the NAS. Once the rules are being written, nothing stops them. That takes a moment and closes the sheet.
- **It can begin with the rules for a folder, or with those of another smart collection** ([#1089](https://github.com/chidori-photo/chidori/issues/1089)), because most of the maintainer's have the same two: a text in the path, and another collection. Nothing is saved before Save, as for any other new one.
    - **For a folder, the rule is the text `/Winter/`** and not the folder itself, so it also finds what is in other folders with this name, and still does after the folder moved. The name goes in as it is. If a rule can't have it, the sheet says why, as for typed text.
    - **For the root folder, that text finds only subfolders with the same name yet,** because its name isn't part of the path ([section 1](#text-in-the-path)). [#1060](https://github.com/chidori-photo/chidori/issues/1060) changes that.
    - **If the rules of the other one can't be read, a message says why.** The question whether to replace them is only for editing that one.
- **Changes in the sheet are never lost without a question,** also when chidori quits. macOS refuses to quit an app with an open sheet, without saying why, unless the sheet allows it. This one does. Then macOS closes it before it asks chidori, so chidori keeps the sheet if something changed, and answers macOS only after the user has. The window itself can't be closed while a sheet is open.
- **Only collections that make no loop are offered** (`CollectionUses.loop`). Whether rules make one is still decided when they are saved. If another collection changed meanwhile and they do, the message names the way, and the rule is marked.
- **A folder is chosen among those that the sidebar has.** Expanding one there looks on the NAS, but not here: choosing has to be quick and work without the NAS. If some folders were never looked into, a line below the tree says so.
- **If chidori can't read which collections use which,** rules can still be edited. Only the edited collection itself isn't offered then, and the catalog looks for a loop when they are saved.
- **What a rule names stays in it, whatever happens to it.** A deleted folder or collection has to be replaced or the rule removed. A missing folder is only marked, because the rule still finds its photos: on the NAS it may only have another name now. While the sheet is open, chidori looks into the catalog again if a folder, collection or keyword that the rules name changes in the window, and not for every other folder that indexing finds. Only the newest look counts, so that an older one can't take back what a refused save has marked.
- **Folders and collections are shown with their paths,** because only those tell equal names apart. Both are written like any folder on the NAS, as `Trips/Italy`, and VoiceOver reads the same.
- **Saving other rules for the open collection updates it,** because the user asked for other photos. One that uses the edited collection is only compared.
- **The number of photos that fit is counted in the background** (`MatchCounter`), with the same query as for opening the collection, and for rules that aren't saved yet. So it is as large as the collection will be, also with missing photos and other files.
    - **It begins once the rules have been the same for half a second,** because it can take up to two seconds. A change interrupts SQLite, and the next search begins only once that one has ended. So there is never more than one, and opening a folder always finds a free connection to the catalog. Reading never holds up saving a label. The search has a low priority in Swift, but SQLite itself runs with the same one for all reads.
    - **The number from before stays with "Counting…",** as for a filter. While a value is missing, there is none, because it would be about rules that are gone.
    - **What can't be saved or opened isn't counted either.** If the edited collection used itself by now, its rules from before would count, so that is an error, as are a deleted keyword in a collection that the rules use and too many collections. The sheet says why. An unreadable catalog is no 0 either.
    - **Labels and keywords that are still being saved, and indexing, change the number too.** Then chidori counts again, with the pauses of a [comparison](#8-an-open-collection), because indexing goes on for hours. That neither interrupts a search nor makes one wait longer, and VoiceOver doesn't say the number then.
    - **Nothing is counted while the sheet is closed.** Closing it interrupts the search.
- **Rules and groups can be moved by dragging, with the keys and with VoiceOver,** as the maintainer built for LightCraft ([#2424](https://github.com/storytold/lightcraft/pull/2424), [#2828](https://github.com/storytold/lightcraft/pull/2828)). Rules are saved in the order shown, so a move is only a change of the draft, which Save saves with the others. There is no undo in the sheet: moving back or Cancel does that.
    - **`RuleDraft` moves them, not `RuleTree`,** as this decision suggested at first. A rule whose value is missing can be moved too, and only a draft can hold one. Like the rest of the draft it is a plain value, tested without a window.
    - **A group can't go into itself, nor to where there would be too many levels.** That is known before anything moves, so a drag shows no line there. A group that a move empties goes, as when its last rule is removed.
    - **The handle follows the mouse itself** instead of using macOS's drag and drop, because a rule never leaves the sheet. So there is no picture under the pointer: the row gets paler, and a line shows the place.
    - **While a save waits, nothing moves,** and a drag that has begun ends. It also ends when a group opens or closes or the rules change, because the place under the pointer is another one then.
    - **Moving a rule within its group counts no photos again,** because the order of rules changes nothing about what they find (`RuleTree.hasSameRules`).
    - **Changing only the letter case or Unicode form of a path text counts no photos again either,** because both spellings find the same items. The same rules compare equal by a deterministic key built from what they are, not from display spelling or hash values.

### 10. Folders in the window

- **Something new goes where the highlight is:** into that collection folder, or beside that smart collection, also when a filter is saved or it is for a folder. One like another smart collection goes beside that one. A right-click is about its row instead. The sheets say where, and the one for a new smart collection can change it.
- **Something new isn't highlighted itself,** as the maintainer decided on 2026-12-27 ([#864](https://github.com/chidori-photo/chidori/issues/864)). Until then it was, but not opened, so beside the open one two rows looked chosen. Its row comes into view, the highlight stays where the user put it, and so a second one goes to the same place as the first. What the user moved, renamed or edited is highlighted afterwards, as before.
- **A sheet asks for a name and stays until it is saved.** The window tells about most names that are taken while they are typed. If the catalog refuses one anyway, because of a change that the window didn't know, the text is still there with the reason below it. If its collection folder is gone, the new one goes to the top level when it is saved again. Only Save Filter as Smart Collection closes its sheet before that, and then a message says why nothing was saved.
- **Quitting closes such a sheet,** and the one for saving a filter. Unlike rules, a name alone is quickly typed again, so nobody is asked. One that is being saved keeps the sheet until that is done, and then chidori quits.
- **Quitting closes no question before something is deleted.** macOS could ask chidori to quit then too, but it closes the question first. In one of two trials it did that by choosing the first button, which deletes, and in the other as Cancel does. As long as nobody knows what decides that, `⌘Q` does nothing until the user has answered.
- **Renaming never opens or reads anything again:** the open collection is known by its ID, so its photos, their order and the selection stay, and only the title and the paths change.
- **Moving opens nothing again either.** The menus and a drag ask the window whether a place fits at all: not where it is already, and no folder in itself. Whether the name is free there is left to the catalog, whose refusal is a message, because a drag has no other way to say why.
- **The editor saves the name, the place and the rules in one transaction.** The name only has to be free in the new place: checked one after the other, a name that is free there could be refused because it is taken in the old folder. It only saves a place that the user chose there. Otherwise the collection stays where it is by then, because an earlier move can still be waiting when the sheet opens.
- **A drag stays in the list.** The pasteboard has nothing but a mark that one of its rows is dragged, so no other list and no other app takes it.
- **Only single collections are duplicated,** no folders, as the maintainer decided ([#542](https://github.com/chidori-photo/chidori/issues/542)). A copy has the rules as they are saved. If they name something that is gone, it is refused like any other new collection with such rules, and the message says why.
- **Before a folder is deleted, the question has the numbers of the window.** If the catalog has something else in it by then ([section 7](#7-folders)), the question comes again and says so. If something outside uses a collection inside, the message has the paths of those that do, because equal names can be in several folders.
- **No change of the list has the open collection compared again,** because rules never name a place or a name, and what others use can't be deleted. Only new rules can change which photos fit.
- **What the user closed stays closed** when the list comes back after it was hidden. SwiftUI makes a new view then, so the state of the list remembers what was open (`OutlineMemory`).
- **If the open collection is deleted with a folder,** the folder on the NAS from before opens, as when it is deleted alone.

### 11. The numbers in the list

Each smart collection says how many photos and videos it has ([#658](https://github.com/chidori-photo/chidori/issues/658)), as folders and keywords do. All 98 of a made-up library take 28 seconds ([measurements](../benchmarks/smart-collections.md#the-numbers-in-the-sidebar)), so `CollectionCounts` counts as few as it can.

- **Missing photos and unsupported files don't count,** as in all numbers of the sidebar. The editor and an open collection do count them, because they show what is in it.
- **One after the other, never two at once,** so this takes one of the five connections that can read the catalog. The open one comes first, then the rows in view, then the others in the order of the list.
- **What the user waits for goes first:** opening something interrupts SQLite, and counting goes on afterwards, 5 seconds later at the most. The same goes for indexing, except for the photos in view, which takes 0.13 seconds. The interrupted one goes behind the others, so a slow one that never gets to its end holds up none. Nothing is counted while nobody can see the list.
- **A change of labels, ratings or keywords interrupts nothing.** Labeling is as fast during a count, and with a label every few seconds, no count would get to its end. One that was being counted during a change is counted again, because it may have read the catalog before. But each is counted only once before the next pause of 5 seconds. Otherwise, steady labeling could have the first ones counted again and again, and the others never.
- **A number says what it follows from:** all rules that were asked, those of used collections included, and the keywords that they name with all inside them (`CollectionCountBasis`). A change says which labels, ratings and keywords it was about (`ChangedAnnotations`). So a red label counts only collections that ask for red or for what the photo had before. A photo that gets four stars instead of two matters to "3 stars or more", but not to "2 stars or more". A keyword that was created, moved or deleted matters to all rules that name one. Undo and redo are changes like any other.
- **Indexing and checks can change everything,** so all are counted again. A check can find something many times in a few hours. So ten times as long has to pass since the last time as counting all takes, the same as for comparing an open collection. What the user changes doesn't wait for that.
- **The open one has the number of the photos in view,** because those stay when they no longer fit. Its rules count again once something else is open, if anything has changed by then.
- **The numbers are only in memory.** After a launch, all are counted again, those in view first. Saving them would need a table, and each change outside the window would have to mark them as old.

Rejected: asking only the photos that changed, as LightCraft does ([#1662](https://github.com/storytold/lightcraft/pull/1662)). It would need to know which photos each collection had before, and a second form of the query, because the one for keywords goes through all photos that have one.

## For the editor

- **"Is in a folder called Winter" is the path text `/Winter/`,** so an editor that offers it needs no new rule. Whether it does is open.

## Rejected

- **A table with one row for each rule.** Every read would have to put the tree together again, and SQLite would have to be told about each new kind of rule.
- **One list of items for each used collection,** as [#300](https://github.com/chidori-photo/chidori/issues/300) proposed. SQLite copies such a list's SQL for each use, and gave up with "too many CTEs" at 20 collections that each use the one before twice.
- **Storing which items are in a collection.** Every change to a photo, keyword or folder would have to update it.
- **Dropping rules about a deleted keyword.** "Rome and red" would become "red".
- **Making the triggers the only check.** SQLite's error can't name the collections.
- **One table for collections and folders,** so that one index covers all names. Half of its columns would be empty in each row, and the table of the collections, which others refer to, would have to be made again.
- **Refusing to delete a folder that isn't empty.** The user would have to delete everything in it one by one, in the right order.
- **Taking what is in a deleted folder out to the one around it.** Names could be taken there, and nobody asked for that.

## Open for the maintainer

This isn't built, and can be added without losing anything:

- **Should deleting a keyword say which collections name it?** Suggestion: yes, in the question that is asked already.
