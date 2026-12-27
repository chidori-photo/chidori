# 0004: Labels, ratings and keywords

- **Status:** Accepted — 2026-12-20. [Decision 0021](0021-keywords-in-the-catalog.md) adds how keywords are stored and what their names may contain. [Decision 0025](0025-ratings-and-rejected-photos.md) replaces what is said here about ratings. [Decision 0027](0027-own-names-for-color-labels.md) adds names of the user's own for the color labels.
- **Decides:** the rating-scale, color-label and keyword-uniqueness open decisions in [docs/ROADMAP.md](../ROADMAP.md) (domain invariants D8, D9, D10).

## Decision

- **Ratings:** one to five stars, or none. Since 2026-12-25 a photo can also be rejected, and folders have no ratings: [decision 0025](0025-ratings-and-rejected-photos.md).
- **Color labels:** the default set of five named colors — red, yellow, green, blue and purple. Folders and media items share the same set. Each folder or media item has at most one color label; UI always shows the name (and a shape/position where space allows), never color alone.
- **Keywords:** two keywords under the same parent can't have the same name, compared as in [decision 0007](0007-path-and-keyword-normalization.md); under different parents they can. (Amended 2026-12-22: duplicates were only allowed so that an existing vocabulary could be imported, and there is none.) Keywords are identified by stable ID, never by name alone, so autocomplete, rename, merge and deletion operate on IDs; item/keyword links remain unique. The keyword hierarchy remains acyclic.

## Why

0–5 stars matches Lightroom habits. Five named colors are the familiar default and a shared set keeps folder and media labeling consistent. Unique names under one parent keep typos and double entries out of autocomplete; IDs keep the same name under different parents safe.
