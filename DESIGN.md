---
name: chidori
description: A macOS app for browsing, labeling and organizing a very large photo library in place on a NAS, with light, non-destructive editing.
---
<!-- SEED: established with the user before implementation; re-run /impeccable document once there's code to capture the actual tokens and components. -->

# Design System: chidori

## Overview
**Creative direction: the familiar Mac photo-library standard, played straight.**

chidori's visual world is the category standard chosen through the standing exit and committed at full craft, benchmarked against Lightroom Classic and Apple Photos. There is no invented world, no irony and no smuggled quirk: the Library workspace is a quiet, dense, keyboard-first macOS workspace that a Lightroom Classic user already knows how to read. Convention is the commitment, and the craft bar is the best of the category.

**Material character.** Neutral chrome in macOS's own Liquid Glass above matte content, 1px hairline seams between content areas, and native AppKit/SwiftUI controls. Chrome is restrained and quiet; photographs are the only abundant color, with one flat system blue reserved for selection and primary action and honest semantic colors used only where they carry meaning. Nothing is decorative: no texture, no gradients, no illustrated ornament. Glass is the material of the system's chrome, never an effect added for its own sake.

**Imagery stance.** Photographs are shown as plain rectangles on a neutral matte, never tinted, never covered with chrome, never cropped decoratively. The grid exists to show many photos at once and to get out of their way; subfolder tiles sit before media items, and every unindexed, stale or missing item is labeled in plain words and quiet state marks rather than pretending to be empty.

**Motion grammar.** Motion shows where something came from or what just changed, and nothing else. Selection, scrolling, labels, sorting and panels are instant. No ambient animation, no scroll effects, no bouncy easing.

**Key Characteristics:**
- Category-standard Lightroom Classic-style Library layout in a single macOS workspace
- Neutral glass chrome over matte content; photos, named label colors and semantic state carry all color
- Dense fixed-footprint thumbnail cells, ID-snapshot-backed and recycled for 3.5M items
- Native controls, system type, tabular numerals, hairline depth, small rectangular shapes
- Keyboard-first labeling with visible focus and honest NAS and coverage status

### Named Rules
**The Short Motion Rule.** Motion takes at most 200 ms and slows toward its end; only a fading highlight may take longer. Leaving is faster than arriving. It never delays input: the next key or click ends it.

**The Reduced Motion Rule.** With Reduce Motion, nothing slides, grows or turns. A short fade may take its place, and no information is lost. Two exceptions belong to macOS: the system's small spinner beside or in place of what is being loaded, saved or worked out turns all the same, and the rows of a panel's section or of a folder in the tree may slide when it is opened or closed.

## Colors
Neutral graphite chrome with a single system-blue live state; photographs, the five named label colors and semantic state colors are the only color. Exact values, ramps and appearances are **[to be resolved during implementation]**.

### Neutral
- **Graphite chrome** (light and dark appearance): workspace ground, panes, toolbars, dividers and text, distinguished by neutral tone steps and 1px hairlines. **[to be resolved during implementation]**
- **Neutral photo matte**: the surface behind thumbnails, kept neutral so photos and label colors read true. **[to be resolved during implementation]**

### Primary
- **System blue live state**: selection, focus, primary action and active progress only. **[to be resolved during implementation]**

### Semantic
- **Honest state colors**: indexing/queued, NAS offline or degraded, stale folder and missing file, used only where they carry meaning and always paired with text. **[to be resolved during implementation]**
- **Five named color labels**: Red, Yellow, Green, Blue and Purple, shared by folders and media items. Each always appears with its name and a distinct shape or position; the blue label stays clearly distinct from system-blue live state. **[to be resolved during implementation]**

### Named Rules
**The Photo-Only Color Rule.** Interface chrome stays neutral; only photographs, the five named label colors and semantic state colors are allowed to carry color.

**The Five Names Rule.** A color label is never shown as color alone: every mark carries its name and a distinct shape or position.

