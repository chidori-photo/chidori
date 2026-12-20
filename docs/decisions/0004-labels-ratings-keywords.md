# 0004: Labels, ratings and keywords

- **Status:** Accepted — 2026-12-20.
- **Decides:** the rating-scale, color-label and keyword-uniqueness open decisions in [docs/ROADMAP.md](../ROADMAP.md) (domain invariants D8, D9, D10).

## Decision

- **Ratings:** an integer from 0 to 5 stars, where 0 means unrated. Values outside 0...5 cannot be constructed.
- **Color labels:** the default set of five named colors — red, yellow, green, blue and purple. Folders and media items share the same set. Each folder or media item has at most one color label; UI always shows the name (and a shape/position where space allows), never color alone.
- **Keywords:** duplicate sibling names are allowed under the same or different parents. Keywords are identified by stable ID, never by name alone, so autocomplete, rename, merge and deletion operate on IDs; item/keyword links remain unique. The keyword hierarchy remains acyclic.

## Why

0–5 stars matches Lightroom habits. Five named colors are the familiar default and a shared set keeps folder and media labeling consistent. Allowing duplicate keyword names lets the existing library's vocabulary be imported without pre-renaming; ID-based operations keep the ambiguity safe.
