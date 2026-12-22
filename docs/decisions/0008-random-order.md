# 0008: Random order, stable keys and reshuffle

- **Status:** Replaced by [decision 0019](0019-shuffle-strategies.md) — 2026-12-22. Catalog 3 no longer has the keys. Kept as history.
- **Decides:** the random-key reshuffle scope and tie-break open decision in [docs/ROADMAP.md](../ROADMAP.md) (domain invariant D12).

## Decision

- Each media item has one current **63-bit non-negative** random key (`0...Int64.max`): a SplitMix64 output masked to fit safely in SQLite `INTEGER` and Swift `Int64`. Keys are generated in `ChidoriDomain` from an injected seed and stored in the catalog.
- Random order is always `ORDER BY random_key, id`; never `ORDER BY RANDOM()`. `random_key` is not unique — collisions are harmless because the stable item `id` breaks ties.
- Indexes cover the real query shapes: `(folder_id, random_key, id)` for folder views and `(random_key, id)` for catalog-wide and future collection views. Verify the plans with `EXPLAIN QUERY PLAN` in M0/M1.
- **Reshuffle scope** is the current result set (the current folder, or a future collection or filter). Reshuffle regenerates keys for those items only, atomically in one transaction; every other item keeps its key.
- Keys persist in SQLite, so the order survives quitting, relaunching and rescans.

## Why

A stored integer key gives uniform random order without per-query sorting or scanning. The item-ID tie-break makes order deterministic even with a key collision, and limiting reshuffle to the current result set avoids disturbing unrelated folders.