**The Single Live Blue Rule.** System blue belongs to selection and the primary action only. In the library window, that action is the one that starts or resumes indexing, while it is the suggested next step; Check for Changes, Pause and everything else are plain. With everything chosen indexed, no button is blue. It is never decorative and never confusable with the blue color label.

## Typography
**[Font family and scale: to be resolved during implementation.]** Directionally: native macOS system type (San Francisco or a successor system UI face) at compact interface sizes, with tabular numerals wherever numbers appear; no display face and no decorative lettering.

### Hierarchy
- **Folder / view title**: compact semibold system title at the top of the grid, one clear step above body. **[exact size and weight to be resolved during implementation]**
- **Panel headings and controls**: compact system labels and native control text, quiet and consistent. **[to be resolved during implementation]**
- **Body and metadata**: compact regular system text for filenames, dates, keywords and counts. **[to be resolved during implementation]**
- **Counts and index numbers**: tabular numerals for counts, dates, dimensions, ratings and frame numbers so columns align and live updates never jitter. **[to be resolved during implementation]**

### Named Rules
**The Tabular Count Rule.** Every count, date, dimension, rating value and frame number is set in tabular numerals; a live-updating number never changes width. The window's subtitle is the one exception: macOS draws it in its own font, whatever digits the app asks for. Nothing beside it moves, and the details have the same numbers in tabular numerals.

## Layout
One macOS window, one Library workspace. Structure follows Lightroom Classic's Library module, from top to bottom and left to right:

