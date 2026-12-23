# 0007: Path and keyword case and normalization

- **Status:** Accepted — 2026-12-20. [Decision 0017](0017-folder-states-and-missing-files.md) adds how indexing handles colliding names and case-only renames made outside chidori, and lets a missing item share its path with a new one.
- **Decides:** the Unicode and case handling open decision in [docs/ROADMAP.md](../ROADMAP.md) (domain invariants D4 and D10).

## Decision

- **Paths keep two forms.** Preserve the original spelling of every path and file name for display and disk operations; never silently rewrite names on disk. Store a canonical comparison key built from Unicode NFC plus locale-independent case folding, with normalized path separators.
- **Identity uses the canonical key.** Uniqueness is enforced on `(volume_id, canonical_key)` for folders and on the folder and the item's canonical name for media items (#177), so identity is consistent whether a share is case-sensitive or not. Case-only or normalization-only collisions are explicit conflicts, never silently merged or overwritten.
- **Case-only renames** are planned explicitly by the v0.3 move/rename planner rather than handled as an ordinary overwrite.
- **Keywords** use the same NFC plus case-fold normalization for lookup and autocomplete, but names are never identity: every keyword operation targets its ID. Only names under the same parent have to differ ([decision 0004](0004-labels-ratings-keywords.md)). Keywords also ignore joiners and variation selectors, and suggestions ignore accents too ([decision 0021](0021-keywords-in-the-catalog.md)).
- **Tests:** NFD versus NFC names, CJK, emoji, and case-only names; normalization is idempotent.

## Why

macOS volumes and SMB shares can disagree about case sensitivity and Unicode normalization. Storing a display path plus a canonical comparison key survives both, avoids duplicate items for the same logical path, and never alters the user's names on disk.
