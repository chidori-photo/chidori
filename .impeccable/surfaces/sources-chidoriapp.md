---
version: 1
slug: "sources-chidoriapp"
primary_target: "Sources/ChidoriApp"
related_targets: []
---

# Surface brief: Library workspace

- **Scope:** chidori's single main workspace — the Library window where one person browses, sorts and labels a 3.5M-photo library in place on the NAS. This is the first implementation surface for the committed visual direction; later surfaces (Loupe, crop mode, progress/coverage panel) inherit it.
- **Mode:** Operate
- **Audience:** one person with a large personal photo library on a NAS, fluent in Lightroom Classic's Library module and its keyboard habits, working at one Mac in long labeling sessions.
- **Job:** find a folder or selection quickly, browse at scale without stutter, and apply ratings, five named color labels and keywords to a selection in one keystroke or one short typed keyword; always know what is indexed and whether the NAS is online.
- **Proof:** 3.5M items scroll and jump smoothly; labeling a selection feels instant; partial coverage and NAS status are honest; nothing on disk is modified.
- **Constraints:** PRODUCT.md invariants and anti-references; light and dark appearance meet WCAG AA; keyboard reach with visible focus; no work for VoiceOver, color blindness or macOS's display options (PRODUCT.md, Readable and quick); no NAS I/O on the main thread; macOS 26+, AppKit grid/filmstrip/trees with SwiftUI panels.
- **Direction:** the category standard, played straight at full craft, benchmarked against Lightroom Classic and Apple Photos.
- **Open decisions:** exact colors, type sizes, spacing and radii resolve during implementation; index-scope onboarding and progress/coverage panel briefs arrive with their milestones.

## Direction contract

**THESIS:** A quiet, dense, keyboard-first macOS Library workspace that is unmistakably the standard photo-library layout (Lightroom Classic's Library structure, Apple Photos' native Mac finish), executed at full craft; it refuses the bare developer-tool look and any decorative visual world.

**OWN-WORLD:** Neutral Liquid Glass chrome above matte content, with restrained system-blue live state, system-native AppKit/SwiftUI controls and San Francisco type with tabular numerals; photographs, the five named label colors and honest state colors carry all the color.

**STORY:** The person opens chidori, recognizes the Library layout at once, picks a folder, sees thumbnails fill in smoothly and knows how much is indexed and whether the NAS is online; they rate, color-label and keyword the selection in one keystroke and trust the catalog as the sole source of truth.

**FIRST VIEWPORT:** A 1440×900 macOS window: glass toolbar across the top with the open folder as title, the index state as subtitle, and on the right the suggested index action, its menu and the details; system sidebar with the folder tree and later keywords; center dense uniform thumbnail grid that scrolls under the toolbar and under its own glass toolbar with sort, color label and thumbnail size; matte messages above the photos only when something needs attention; filmstrip along the bottom; later a right pane with color labels, rating, keywords and metadata. Labeling is on the keyboard, in the grid's toolbar and later in the right pane, selection in flat system blue.

**FORM:** Category standard (canon) chosen through the standing exit on re-roll round 1; benchmarked against Lightroom Classic + Apple Photos; seed:34167e4f512c8eef.

**FINISH:** unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance.