- **Window toolbar:** the open folder's name as title and one short line of status as subtitle: what goes on in the library, or else how much of the folder is indexed. macOS draws both and shortens them if they are too long; the tooltip then has the whole text. Both have the color of all text, unlike in other apps, where the subtitle is gray. On the right the suggested index action, a menu with the others, and the details: whole status, folder counts, paths, problems. Of all that shows indexing or checking for changes, only the symbol of the details, a list, moves: a spinner takes its place. With Reduce Motion, the list stays. Search joins it in v0.2.
- **Sidebar:** the folder tree in a system sidebar that can be hidden, 260 points wide until the user drags its edge, and at most 300, so that the grid's toolbar still fits between it and the right panel in the smallest window. Every name follows the same folder symbol, which never changes. A neutral mark at the end of the row, before the color label, shows what is left to do: an empty or half circle, arrows in a circle, a dashed circle for a folder that may have changed, or a triangle for one that is missing or couldn't be read. The triangle has the color of all text and the others are gray, and an indexed folder has no mark, so that a problem stands out among many finished folders. Only the folder being read and those above it have the arrows, which don't move; what waits for indexing keeps its mark, if it has one, and says so in words. The words are in the tooltip, in VoiceOver and, for the open folder, in the subtitle. A folder's color label is at the end of its row, as a dot in its color with its name. Folder counts arrive in v0.2.
- **Messages:** problems, errors, notices about the open folder and the progress of an order share one matte area between the window's toolbar and the photos. An order that takes a while says whether the photos are being shuffled or sorted. When a folder opens, the photos of the one from before stay until the new ones are there. After half a second, the progress takes their place instead of a line here. The controls in view that are about those photos are disabled from then on, not before, so they don't flicker when a folder is ready at once. Either way it fades in. Each has a line of its own with its buttons. Together they take at most 40 percent of the height and scroll beyond that. In a low window they take less, so that a full row of photos of the default size stays in view at every width. Without any, the area is gone. Selecting a photo never adds or removes one. After undo or redo there is one only if none of the changed photos is in view, or if some were left out; VoiceOver says what was undone each time. A change of keywords gets one only while the panel that shows them is hidden; it stays until the next change.
- **Filter bar:** hidden until the user shows it, one matte row of 32 points between the messages and the photos, the same in the grid and in Loupe view. From left to right: the color labels with "no label", the keywords, how many photos are left of all, and Clear Filter. In a wide window each label has its name, in a narrow one its first letter; chosen ones have a frame. The labels never move. View > Filter by Color Label has the same choices, with check marks, and leaves a hidden bar hidden. Keywords are chosen by typing in a popover, whose suggestions show the parents (`Italy > Rome`). Each chosen one is a button that removes it; where they have no room, their number opens the popover, which lists them. **An active filter is always visible:** with the bar hidden, a row of the same height says in words what is filtered, with the number of photos and Clear Filter in the same place. If folders of the view aren't completely indexed, a message says that photos may be missing. If no photo fits, the photos' place says so and has the same button.
- **Photos:** a dense uniform thumbnail grid with gaps of 12 points, later with subfolder tiles before media items, or one large photo in Loupe view. That lies between the toolbars, so nothing covers it at fit, and a line below it says why a photo can't be shown.
- **Grid toolbar:** one piece of glass over the lower edge of the grid with the switch Show Photos in Subfolders, sort order, the active photo's color label and thumbnail size. In random order, a menu with the shuffle in use and the button Reshuffle follow right after the sort order. They take their room from the empty middle. The sort menu there has only the four orders; the View menu has everything. The switch is at the left end, where nothing before it can change its place. While it is on, its symbol is filled and has a frame, as the chosen labels in the filter bar do; it is never blue, because it is neither a selection nor the suggested action. All of it stays in place without a selection. The label and the thumbnail size follow from the width of the grid alone, so no sort order moves them. With less room, in a narrower window or beside the right panel, the word Sort: goes first, because the symbol says it too, and then the name of the preset, which leaves its symbol. In the narrowest place, 419 points between the widest sidebar and the right panel in the smallest window, the color label is Red instead of Red label, while No label stays, and of a selection only the number is left. VoiceOver still says all of it. The tooltips say what went: Sort: with the order, Shuffle: with the preset, that the color is a label, and what the number counts. The frame that shows the keyboard focus has room around the symbol of Reshuffle, as around the titles of the menus. Names of presets that are too long end in an ellipsis. While the photos of one folder are read in a sort order, without those in subfolders, none of the controls for the order can be used. During a shuffle, or a sort with subfolders, all of them can, and the newest choice counts. With several photos selected, it says how many, and a label chosen there goes to all of them. When photos of subfolders are shown, it also says where the active one is. In Loupe view it names the photo shown, a label goes only to that one, and the zoom takes the place of the thumbnail size. For a video, that is the button that opens the external player.
- **Filmstrip:** along the bottom, matte, mirroring the grid's selection. At first its thumbnails are 72 points wide and high, about half as large as the grid's, and the strip has 32 points more than they do; a scroll bar that is always visible comes on top. The user changes that by dragging the strip's upper edge, or with View > Taller Filmstrip and Shorter Filmstrip in steps of 8 points; chidori remembers it. It has no names at any size. The one line below a photo has a small camera for a video, the color label as a dot with its name, and the state in a word, such as Missing. The user can hide it, which chidori remembers. In a low window it is shorter for the time being, so that a full row of photos of the default size stays in view, and it gives way when even its smallest thumbnails leave no room for that.
- **Right panel:** hidden until the user shows it, 240 points wide. Like the filmstrip, it appears at once. The smallest window has room for it, so showing or hiding it never changes the size or place of the window. It has sections as in Lightroom Classic, each with a header that collapses it. So far these are Keywording, Recent Keywords and the Keyword List. Opening or closing one leaves the photos where they are. chidori remembers which are open, and the keys work all the same. Keywording has the field for adding keywords above those of the selection; a parent is shown as part of the name (`Italy > Rome`). With several photos selected, one line above the keywords says how many photos they are of, and a row has a number only if not all of them have the keyword; VoiceOver says it for each. A keyword that only unsupported files beside them have says "Only on other files" on a line below it instead. If unsupported files are selected too, the numbers and marks count only the photos and videos, and that line says how many other files can't get any; a message above the photos says after each change how many were left out. Whatever a message or a question counts with unsupported files among it is called files. If nothing else is selected, whatever would add a keyword is off: the field, the plus buttons, the recent keywords, the one for `⇧K` and the marks without a check. The line "Files that chidori can't show can't get keywords." stands below the field and is their tooltip, and the message if a key is pressed. That is only what the window knows: a key asks the catalog, so a file that can be shown by now gets the keyword. What removes a keyword stays on. Suggestions, questions about names that exist in several places or somewhere else than typed, and what is wrong with a text appear below the field in the panel, not in a menu or a sheet, and the keyboard stays in the field. What is offered and asked lies on an area of its own, one neutral tone step apart from the panel, without a border or a shadow. Each answer to a question has a shape one step further, so that it looks like something to click; it and a suggestion change their tone under the pointer. Blue is only the row that `Return` acts on. Only the keywords that the photos have are bold, never suggestions, answers or recent ones: a click there adds a keyword, and a button here removes one. Headings, texts and names begin at one left edge, and backgrounds reach a little beyond it. A long place breaks after a `>`, never before it. Suggestions leave out what all of the selected photos have; if the name of such a keyword is typed in full, a line says that they have it already. If the suggestion that the arrow keys chose isn't offered anymore, a line says why, and `Return` adds nothing. For `⇧K`, everything is offered. A path that would create a second keyword asks whether to move the one that exists instead: each answer names both places in full, and the one that moves says in a second line how many keywords and photos go with it. At most eight keywords are offered; a line below says how many more there are and that the full path of one can be typed. No answer is highlighted until the user goes to one. "New:" with a plus stands before every keyword that Return would create. Beside each keyword of the selection, a minus button removes it, and a plus button gives it to all photos if only some have it. Last comes the keyword chosen for `⇧K`, with a button to choose another; before one is chosen, only the Item menu offers it, and `⇧K` says how to choose one. Recent Keywords has the nine used last, each with its key; they keep their numbers until other photos are selected, so that the same key means the same keyword. One that all of the photos have already has a check mark before its key, without the box of the Keyword List, because a click here never takes a keyword away. It keeps its color, because its text has to stay readable; VoiceOver says the same in words. The mark always has its room, so that no name moves. Before the first one was used, a line says when there will be some. The Keyword List has all keywords as a tree, sorted as in Finder, in rows as high as those of the folder tree. Before each name is a mark for the photos that the panel is about: a box with a check mark if all have the keyword, with a dash if some have it, with a dot if none has it but some have a keyword inside it, and an empty one if none has either. A click on it gives the keyword to all of them, or takes it away if the mark says that all have it, even if that is out of date. While it isn't known what they have, there is no mark, and neither a click nor `Return` changes anything. The dot is the same whether the parent is open or closed, and while the list is narrowed. A keyword that is on photos itself keeps its dash or check mark. The tooltip and VoiceOver say in words what the dot means, and on how many photos if the counts of the keywords inside leave no doubt: a photo can have several of them. The arrow behind a name filters the open folder by that keyword alone and is filled then; another click ends that. A click anywhere else on a row highlights the keyword, as the arrow keys do, and gives the keyboard to the field above the list. It never changes a photo, also not the second click of a double-click: the list doesn't scroll, so no other row comes under the pointer. A box that is off takes its click, and nothing happens. A keyword's context menu is about the row under the pointer, whichever one is highlighted, and has everything that a row can do: filter by it alone or remove it from the filter, add it or remove it, rename and delete. Each does the same as the arrow, the box or the key, and is off when that is. Rename puts a field in place of its name. If the keyword can't have the name typed there, the reason stands below the field and the text stays, also while something else has the keyboard. Delete asks first: the question names the keyword with its place (`Italy > Rome`) and says how many keywords and photos it affects. The field above the list is a search field with a magnifying glass, as in other apps, and a button that empties it. The one for adding keywords has neither, so that they don't look the same. While the text in it narrows the list, every keyword with the whole text in its name is shown with its parents, and nothing can be opened or closed. The arrow keys, Return and what they are about work as in Keywording. In the end, in this order: Quick Develop (v0.4), Keywording with the field for adding keywords and those of the selection, Recent Keywords with the nine used last ([#248](https://github.com/chidori-photo/chidori/issues/248)), Keyword List with all keywords as a tree and a mark for those of the selection ([#268](https://github.com/chidori-photo/chidori/issues/268)), and Metadata with the technical details, color label and rating (after the MVP). It is the same next to the grid and next to Loupe view; in the grid it acts on the selection, in Loupe view on the photo shown. No histogram and no comments.

