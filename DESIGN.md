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

**Motion grammar.** Native macOS behavior only: immediate selection and scrolling, instant optimistic feedback on ratings, labels and keywords, quick panel resize and collapse, and quiet loading placeholders in fixed cells. No ambient animation, no scroll effects, no bouncy easing; Reduce Motion, Increase Contrast, light/dark appearance and text size are respected throughout.

**Key Characteristics:**
- Category-standard Lightroom Classic-style Library layout in a single macOS workspace
- Neutral glass chrome over matte content; photos, named label colors and semantic state carry all color
- Dense fixed-footprint thumbnail cells, ID-snapshot-backed and recycled for 3.5M items
- Native controls, system type, tabular numerals, hairline depth, small rectangular shapes
- Keyboard-first labeling with visible focus and honest NAS and coverage status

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

**The Single Live Blue Rule.** System blue belongs to selection and primary action only; it is never decorative and never confusable with the blue color label.

## Typography
**[Font family and scale: to be resolved during implementation.]** Directionally: native macOS system type (San Francisco or a successor system UI face) at compact interface sizes, with tabular numerals wherever numbers appear; no display face and no decorative lettering.

### Hierarchy
- **Folder / view title**: compact semibold system title at the top of the grid, one clear step above body. **[exact size and weight to be resolved during implementation]**
- **Panel headings and controls**: compact system labels and native control text, quiet and consistent. **[to be resolved during implementation]**
- **Body and metadata**: compact regular system text for filenames, dates, keywords and counts. **[to be resolved during implementation]**
- **Counts and index numbers**: tabular numerals for counts, dates, dimensions, ratings and frame numbers so columns align and live updates never jitter. **[to be resolved during implementation]**

### Named Rules
**The Tabular Count Rule.** Every count, date, dimension, rating value and frame number is set in tabular numerals; a live-updating number never changes width.

## Layout
One macOS window, one Library workspace. Structure follows Lightroom Classic's Library module: a top toolbar carries the root path, index coverage, NAS status and sort, with search and filter controls joining it in v0.2; a left pane holds the folder tree, with one neutral mark before each name (empty, half or filled circle, a moving indicator, or a triangle; the words are in the tooltip, in VoiceOver and in the folder's header), and the keyword tree (folder and keyword counts arrive in v0.2); the center holds a dense uniform thumbnail grid with the folder title, sort control and coverage, subfolder tiles before media items, or one large photo in Loupe view (M4); a right pane holds color labels, rating, keywords and metadata; a filmstrip runs along the bottom and mirrors grid selection. Exact column counts, pane widths, spacing rhythm and breakpoints are **[to be resolved during implementation]**.

The window has two layers:

- **Glass, for navigation and controls:** the toolbar, the sidebar with the folder tree, the later right pane, menus and popovers, and the controls of Loupe view (M4b).
- **Content, always matte:** photos, thumbnail cells, captions, the filmstrip, and notices about the open folder.

Directional invariants:
- Panes dock side by side and resize or collapse. The grid may scroll under the toolbar, but at rest nothing covers a photo.
- Thumbnails are dense and uniform; the grid is built for 3.5M items with fixed cell footprints, recycled cells and ID snapshots, and selection never reflows the layout.
- Chrome stays as thin as the task allows: every control and status must earn its space; the photos, folder title and coverage read first.
- The workspace remembers the last folder, selection and scroll position; keyboard focus is always visible and every action is reachable from the keyboard.
- Partial coverage and NAS status stay visible wherever counts or results could look complete.

### Named Rules
**The Fixed Cell Rule.** Every thumbnail cell keeps one fixed footprint and caption position regardless of filename length, label, rating or load state.

## Elevation & Depth
Two layers: Liquid Glass chrome, drawn by macOS, above flat content. Content areas separate by neutral tone steps and 1px hairline seams, never by drop shadows, glows or gradients. Where content scrolls under the toolbar, the system's scroll edge effect separates them, not a line. Selection is a flat tint; state never changes elevation. The only shadows are the native macOS system shadows on the window, menus, popovers and Quick Look. Exact surface steps are **[to be resolved during implementation]**.

### Named Rules
**The Hairline Depth Rule.** Inside the content, depth is a hairline seam or one neutral tone step; only the OS draws shadows and glass.

**The Glass Is Chrome Rule.** Glass belongs to what floats above the photos and acts on them, never to the photos, their cells or text about them. It comes from standard toolbars, sidebars, inspectors and buttons; a custom `glassEffect` needs a reason, such as Loupe's controls. No glass on glass, no backgrounds of our own behind the system's bars, and no tint except on the one primary action. With Reduce Transparency or Increase Contrast, everything stays readable without it.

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
- **Do** wrap text, keep readable contrast in light and dark appearance, and respect Reduce Motion, Increase Contrast and text size settings.
- **Do** show NAS status and partial index coverage honestly in plain words without freezing the interface.
- **Do** label Not indexed, stale, missing and unindexed folders in plain language rather than showing them as empty.

### Don't:
- **Don't** invent a decorative visual world, brand metaphor, illustration set, texture, gradient, decorative glass or display face; no irony and no smuggled quirk.
- **Don't** use a bare developer-tool look of monochrome raw tables and controls with no photo-first hierarchy.
- **Don't** use color alone to carry a label, rating, selection or state, and never tint, overlay or draw chrome over a photo.
- **Don't** add ambient motion, scroll effects, bouncy easing or decorative transitions beyond native macOS behavior.
- **Don't** use modals for inline labeling tasks that need no interruption or protected focus.
- **Don't** introduce Lightroom's Develop module, an editing workspace or any advanced editing UI; crop stays a mode.
- **Don't** let chrome outshine the photos or use chrome colors that compete with the five label hues.
- **Don't** show exact tokens, colors or fonts as final until they are resolved in implementation and captured by a re-run of `/impeccable document`.
