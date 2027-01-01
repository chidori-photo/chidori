# 0029: Two lanes until 1.0

- **Status:** Accepted, by the maintainer on 2026-12-28.
- **Date:** 2026-12-28
- **Decides:** which changes get the full rigor before 1.0, what a merge tests, and when all of it comes back.

## Context

chidori has one user and changes every day. Proving each change with a scenario, a failing test, mutants and a separate review takes longer than most changes to the window themselves, and a bug there costs a minute. But since 2026-12-28 the catalog is the only place for the user's labels, ratings and keywords. A label that is lost or on the wrong photo can go unnoticed until the good backups are gone. So the risk decides, not a rule for everything.

## Decision

**Data lane**, with full rigor: a scenario, a failing test first (label `behavior`), mutants, and an independent review.

- the catalog, its migrations, and backups, also their settings
- what finds changes on the NAS, and which file is which
- whatever sets labels, ratings or keywords, also which photos that reaches: the selection, menus, keys, undo
- renaming and moving files, once it exists
- scripts that merge, release, back up or change real data
- concurrency that these depend on

**Fast lane**, label `fast-lane`: everything that is only looked at, such as layout, the toolbar, the sidebar, messages, zoom, motion and the look of Settings.

- No scenario, no failing test first, no mutants and no separate review. The main session reads the diff and looks at the result, in light and dark.
- Logic in the core still gets tests, because its rules are hard to find again later.
- New window tests come once a feature has settled. Existing tests stay, unless they pin a design that was replaced.
- Documents only for decisions, and where one would become wrong.

A change that belongs to both, or where it isn't clear, goes into the data lane.

**Merges** run the core's tests and those of the app that the change affects ([docs/CI.md](../CI.md#affected-tests)). All tests run every night, and before every release. So `main` can have a broken window test for a day, but a release can't.

## Not relaxed

The [invariants](../ARCHITECTURE.md#system-invariants), a backup before a release that changes the catalog, migrations that are never edited, tests in temporary folders, and Swift 6's strict concurrency without warnings.

## Back to full rigor

**Before 0.5,** the first version that renames files: every file operation is in the data lane, with a trial on copies.

**Before 1.0,** in this order:

1. No new features, only fixes.
2. All tests at each merge again: `few_tests_affected` in `scripts/checks.sh` goes.
3. Delete experiments and settings that nobody uses.
4. Go through the merged pull requests with the label `fast-lane`: what stayed gets scenarios and tests, most used first.
5. Failing test first for every bug fix.
6. Independent reviews by area: selection and labels, NAS access, the window, the rest.
7. Bring the documents up to date.
8. Rehearse on copies: an update from the oldest catalog, a restore, a NAS that disconnects during work.

It is ready when no known bug can lose or misplace what the user added, 14 nightly runs in a row passed without a second try, a restore and an update from an old catalog worked, every change with the label `fast-lane` has a test or a noted reason why not, and nothing that the maintainer reported from daily use still has to be worked around. There is no fixed time of use to wait for (the maintainer, 2027-01-01).

## Rejected

- **Less rigor everywhere:** a wrong label is seen too late to repair.
- **No tests at merges:** the core's tests take three minutes and find most of what is expensive later.
- **Full rigor only right before 1.0:** renaming and moving come earlier, and touch the original files.