Whatever acts on something without a place in the toolbars is in its context menu and the menu bar: a folder's label, Index Folder and Reveal in Finder, a photo's Reveal in Finder and Open in External Player. The menu bar has everything that the toolbars have.

A context menu has Index Folder only while something in the folder is left to index or to check again. Reindex Folder is in the Library menu, where it is about the folders selected in the tree. The items for folders say so there, because the Item menu has the same for photos: Folder Color Label, or Color Label for 3 Folders, and Reveal Folder in Finder.

The smallest window has 960 by 500 points below its toolbar, whichever panels are shown. One that was narrower when it closed opens 960 points wide, inside the screen. Exact spacing rhythm is **[to be resolved during implementation]**.

The window has two layers:

- **Glass, for navigation and controls:** the window's and the grid's toolbar, the sidebar with the folder tree, the right panel, menus and popovers, and the controls of Loupe view, which are in the grid's toolbar.
- **Content, always matte:** photos, thumbnail cells, captions, the filmstrip, notices about the open folder, and the filter bar, because no photo scrolls under it.

Directional invariants:
- Panes dock side by side and resize or collapse. The grid ends at the lower edge of the window's toolbar and scrolls under its own, but at either end nothing covers a photo, and a photo that is selected or returned to is shown whole. When the grid gets wider or narrower, the same photos stay in view.
- Thumbnails are dense and uniform; the grid is built for 3.5M items with fixed cell footprints, recycled cells and ID snapshots, and selection never reflows the layout.
- Chrome stays as thin as the task allows: every control and status must earn its space; the photos, folder title and coverage read first.
- When photos of subfolders come or go, the active photo stays at its height if it is in view, or else the topmost one does. If none of the photos in view is left, the nearest one takes their place. Another sort order goes to the active photo instead.
- The workspace remembers the last folder, selection and scroll position; keyboard focus is always visible and every action is reachable from the keyboard.
- Partial coverage and NAS status stay visible wherever counts or results could look complete.

