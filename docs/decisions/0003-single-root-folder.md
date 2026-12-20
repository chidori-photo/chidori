# 0003: One root folder per catalog

- **Status:** Accepted — 2026-12-20.
- **Decides:** the root-folder overlap and duplicate-root open decision in [docs/ROADMAP.md](../ROADMAP.md) (domain invariant D2).

## Decision

An MVP catalog has exactly one root folder. Every folder and media item belongs to that root folder and its volume. "Add root folder" sets the root when the catalog has none; adding a second root folder is rejected. Multiple root folders are deferred until a later release if ever needed.

## Why

The primary use is one personal library on one NAS. One root folder removes overlapping and nested-root ambiguity, avoids duplicate media-item identity across roots, and lets the schema enforce a single root.
