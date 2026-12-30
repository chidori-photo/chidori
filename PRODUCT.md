---
$type: Product
$context: https://schema.org
aiproductmd: 1
register: product
---
# chidori
A macOS app for browsing, labeling and organizing a very large photo library in place on a NAS, with light, non-destructive editing.

## Register
product

## Users
- **Primary user:** one person, the developer, managing a personal library of about 3.5 million photos stored on a NAS.
- Comfortable with Lightroom Classic's Library module and expects similar layout and keyboard habits.
- Uses one Mac, connected to the NAS over the local network. Works with the NAS online; offline browsing is not a goal.
- Spends most sessions labeling: keywording, color labels, ratings, and sorting photos into collections and folders.

## Problem
- Large libraries outgrow general-purpose photo apps: they copy files into their own storage, slow down at millions of items, or write into the originals.
- Lightroom Classic's catalog works, but it imports and manages files its own way, includes far more editing than needed, and has no stable random browsing order.
- Organizing folders on the NAS by hand (in Finder) loses the connection between files and their labels.

## Product Purpose
Make it fast and safe to browse, label and organize millions of photos where they already live.

**Success means:**
- Scrolling and jumping anywhere in a 3.5M-photo grid stays smooth.
- Labeling a selection takes one keystroke or one short typed keyword.
- Every move or rename in the app matches the disk exactly, survives a crash, and can be undone.
- Photo files are never modified.
- The app is used daily for labeling once the MVP is released.

## Brand Personality
Quiet, fast and trustworthy. A tool that stays out of the way of the photos.

### Tone
- Plain, short labels and messages. Say what happened and what to do next.
- Never alarming without reason; always specific when something is wrong ("NAS offline: moves and edits are paused").
- No marketing language, no onboarding fluff.

### Visual commitment
- **The familiar Mac photo-library standard (settled 2026-12-20).** The Library workspace is played straight at full craft in the lineage of Lightroom Classic and Apple Photos — neutral chrome, dense thumbnail grid, folder tree, filmstrip, metadata and labeling panels, system-native controls — with no decorative visual world, irony or smuggled quirk. Those two apps set the craft bar.

## Anti-references
- MUST NOT modify the contents of any photo or video file.
- MUST NOT write XMP sidecars, Finder tags or extended attributes.
- MUST NOT import ratings, keywords or other user metadata from files. Only technical metadata may be read — EXIF for photos (capture date, dimensions, orientation) and container metadata for videos (duration, dimensions, codec, capture date). All other embedded metadata, including keywords, ratings, labels, descriptions and GPS, is ignored.
- MUST NOT copy or move files on import.
- MUST NOT move or rename anything on disk without a journal entry that allows recovery and undo.
- MUST NOT freeze the interface when the NAS is slow or unreachable.
- MUST NOT store the live catalog on the NAS.
- MUST NOT resemble Lightroom's Develop module: no advanced editing, no separate editing workspace.
- MUST NOT require an account, a cloud service or a network connection beyond the NAS. Catalog backups in iCloud Drive are optional.

## Design Principles
1. **The catalog is the source of truth for everything the user adds.** Labels, keywords, ratings, collections and edits live only in the database.
2. **Originals are read-only.** File operations change where files live and what they're called, never what's in them. chidori deletes a file only when I order it, which it can't do yet.
3. **Speed at scale first.** Every view is designed for 3.5M items: ID snapshots, recycled cells, indexed queries.
4. **Keyboard first.** Every labeling action has a shortcut and applies to the whole selection.
5. **Familiar layout, deliberate deviations.** Follow Lightroom Classic's Library layout; explain every place the app departs from it.
6. **Safe disk changes.** Plan, journal, execute, commit. Undo is planning the inverse.
7. **Do less, on demand.** Thumbnails and work on the NAS happen when needed, within a size cap the user sets.

## Readable and quick
chidori is for one person, who isn't color-blind and needs no accessibility features. So nothing is built, tested or reviewed for VoiceOver, color blindness or macOS's display options such as Increase Contrast (maintainer, 2026-12-28). What macOS's own controls bring by themselves stays, and so does what is built already, until it is in the way.

What he needs himself:
- Text and controls are easy to read over every background, in light and dark appearance: WCAG AA is the measure.
- Actions that he repeats have a key, and the window shows where typing goes.
- Color alone may say something, where the meaning is learned at a glance, such as a label's color in the sidebar.