### Keyboard

The maintainer knows Lightroom Classic by heart, so chidori uses [its keys](https://helpx.adobe.com/lightroom-classic/desktop/introduction-to-lightroom-classic/keyboard-shortcuts.html) for everything both can do. Each arrives with its feature.

| Key | Does | Comes with |
|---|---|---|
| `G`, `Esc` | Grid | [#207](https://github.com/chidori-photo/chidori/issues/207) |
| `E`, `Return`, `Space` | Loupe view | [#207](https://github.com/chidori-photo/chidori/issues/207) |
| `Space`, `Z` in Loupe view | Zoom between fit and 100% | [#207](https://github.com/chidori-photo/chidori/issues/207) |
| `←` `→` | Previous, next photo, in both views | [#207](https://github.com/chidori-photo/chidori/issues/207) |
| `Home` `End` | First, last photo | [#247](https://github.com/chidori-photo/chidori/issues/247) |
| `⌘A`, `⌘D` | Select all photos, none, from anywhere in the window. While text is typed, `⌘A` selects the text | [#247](https://github.com/chidori-photo/chidori/issues/247), [#429](https://github.com/chidori-photo/chidori/issues/429) |
| `⇧⌘D` | Keep only the active photo selected | [#247](https://github.com/chidori-photo/chidori/issues/247) |
| `/` | Take the active photo out of the selection | [#247](https://github.com/chidori-photo/chidori/issues/247) |
| `⌘K` | Go to the field for adding keywords | [#248](https://github.com/chidori-photo/chidori/issues/248) |
| `⌥1` to `⌥9` | Add one of the nine keywords used last | [#248](https://github.com/chidori-photo/chidori/issues/248) |
| `⇧K` | Add or remove the chosen keyword; `⌥⇧⌘K` chooses it | [#248](https://github.com/chidori-photo/chidori/issues/248) |
| `F8` | Show or hide the right-hand panel | [#248](https://github.com/chidori-photo/chidori/issues/248) |
| `⇧⌘K` | Go to the field above the Keyword List, or rename the keyword that is highlighted there | [#251](https://github.com/chidori-photo/chidori/issues/251) |
| `⌘⌫` | Delete the keyword that is highlighted in the Keyword List, after a question | [#251](https://github.com/chidori-photo/chidori/issues/251) |
| `⌘Z`, `⇧⌘Z` | Undo, redo | [#249](https://github.com/chidori-photo/chidori/issues/249) |
| `\` | Show or hide the filter bar. The filter stays on | [#250](https://github.com/chidori-photo/chidori/issues/250) |
| `⌘F` | Filter by a keyword | [#250](https://github.com/chidori-photo/chidori/issues/250) |
| `6` to `9` | Red, yellow, green, blue label; with `⇧` also go to the next photo | [#252](https://github.com/chidori-photo/chidori/issues/252) |
| `1` to `5`, `0` | Set or remove the rating; with `⇧` also go to the next photo | ratings |
| `F6`, `F7` | Show or hide the filmstrip, the sidebar | [#276](https://github.com/chidori-photo/chidori/issues/276) |
| `⌘R` | Reveal the active photo in Finder | [#207](https://github.com/chidori-photo/chidori/issues/207) |
| `=`, `-` | Larger, smaller thumbnails: one column fewer, one more | [#276](https://github.com/chidori-photo/chidori/issues/276) |

- **Keys without ⌘ do nothing while text is typed:** a G in the keyword field is a G.
- **In the keyword field,** `↓` and `↑` go through the suggestions, `Return` adds the chosen one or else the text as typed and empties the field at once (a refused text comes back unless the user has gone on), and `Esc` gives the keyboard back to the photos. The text stays then, and `⌘K` selects it. If only unsupported files are selected, the field is off, and `⌘K` shows it with the reason but leaves the keyboard with the photos. While the field is empty, the arrow keys go through the keywords of the selection: `Delete` removes the chosen one, and `Return` gives it to all photos if only some have it. While something is asked about the text, the arrow keys go through the answers, `Return` picks one and does nothing before one is highlighted, and `Esc` goes back to the text, without any message about the question.
- **In the field above the Keyword List,** `↓` and `↑` go through the rows. A click on a name goes to its row too, and the keys are then about that one. `Return` does what a click on the mark does, `⌥Return` what a click on the arrow does. While the field is empty, `→` opens a keyword and then goes into it, and `←` closes it or goes to its parent, as in the folder tree. `Esc` empties the field first, and then gives the keyboard back to the photos. `⇧⌘K` renames the highlighted keyword; `Return` and `Esc` then give the keyboard back to where it was, unless something else has it by now. `⌘⌫` deletes it after a question, and the next one is highlighted. Until the question is answered, `Return` changes no photo. Without a highlighted keyword, `⌘⌫` deletes text as in any field.
- **`⌥⇧⌘K` uses the field for adding keywords** to choose the keyword for `⇧K`, and says so above it. `Return` chooses, `Esc` cancels, and both give the keyboard back to the photos. In Lightroom Classic, a dialog asks for it and it can be several keywords at once ([Adobe](https://helpx.adobe.com/lightroom-classic/desktop/organize-photos-in-lightroom-classic/keywords.html)); here it is one. `⇧K` adds it unless all photos have it, and then removes it. It moves no keyword: a path whose name exists elsewhere offers that keyword in its place, or a new one. If the chosen keyword is new and another one has its name by now, `⇧K` asks there first.
- **Every key is also a menu item** that shows it, so it can be found and works with Voice Control and Full Keyboard Access.
- **An item shows one key.** A second one for the same action works only while the photos have the keyboard: `Return` and `Space` beside `E`, `Esc` beside `G`, and `=` and `-` beside `⌘=` and `⌘-`, which other Mac apps have.
- **`⌘R` is about the active photo wherever the keyboard is,** also in the folder tree, as `⌘A` and `⌘D` are about the photos and `⌘I` is about the folders. So the same key never shows something else after a click in the tree. For a folder there is no key: Reveal in Finder is in its context menu and in the Library menu.
- **`F7` replaces macOS's `⌃⌘S`** for the sidebar, because an item has only one key. When a hidden panel had the keyboard, the photos take it.
- **`Tab` doesn't hide the panels,** unlike in Lightroom. On the Mac it moves between controls.
- **`⌘Z` belongs to the text while one is edited,** also when there is nothing in it to undo. In sheets and the settings it never changes photos. Holding it down undoes one change.
- **Purple has no key,** as in Lightroom. It is in the menu.
- **The arrow keys stay within several selected photos in Loupe view,** as in Lightroom, and stop at the first and the last. In the grid they select the next photo alone.
- **A frame around the large photo, the grid or the filmstrip** shows which of them has the keyboard, in the blue of the selection. It lies between the toolbars, where nothing covers it, and moves no photo. While another window is in front, there is none.
- **The zoom stays** when going to another photo, as in Lightroom.
- **Fit enlarges small photos,** as in Lightroom. 100% shows them at their own size, and turning off View > Enlarge Small Photos never enlarges them. chidori remembers that.
- **`\` works in Loupe view too,** unlike in Lightroom, where the bar is only above the grid and the filmstrip has a filter of its own.

### Named Rules
**The One Symbol Rule.** Symbols are Apple's SF Symbols. Each has one meaning in the whole app and each meaning one symbol, in toolbars, menus and messages alike. The filled variant says that something is on or active, as in the filter, and the outline that it is off: never color alone, and VoiceOver says the state in words. A symbol without text beside it has a tooltip and a name for VoiceOver. If SF Symbols lacks one, a custom symbol in its format takes the place, not a second set of icons: macOS draws menu arrows, check marks and the sidebar's button itself, so there would be two styles. That is why Lucide was rejected on 2026-12-24. Some symbols from before this rule don't follow it yet: Add and Remove each have two symbols.

**The Active Photo Rule.** Every selected photo has the same blue outline. Among several, the active one also has a filled name, as selected files do in Finder. In the filmstrip, which has no names, the line below the photo is filled instead, with a white edge around the label's dot, and a small triangle if it has nothing else to say. So it differs by shape and not only by color, and nothing more covers the photo.

**The Fixed Cell Rule.** Every thumbnail cell of the grid, and every one of the filmstrip, keeps one fixed footprint and caption position regardless of filename length, label, rating or load state. Only the width of the grid and the chosen size change the grid's, for all cells at once: as many columns as have room at that size, which then grow to fill the row, at most to 320 points. A size at which they would grow beyond that gets one more column. All sizes are whole points. In the filmstrip, only its height changes the size.

**The Filmstrip Size Rule.** The filmstrip's thumbnails have between 72 and 144 points. Below 72, the words for a state no longer fit under them (Unsupported needs 71), and next to a color label nothing is left of them. 144 is twice that and less than the 160 that the grid's have at first: larger ones would compete with the grid. In a window of 1440 by 848 points, the grid still shows two whole rows then and nearly all of the photos in a third. The thumbnails also have enough pixels for it on a Retina display. The edge is the hairline with 3 points above it and 4 below, where neither the grid's toolbar nor a photo is. Dragging it keeps the active photo in view, or the one in the middle if the user has scrolled away from it.

**The One Column Rule.** Each step of the slider, the keys and the menu is one column fewer or one more, so none is without effect. The slider has a stop for each number of columns that keeps the thumbnails between 96 and 320 points, and stands at the size that is drawn. Resizing the window doesn't change the chosen size: back at the former width, the thumbnails are as large as before.

## Elevation & Depth
Two layers: Liquid Glass chrome, drawn by macOS, above flat content. Content areas separate by neutral tone steps and 1px hairline seams, never by drop shadows, glows or gradients. Where the folder tree scrolls under the window's toolbar, the system's scroll edge effect separates them, not a line. Selection is a flat tint; state never changes elevation. The only shadows are the native macOS system shadows on the window, menus and popovers. Exact surface steps are **[to be resolved during implementation]**.

### Named Rules
**The Hairline Depth Rule.** Inside the content, depth is a hairline seam or one neutral tone step; only the OS draws shadows and glass.

**The Glass Is Chrome Rule.** Glass belongs to what floats above the photos and acts on them, never to the photos, their cells or text about them. It comes from standard toolbars, sidebars, inspectors and buttons; a custom `glassEffect` needs a reason, such as Loupe's controls. The grid's toolbar has one: macOS offers no toolbar for the lower edge, and SwiftUI's scroll edge effect doesn't reach an AppKit grid. It mixes in the window's background color, so that its text keeps a contrast of 4.5:1 over white and black photos. No glass on glass, no backgrounds of our own behind the system's bars, and no color tint except on the primary action (The Single Live Blue Rule). With Reduce Transparency or Increase Contrast, everything stays readable without it.

**The Text Beside Photos Rule.** Text without a background of its own never lies over photos. The window's title and status have none, and the system's scroll edge effect left the status a contrast of only 2.3:1 over white photos in dark mode. So photos end at the window's toolbar. The grid's toolbar may lie over them, because its glass is mixed with the window's background color.

## Shapes
Standard macOS control geometry: toolbar buttons and groups take the system's capsule shapes, and inputs, buttons and popovers its corner radii. Photos, thumbnails and grid cells are plain rectangles on a neutral matte; subfolder tiles share the same rectangular discipline. Dividers are hairlines. No pill-shaped cards in the content, floating card groups, organic masks, tilted elements or decorative borders. Exact radii are **[to be resolved during implementation]**.

### Named Rules
**The Matte Rectangle Rule.** Thumbnails are plain rectangles on a neutral matte: never rounded, tilted, decoratively cropped or overlaid with chrome.

## Do's and Don'ts

### Do:
- **Do** follow Lightroom Classic's Library layout and keyboard habits, and explain every deliberate departure from it.
- **Do** use Liquid Glass for the toolbar, the sidebar and floating controls, from standard components, and check it over bright, dark and busy photos.
- **Do** keep chrome neutral and let photographs, the five named label colors and semantic state carry color.
- **Do** show every color label with its name and a distinct shape or position, in the grid, filmstrip and side panels.
- **Do** set every count, date, dimension, rating value and frame number in tabular numerals.
- **Do** make selection and the primary action a single flat system-blue state, and give destructive actions deliberate empty space and an outlined resting state.
- **Do** hold density for 3.5M items: fixed cells, recycled views, visible thumbnails first, optimistic instant labeling feedback.
- **Do** meet the Lightroom Classic and Apple Photos craft bar for alignment, spacing rhythm, native controls, focus rings, empty and error states, and accessibility.
- **Do** give explanations the color of all text and set them back by size and weight. The system's secondary gray has a contrast of only 3.9:1 in light mode, and its headings in a sidebar's list, as in the right panel, only 1.9:1. Headings are set off by their weight and place.
- **Do** wrap text, keep readable contrast in light and dark appearance, and respect Reduce Motion, Increase Contrast and text size settings.
- **Do** show NAS status and partial index coverage honestly in plain words without freezing the interface.
- **Do** label Not indexed, stale, missing and unindexed folders in plain language rather than showing them as empty.

### Don't:
- **Don't** invent a decorative visual world, brand metaphor, illustration set, texture, gradient, decorative glass or display face; no irony and no smuggled quirk.
- **Don't** use a bare developer-tool look of monochrome raw tables and controls with no photo-first hierarchy.
- **Don't** use color alone to carry a label, rating, selection or state, and never tint, overlay or draw chrome over a photo.
- **Don't** add ambient motion, scroll effects, bouncy easing or any motion that doesn't show where something came from or what just changed.
- **Don't** use modals for inline labeling tasks that need no interruption or protected focus.
- **Don't** introduce Lightroom's Develop module, an editing workspace or any advanced editing UI; crop stays a mode.
- **Don't** let chrome outshine the photos or use chrome colors that compete with the five label hues.
- **Don't** show exact tokens, colors or fonts as final until they are resolved in implementation and captured by a re-run of `/impeccable document`.
