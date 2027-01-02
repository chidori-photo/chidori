---
name: chidori
description: A macOS app for browsing, labeling and organizing a very large photo library in place on a NAS, with light, non-destructive editing.
---
<!-- SEED: established with the user before implementation; re-run /impeccable document once there's code to capture the actual tokens and components. -->

# Design System: chidori

## Overview
**Creative direction: the familiar Mac photo-library standard, played straight.**

chidori's visual world is the category standard chosen through the standing exit and committed at full craft, benchmarked against Lightroom Classic and Apple Photos. There is no invented world, no irony and no smuggled quirk: the Library workspace is a quiet, dense, keyboard-first macOS workspace that a Lightroom Classic user already knows how to read. Convention is the commitment, and the craft bar is the best of the category.

**Material character.** Neutral chrome in macOS's own Liquid Glass above matte content, 1px hairline seams between content areas, and native AppKit/SwiftUI controls. Chrome is restrained and quiet; photographs are the only abundant color, with one flat system blue reserved for selection and primary action. States have symbols and words, never a color. Nothing is decorative: no texture, no gradients, no illustrated ornament. Glass is the material of the system's chrome, never an effect added for its own sake.

**Imagery stance.** Photographs are shown as plain rectangles on a neutral matte, never tinted, never cropped decoratively, and covered by nothing of their own cell but small badges (The Badge Rule). The grid exists to show many photos at once and to get out of their way; subfolder tiles sit before media items, and every unindexed, stale or missing item is labeled in plain words and quiet state marks rather than pretending to be empty.

**Motion grammar.** Motion shows where something came from or what just changed, and nothing else. Selection, scrolling, labels, sorting and panels are instant. No ambient animation, no scroll effects, no bouncy easing.

**Key Characteristics:**
- Category-standard Lightroom Classic-style Library layout in a single macOS workspace
- Neutral glass chrome over matte content; photos and named label colors carry all color
- Dense fixed-footprint thumbnail cells, ID-snapshot-backed and recycled for 3.5M items
- Native controls, system type, tabular numerals, hairline depth, small rectangular shapes
- Keyboard-first labeling with visible focus and honest NAS and coverage status

