# 0034: Compiler warnings fail the build, and swift-format is not a check

- **Status:** Decided on 2026-12-31, finishing [#86](https://github.com/nledford/chidori/issues/86).
- **Date:** 2026-12-31
- **Decides:** how compiler warnings stop a change, and whether `swift format lint` guards formatting.

## Context

[#86](https://github.com/nledford/chidori/issues/86) found that Swift compiler warnings did not stop a build. They piled up in CI logs, hiding new ones, and the repository had no formatter or lint check for Swift formatting. Warnings already came from test macros, old `#selector` calls and a few production sites.

The repository is formatted by hand, following [docs/SWIFT-GUIDE.md](../SWIFT-GUIDE.md) and review. The installed `swift-format` (6.4.4) ships with the Xcode toolchain but has no configuration in the repository. On 2026-12-31, after the warning cleanup, default `swift format lint --strict --recursive Sources Tests Benchmarks Package.swift` reported 213,384 diagnostics; a configuration closer to the repository (4-space indentation, 120-character lines, keeping existing line breaks) still reported 69,854 diagnostics across 950 of 1,155 Swift files. Most were indentation (62,572), then missing line breaks, line length, import order and semicolons.

## Decision

- **Every target in this package treats warnings as errors in `Package.swift`:** `.treatAllWarnings(as: .error)`. This applies to production, benchmark and test targets, so local builds and CI fail at compile time without reading logs.
- **Deprecation warnings stay warnings:** `.treatWarning("DeprecatedDeclaration", as: .warning)`. A newer Xcode or SDK can then add a deprecation warning without stopping every build before the replacement is found. Existing intentional uses of deprecated AppKit accessibility methods in test helpers remain warnings.
- **`swift-format` is not adopted as a check.** There is no formatter configuration, recipe or CI step for it.

## Why

- **Warnings as errors are cheap and direct.** SwiftPM already supports the settings for every target, and `just local-check` builds from scratch, so a new warning fails on the change before review or merge.
- **A formatter gate would rewrite the codebase.** Bringing 1,152 Swift files to `swift-format` output would produce a very large mechanical diff, conflict with worktrees in flight and bury the changes that matter in a review. Even a configuration matching the repository's indentation leaves tens of thousands of diagnostics.
- **The current style is already reviewed.** The Swift guide states the conventions the project uses (line width, naming, comments and layout). Adding a second style authority now would create rules that disagree with existing code and make every PR touch lines it did not otherwise change.

## Alternatives not chosen

- **Adopt `swift-format` with its default configuration:** the default uses 2-space indentation, 100-character lines and other rules that disagree with the repository's style; reformatting everything would be a large unrelated change.
- **Adopt a custom configuration close to the current style:** still leaves 69,854 diagnostics across 950 of 1,155 Swift files, and the configuration would have to be maintained as the code grows.
- **Lint only changed files or changed lines:** a PR would mix formatting churn into behavior changes and make diffs harder to review; it also gives the formatter no consistent baseline.
- **A warning-count check in CI:** slower feedback and more fragile than the compiler settings already in `Package.swift`.

## Revisit when

If formatting becomes worth a dedicated cleanup, format the whole repository at once in a preparation pull request, commit any configuration with it, and then add a lint check separately. Until then, compiler warnings are gated and formatting stays a matter of guide and review.