## Offer
A free, personal, non-commercial project. Not sold or distributed. The code is public under the [MIT License](LICENSE.md), so others may build on a fork. Issues and pull requests from others [aren't accepted](CONTRIBUTING.md).

```json product.md#pricing
{ "model": "free", "price": 0 }
```

## Features
Grouped by release. Everything not in the MVP builds on it.

### MVP: Browse and label
- In-place indexing of one root folder on the NAS ("Add root folder", no Import dialog); no copying or moving files and no metadata imported from files
- Lightweight index-scope setup: after adding the root folder, choose "Index everything" or select folders/subtrees to index first; unselected folders can be explored in the folder tree and indexed from there later, one or several at a time. A mark beside a folder shows what is left to do in it and everything known inside it. New folders inside chosen ones are indexed automatically
- Resumable selected-scope indexing with partial results, a status that shows how much of the chosen folders is indexed, and an honest partial-coverage indicator wherever results span folders that aren't all indexed
- Rescan a folder when opened, plus a scheduled full rescan; rename and move detection with a quick content hash
- Volumes tracked by ID; NAS disconnects detected and shown without hanging
- On-demand thumbnails with a user-set cache size cap (e.g. 2 GB), visible cells first, prefetching, and cancellation
- Videos with grid thumbnails that open in an external player (e.g. IINA); unsupported non-junk files shown as generic tiles
- Grid showing photos and videos, thumbnail size slider, filmstrip
- Sort by filename, capture date, date modified, date added, and random order, which is new each time chidori opens and then stays until the user asks for another; in random order, the shuffle and Reshuffle are beside the sort order
- Show Photos in Subfolders: one switch for every folder and sort order that mixes in the photos of all folders below the open one
- Loupe view: one photo large, with zoom, the filmstrip and the keywords panel, one key away from the grid
- Reveal in Finder, remember last folder, selection and scroll position
- Nested keywords with autocomplete; folder, photo and video color labels
- Library menu with every indexing action, with shortcuts for the common ones
- Selecting several items, keyboard shortcuts and batch labeling, all with undo
- Filter the open folder by keyword and label
- Daily, versioned catalog backups on the NAS and in iCloud Drive, each with a switch
- Lightroom Classic–style Library layout in a single workspace

### After it, one promise for each version
[docs/ROADMAP.md](docs/ROADMAP.md) has the contents and when each is done.

- **0.2, chidori is my only photo app:** ratings with one key, as for color labels; smart collections in folders; a one-time takeover from LightCraft
- **0.3, what I add stays:** labels, ratings and keywords survive renamed folders, replaced files and outages; changes outside chidori are noticed within minutes
- **Between 0.3 and 0.4:** rejected photos, selected photos and folders can be deleted, from the NAS and from the catalog
- **0.4, I find anything:** search in the whole library by label, rating, keyword, capture date and text; exact copies; Back and Forward
- **0.5, I can rename safely:** photos and folders, with the matching rename on disk; undo through an operation journal; collision, case-only and Unicode handling; recovery after a crash; a check that compares the catalog to the disk
- **0.6, I can move safely:** photos and folders on the same volume, with the matching move on disk; missing files can be listed, relinked and removed from the catalog
- **0.7, photos look right:** four one-click fixes (Auto Levels, Auto Contrast, Auto Colors and Auto White Balance), rotate and flip, without changing a file; reset
- **0.8, I can crop:** crop as a mode in Loupe view

### Later
- Keyword suggestions, search for text in photos, and groups of similar photos, all analyzed on the Mac
- Subfolders as tiles in the grid
- Live Photos as one item instead of two

## Deviations from Lightroom Classic
- One Library workspace instead of separate modules; crop is a mode in Loupe view.
- The grid shows subfolders as tiles before photos, like Finder.
- Quick Develop has automatic fixes, rotating, flipping and cropping, but no sliders (0.7 and 0.8).
- "Add root folder" plus an explicit index scope replaces the Import dialog. No files are copied, moved, renamed or converted.
- Random order is a built-in sort option. It stays the same while chidori is open.
- No XMP read or write.

## Boundaries
- Not an editor: no sliders for exposure or color, no masking, healing, presets, profiles, curves or local adjustments.
- Doesn't recognize people, and never adds keywords by itself.
- Not an exporter: no rendered output files.
- Not a backup tool for photos, and not a sync or sharing service.
- Not cross-platform: macOS only.
- Not multi-user: one user, one Mac, one catalog.
- No camera tethering and no camera-model-specific support.
- No offline browsing when the NAS is unreachable.

## Stack
- Architecture: hexagonal (ports and adapters) with a pure Swift core; see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and the [chidori architecture whiteboard](https://claude.ai/artifact/A8GJyKZPL9F9bNoQF2JVkF)
- [AGENTS.md](AGENTS.md): rules for coding agents
- [DESIGN.md](DESIGN.md): directional design seed — committed visual direction and guardrails; exact colors, type and tokens to be resolved during implementation, then re-run `/impeccable document` once code exists