### Named Rules
**The Still Photos Rule.** Photos move only when the user moves them. ([in full](docs/design/grid.md#the-still-photos-rule))

**The Update Rule.** A photo that no longer fits the filter or the rules of the open smart collection stays in its place until the user asks for others. ([in full](docs/design/grid.md#the-update-rule))

**The Short Motion Rule.** Motion takes at most 200 ms and slows toward its end; only a fading highlight may take longer. Leaving is faster than arriving. It never delays input: the next key or click ends it.

**The Reduced Motion Rule.** With Reduce Motion, nothing slides, grows or turns. A short fade may take its place, and no information is lost. Two exceptions belong to macOS: the system's small spinner beside or in place of what is being loaded, saved or worked out turns all the same, and the rows of a panel's section or of a folder in the tree may slide when it is opened or closed.

## Colors
Neutral graphite chrome with a single system-blue live state; photographs and the five named label colors are the only other color. Exact values, ramps and appearances are **[to be resolved during implementation]**.

### Neutral
- **Graphite chrome** (light and dark appearance): workspace ground, panes, toolbars, dividers and text, distinguished by neutral tone steps and 1px hairlines. **[to be resolved during implementation]**
- **Neutral photo matte**: the surface behind thumbnails, kept neutral so photos and label colors read true. **[to be resolved during implementation]**

### Primary
- **System blue live state**: the selection where the keys go, focus, primary action and active progress only. **[to be resolved during implementation]**

### Semantic
- **States have no color**: indexing, a volume that is away, a missing file or a danger has a symbol and words in the color of all text, because red, yellow and green belong to the labels. The one exception is macOS's own red badge with the number of problems on the details button, which also has words in its tooltip.
- **Five named color labels**: Red, Yellow, Green, Blue and Purple, or what the user calls them, shared by folders and media items. Each appears with its name and a distinct shape or position, but for the folder tree and for several in the filter bar (The Five Names Rule); the blue label stays clearly distinct from system-blue live state. **[to be resolved during implementation]**

### Named Rules
**The Photo-Only Color Rule.** Interface chrome stays neutral; only photographs and the five named label colors are allowed to carry color, besides the single live blue. States never do.

**The Five Names Rule.** A color label is shown with its name, except where room is scarce and the color is enough: the folder tree, in the sidebar and where a folder is chosen for a rule, shows only the dot ([#1037](https://github.com/chidori-photo/chidori/issues/1037)), because the names of folders need the room. The tooltip has the name there. The filter bar shows several chosen labels by their dots and number, or in a narrow window only their dots, and has the names in its menu and tooltip. The name is the user's own if there is one, and no two labels are called the same. Where there is room for more, and for VoiceOver, the color is there as a word too: “To print (blue label)”. A long name is cut off and never makes a cell, a row or a bar larger; its tooltip has all of it. Before a state such as Missing, the name gives way and not the state. Below small photos in the grid, the word for a color does too, and then the tooltip has it. The first letter always stays ([decision 0027](docs/decisions/0027-own-names-for-color-labels.md)).

**The Single Live Blue Rule.** System blue belongs to the primary action and to the selection where the keys go. A selection anywhere else is gray. In the library window, that action is the one that starts or resumes indexing, while it is the suggested next step; Pause and everything else are plain. With nothing left to index, the toolbar has no button for the index, so nothing in it is blue. The switch between the grid and Loupe view marks the one that is open in gray, as macOS draws it. Blue is never decorative and never confusable with the blue color label.

## Typography
macOS's own system type (San Francisco) at the sizes of its text styles, with tabular numerals wherever numbers appear. No display face and no decorative lettering. A text has its size from what it is for, and there are no other sizes:

### Hierarchy
| Role | Size | For |
|---|---|---|
| Title | 17 points, semibold (`title2`) | Screens in place of the library, at the start or after a problem, and the sections of the statistics |
| Heading | 13 points, semibold | Sections of the sidebar and the right panel, sheets |
| Text | 13 points (`body`) | Names, lists, menus |
| Explanation | 12 points (`callout`) | Notes, messages, toolbars |
| Small | 11 points (`subheadline`) | Below photos in the grid, and the length of a video there; counts and details in lists |
| Smallest | 10 points (`caption`) | Below photos in the filmstrip, and the length of a video there, and nowhere else |

- **In the code,** each role has one name for SwiftUI and AppKit, `TextRole`, and views use it instead of a size.
- **macOS draws** the window's title and subtitle, buttons and menus itself, in sizes of its own.
- **Symbols and marks aren't text,** so they have the size that fits their place.
- **The text size set in macOS** (Accessibility > Display) changes nothing here: macOS 27 applies it only to Apple's own apps ([how we know](docs/swift-guide/app.md#text-sizes)). So the fixed heights below photos cut nothing off because of it.
- **Not there yet:** explanations in Settings ([#801](https://github.com/chidori-photo/chidori/issues/801)), and texts that shrink in a narrow window ([#802](https://github.com/chidori-photo/chidori/issues/802)).

### Named Rules
**The Ten Point Rule.** No text is smaller than 10 points, and only the filmstrip's is that small.

**The Tabular Count Rule.** Every count, date, dimension, rating value and frame number is set in tabular numerals; a live-updating number never changes width. The window's subtitle is the one exception: macOS draws it in its own font, whatever digits the app asks for. Nothing beside it moves, and the details have the same numbers in tabular numerals.

## Layout
One macOS window, one Library workspace. Structure follows Lightroom Classic's Library module, from top to bottom and left to right:

| Area | In short | Full rules |
|---|---|---|
| Window and toolbars | The folder's name, its number of photos and a few buttons at the top, a filter bar that can be hidden, and a toolbar as a bar over the lower edge of the grid. At least 960 by 500 points | [window.md](docs/design/window.md) |
| Sidebar and collections | The folder tree with quiet marks, labels and photo counts, and below it the smart collections in folders | [sidebar.md](docs/design/sidebar.md) |
| Grid and filmstrip | A dense grid of equal cells, and a filmstrip along the bottom with the same selection | [grid.md](docs/design/grid.md) |
| Loupe view | One large photo in place of the grid, with zoom levels as in Lightroom Classic | [loupe.md](docs/design/loupe.md) |
| Right panel | Hidden at first. Keywording, Recent Keywords and the Keyword List, about the selection | [right-panel.md](docs/design/right-panel.md) |
| Messages and details | Messages over the upper edge of the grid. The details have the problems of the library and what chidori is doing | [messages.md](docs/design/messages.md) |
| Event log | A window of its own with a plain table of what chidori did and what was changed, day by day. One row finds an entry, and an entry leads to its folder | [event-log.md](docs/design/event-log.md) |
| Statistics | A window of its own with totals, a Pareto chart of the keywords, a curve of how the photos are spread over the folders, and file-size histograms of photos and videos. A bar opens its folder or keyword | [statistics.md](docs/design/statistics.md) |
| Keyboard | Lightroom Classic's keys. Each is also a menu item, and a window of its own lists them all | [keyboard.md](docs/design/keyboard.md) |
| Menus | Short context menus. The menu bar has everything | [menus.md](docs/design/menus.md) |

These files have one sentence on each line, so that two branches seldom change the same one. Keep it that way, and change a rule there and its short form here together.

The window has two layers:

- **Glass, for navigation and controls:** the window's toolbar, the sidebar with the folder tree, the right panel, menus and popovers. The grid's toolbar, which also has the controls of Loupe view, is a bar that macOS draws over the photos.
- **Content, always matte:** photos, thumbnail cells, captions, the filmstrip, messages, and the filter bar. Photos scroll under the last two, which are opaque all the same: they are text to be read, not controls of the photos.

Directional invariants:
- Panes dock side by side and resize or collapse. The grid scrolls under the window's toolbar and its own, the messages and the filter bar, never under the sidebar or the right panel, but at either end nothing covers a photo, and a photo that is selected or returned to is shown whole. When the grid gets wider or narrower, the same photos stay in view.
- Thumbnails are dense and uniform; the grid is built for 3.5M items with fixed cell footprints, recycled cells and ID snapshots, and selection never reflows the layout.
- Chrome stays as thin as the task allows: every control and status must earn its space; the photos, folder title and coverage read first.
- When photos of subfolders come or go, the active photo stays at its height if it is in view, or else the topmost one does. If none of the photos in view is left, the nearest one takes their place. Another sort order goes to the active photo instead.
- The workspace remembers the last folder, selection and scroll position; keyboard focus is always visible and every action is reachable from the keyboard.
- Partial coverage and NAS status stay visible wherever counts or results could look complete.

Exact spacing rhythm is **[to be resolved during implementation]**.

### Named Rules
**The Message Kind Rule.** Every message says what kind it is, with a symbol in the color of the text: danger, volume away, problem, waiting, note or done. ([in full](docs/design/messages.md#the-message-kind-rule))

**The Details First Rule.** Above the photos stands only what matters there, and what is wrong with the library as a whole is in the details. ([in full](docs/design/messages.md#the-details-first-rule))

**The Dismiss Rule.** Every message has Dismiss, except a danger, the volume that is away or doesn't answer, and the progress of an order, which has Cancel. ([in full](docs/design/messages.md#the-dismiss-rule))

**The One Line Rule.** One problem has one line: what is wrong, and what can be done now. ([in full](docs/design/messages.md#the-one-line-rule))

**The Status First Rule.** The part of the settings about backups begins with one message about whether the catalog is backed up. ([in full](docs/design/messages.md#the-status-first-rule))

**The Progress Rule.** A bar shows how far something is that can take minutes, and one line below it says what chidori does now and about how long it still takes. ([in full](docs/design/messages.md#the-progress-rule))

**The What Goes On Rule.** After the problems, the details say what chidori is doing, each kind of work in a part of its own. ([in full](docs/design/messages.md#the-what-goes-on-rule))

**The Safe to Move Rule.** The details say that the open folder is safe to move only if every label, rating and keyword in it is sure to follow, or else what is missing. ([in full](docs/design/messages.md#the-safe-to-move-rule))

**The Closed Window Rule.** chidori works on when its window is closed, and what is new by then waits until the window is back. ([in full](docs/design/window.md#the-closed-window-rule))

**The Dock Bar Rule.** While an index job runs, the app's icon has one thin bar at the bottom, and nothing else ever changes the icon. ([in full](docs/design/window.md#the-dock-bar-rule))

**The One Symbol Rule.** Symbols are Apple's SF Symbols, each with one meaning in the whole app and each meaning with one symbol. ([in full](docs/design/window.md#the-one-symbol-rule))

**The One Cell Rule.** Each photo has one matte cell with its name, rating, state and label in the corners, and the cells touch, with a hairline between them. ([in full](docs/design/grid.md#the-one-cell-rule))

**The Active Photo Rule.** The cells of selected photos have another gray, that of the active one most of all, and only the active photo has an outline, in the filmstrip too. ([in full](docs/design/grid.md#the-active-photo-rule))

**The Badge Rule.** A badge is a small symbol over a lower corner of a thumbnail that says what can't be seen in it: keywords or a missing photo at the right, and at the left a video, with its length. ([in full](docs/design/grid.md#the-badge-rule))

**The Rating Rule.** The rating is at the left below a photo, and a rejected photo is also dimmed in the grid and the filmstrip, but never in Loupe view. ([in full](docs/design/grid.md#the-rating-rule))

**The Full Line Rule.** Where the line below a photo has no room for everything, the stars, the spaces and the name of the label give way before the state does. ([in full](docs/design/grid.md#the-full-line-rule))

**The Missing Photo Rule.** A missing photo or video keeps its cached thumbnail, pale, with a badge and the word "Missing". ([in full](docs/design/grid.md#the-missing-photo-rule))

**The Calm Loading Rule.** Until a photo is there, it has a plain gray area in its shape, and only after a second of waiting a small symbol. ([in full](docs/design/grid.md#the-calm-loading-rule))

**The Thumbnail Tooltip Rule.** The tooltip of a thumbnail has the full name where it can't be read above the photo, and the reason if the photo can't be shown. ([in full](docs/design/grid.md#the-thumbnail-tooltip-rule))

**The Fixed Cell Rule.** Every thumbnail cell keeps one fixed footprint and caption position, whatever its name, label, rating or load state. ([in full](docs/design/grid.md#the-fixed-cell-rule))

**The Filmstrip Size Rule.** The filmstrip's thumbnails have between 72 and 144 points. ([in full](docs/design/grid.md#the-filmstrip-size-rule))

**The One Column Rule.** Each step of the slider, the keys and the menu is one column fewer or one more. ([in full](docs/design/grid.md#the-one-column-rule))

## Elevation & Depth
Two layers: Liquid Glass chrome, drawn by macOS, above flat content. Content areas separate by neutral tone steps and 1px hairline seams, never by drop shadows, glows or gradients. Where the folder tree scrolls under the window's toolbar and the photos under that and the grid's, the system's scroll edge effect separates them, not a line of ours. Selection is a flat tint; state never changes elevation. The only shadows are the native macOS system shadows on the window, menus and popovers. Exact surface steps are **[to be resolved during implementation]**.

### Named Rules
**The Hairline Depth Rule.** Inside the content, depth is a hairline seam or one neutral tone step; only the OS draws shadows and glass.

**The Glass Is Chrome Rule.** Glass belongs to what floats above the photos and acts on them, never to the photos, their cells or text about them. It comes from standard toolbars, sidebars, inspectors and buttons; a custom `glassEffect` needs a reason. The grid's toolbar has none of its own: it is a bar with macOS's strong scroll edge effect, as wide as the photos ([decision 0020](docs/decisions/0020-liquid-glass.md)). No glass on glass, no backgrounds of our own behind the system's bars, and no color tint except on the primary action (The Single Live Blue Rule). The button for new photos above has a reason: it floats alone over the photos, where macOS has no control of its own. With Reduce Transparency or Increase Contrast, everything stays readable without it.

**The Text Beside Photos Rule.** Text without a background of its own never lies over photos. Messages and the filter bar have an opaque one. The window's title and status have none, and neither has the grid's toolbar. Both may lie over photos only because macOS's strong scroll edge effect dims them there enough for 4.5:1. The default one doesn't: it once left the status 2.3:1 over white photos in dark mode. The button for new photos above has 50 percent of the window's background color on its glass, about as little as 4.5:1 allows.

## Shapes
Standard macOS control geometry: toolbar buttons and groups take the system's capsule shapes, and inputs, buttons and popovers its corner radii. Photos, thumbnails and grid cells are plain rectangles on a neutral matte; subfolder tiles share the same rectangular discipline. Dividers are hairlines. No pill-shaped cards in the content, floating card groups, organic masks, tilted elements or decorative borders. Exact radii are **[to be resolved during implementation]**.

### Named Rules
**The Matte Rectangle Rule.** Thumbnails are plain rectangles on a neutral matte: never rounded, tilted or decoratively cropped, and overlaid with nothing but badges (The Badge Rule). Only a rejected one (The Rating Rule) and a missing one (The Missing Photo Rule) are dimmed.

## Do's and Don'ts

### Do:
- **Do** follow Lightroom Classic's Library layout and keyboard habits, and explain every deliberate departure from it.
- **Do** use Liquid Glass for the toolbar, the sidebar and floating controls, from standard components, and check it over bright, dark and busy photos.
- **Do** keep chrome neutral and let only photographs and the five named label colors carry color, besides the single live blue.
- **Do** show every color label with its name and a distinct shape or position, in the grid, the filmstrip and the right panel. The folder tree has only the dot, and so has the filter bar for several at once (The Five Names Rule).
- **Do** set every count, date, dimension, rating value and frame number in tabular numerals.
- **Do** make the primary action and the selection where the keys go a single flat system-blue state, and any other selection gray, and give destructive actions deliberate empty space and an outlined resting state.
- **Do** hold density for 3.5M items: fixed cells, recycled views, visible thumbnails first, optimistic instant labeling feedback.
- **Do** meet the Lightroom Classic and Apple Photos craft bar for alignment, spacing rhythm, native controls, focus rings, and empty and error states.
- **Do** give explanations the color of all text and set them back by size and weight. The system's secondary gray has a contrast of only 3.9:1 in light mode, and its headings in a sidebar's list, as in the right panel, only 1.9:1. Headings are set off by their weight and place.
- **Do** wrap text and keep readable contrast in light and dark appearance. macOS has no text size for apps like this one (Typography).
- **Do** show NAS status and partial index coverage honestly in plain words without freezing the interface.
- **Do** label Not indexed, stale, missing and unindexed folders in plain language rather than showing them as empty.

### Don't:
- **Don't** invent a decorative visual world, brand metaphor, illustration set, texture, gradient, decorative glass or display face; no irony and no smuggled quirk.
- **Don't** use a bare developer-tool look of monochrome raw tables and controls with no photo-first hierarchy.
- **Don't** tint a photo or draw anything over it but badges (The Badge Rule). Dimming a rejected one (The Rating Rule) and a missing one (The Missing Photo Rule) are the only exceptions.
- **Don't** add ambient motion, scroll effects, bouncy easing or any motion that doesn't show where something came from or what just changed.
- **Don't** use modals for inline labeling tasks that need no interruption or protected focus.
- **Don't** introduce Lightroom's Develop module, an editing workspace or any advanced editing UI; crop stays a mode.
- **Don't** let chrome outshine the photos or use chrome colors that compete with the five label hues.
- **Don't** show exact tokens, colors or fonts as final until they are resolved in implementation and captured by a re-run of `/impeccable document`.
